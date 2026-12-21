#!/usr/bin/env python3
"""Standalone fresh-library Colorwalk run. Apple Vision local processing only."""
from __future__ import annotations
import argparse
import io
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import time
import uuid

import numpy as np
from PIL import Image,ImageOps,ImageCms

from color_reference import match_color

ROOT=Path(__file__).resolve().parent
EXTENSIONS={'.jpg','.jpeg','.png','.webp','.heic','.heif','.tif','.tiff','.bmp'}


def now():return datetime.now().astimezone().isoformat()
def sha(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()
def write_json(path,value):
    path=Path(path);path.parent.mkdir(parents=True,exist_ok=True)
    path.write_text(json.dumps(value,ensure_ascii=False,indent=2,allow_nan=False)+'\n');path.chmod(0o600)


def inventory(library,output_root=None):
    root=Path(library).expanduser().resolve(strict=True)
    if not root.is_dir() or root.suffix.lower()=='.photoslibrary':
        raise ValueError('library_must_be_exported_photo_folder')
    generated=[]
    if output_root is not None:
        output_root=Path(output_root).resolve()
        if output_root!=root and output_root.is_relative_to(root):
            generated.append(output_root)
    # Detect our prior run roots irrespective of the user's output folder name.
    # The current run's record is also created before inventory is enumerated.
    for marker in root.rglob('run-record.json'):
        try:
            if json.loads(marker.read_text()).get('format')=='colorwalk-mac-run-v1':
                generated.append(marker.parent.resolve())
        except (OSError,ValueError,AttributeError):
            continue
    def is_generated(path):
        resolved=path.resolve()
        return any(resolved.is_relative_to(parent) for parent in generated)
    declared=root/'dataset.json'
    if declared.is_file():
        document=json.loads(declared.read_text())
        if not isinstance(document.get('images'),list):raise ValueError('dataset_manifest_invalid')
        entries=[(row['file'],row.get('id'),row.get('sha256')) for row in document['images']]
        mode='dataset_json_all_listed_images'
    else:
        entries=[(p.relative_to(root).as_posix(),None,None) for p in sorted(root.rglob('*'))
                 if p.is_file() and p.suffix.lower() in EXTENSIONS
                 and not is_generated(p)
                 and not any(v.startswith('.') or v in {'outputs','node_modules'} for v in p.relative_to(root).parts)]
        mode='recursive_supported_images'
    rows=[];seen={};duplicates=[]
    for i,(name,source_id,declared_sha) in enumerate(entries,1):
        relative=Path(name)
        if relative.is_absolute() or '..' in relative.parts or '\\' in name:raise ValueError('source_path_invalid')
        path=root/relative
        if is_generated(path):raise ValueError('manifest_references_generated_output')
        if path.is_symlink() or not path.resolve().is_relative_to(root) or not path.is_file():
            raise ValueError('source_missing_or_outside_library')
        if path.suffix.lower() not in EXTENSIONS:raise ValueError('manifest_media_type_unsupported')
        digest=sha(path)
        if declared_sha and digest!=declared_sha:raise ValueError('source_changed_from_manifest')
        image_id='photo_%04d'%i
        row={'image_id':image_id,'source_dataset_id':source_id or relative.stem,
             'relative_path':relative.as_posix(),'source_path':str(path),'source_sha256':digest,
             'bytes':path.stat().st_size}
        if digest in seen:
            duplicates.append({**row,'duplicate_of':seen[digest]})
        else:seen[digest]=image_id;rows.append(row)
    return root,rows,duplicates,mode,len(entries)


def run_native(manifest_path,output_path,work):
    source=ROOT/'native/vision_preflight.swift';binary=work/'vision-preflight'
    command=['/usr/bin/xcrun','swiftc','-module-cache-path',str(work/'swift-modules'),str(source),'-o',str(binary)]
    built=subprocess.run(command,capture_output=True,text=True,timeout=240)
    if built.returncode:raise RuntimeError('native_compile_failed: '+built.stderr[-1800:])
    completed=subprocess.run([str(binary),'--manifest',str(manifest_path),'--output',str(output_path)],
                             timeout=7200,check=False)
    if completed.returncode or not output_path.is_file():
        category='native_vision_failed'
        if output_path.exists():
            detail=json.loads(output_path.read_text());category=detail.get('error_category',category)
        raise RuntimeError(category)
    return json.loads(output_path.read_text())


def adapt_records(native, sources):
    by_id={r['image_id']:r for r in sources}
    accepted=[];excluded=[];pending=[]
    if native.get('status') not in {'succeeded','ok','completed','complete'}:
        raise RuntimeError('native_report_not_successful')
    if len(native.get('items',[]))!=len(sources):raise RuntimeError('native_scope_incomplete')
    seen=set()
    risk_labels={'document','screenshot','identity_document','passport','medical_document','receipt','credit_card','nude','nudity','blood','gore'}
    for item in native['items']:
        image_id=item['image_id'];source=by_id[image_id]
        if image_id in seen:raise RuntimeError('duplicate_native_image_id')
        seen.add(image_id)
        if item.get('status')=='excluded_transparent':
            transparency=item.get('transparency') or {}
            if (item.get('error_category')!='transparent_image'
                or item.get('source_sha256')!=source['source_sha256']
                or item.get('original_sha256')!=source['source_sha256']
                or transparency.get('has_transparent_pixels') is not True
                or item.get('task_calls')!= {}
                or any(item.get(key) is not None for key in ('render_path','render_sha256','evidence'))):
                raise RuntimeError('native_transparency_exclusion_invalid')
            excluded.append({'image_id':image_id,'reason':'transparent_image',
                'source_sha256':source['source_sha256'],
                'source_file':source.get('relative_path',Path(source['source_path']).name),
                'transparency':transparency})
            continue
        if item.get('status')=='invalid_resource':
            excluded.append({'image_id':image_id,'reason':'confirmed_unreadable_resource'});continue
        if item.get('status')!='ok':raise RuntimeError('native_item_failed')
        path=Path(item['render_path']);digest=sha(path)
        if digest!=item['render_sha256'] or item.get('original_sha256',item.get('source_sha256'))!=source['source_sha256']:
            raise RuntimeError('native_source_binding_invalid')
        # Detect successful-but-blank/rotated decoder outputs using an independent
        # decoder where Pillow supports the camera format. HEIC stays ImageIO.
        comparison=None
        if Path(source['source_path']).suffix.lower() not in {'.heic','.heif'}:
            with Image.open(source['source_path']) as original:
                profile=original.info.get('icc_profile');oriented=ImageOps.exif_transpose(original)
                if profile:
                    oriented=ImageCms.profileToProfile(oriented,ImageCms.ImageCmsProfile(io.BytesIO(profile)),
                        ImageCms.createProfile('sRGB'),outputMode='RGB')
                comparison=np.asarray(oriented.convert('RGB').resize((64,64),Image.Resampling.BILINEAR),dtype=np.float32)
        if comparison is not None:
            with Image.open(path) as normalized:
                norm=np.asarray(normalized.convert('RGB').resize((64,64),Image.Resampling.BILINEAR),dtype=np.float32)
            if float(np.abs(norm-comparison).mean())>24:
                raise RuntimeError('native_normalization_content_mismatch')
        evidence=item.get('evidence',{})
        ocr=item.get('ocr',{})
        if ocr.get('risk_codes'):
            if ocr.get('status')=='unknown':
                pending.append({'image_id':image_id,'reason':'local_ocr_evidence_unknown','risk_codes':ocr['risk_codes']});continue
            excluded.append({'image_id':image_id,'reason':'local_ocr_risk_screen','risk_codes':ocr['risk_codes']});continue
        if evidence.get('status')!='known' or ocr.get('status') not in {'succeeded','ok','clear'}:
            pending.append({'image_id':image_id,'reason':'vision_evidence_unknown'});continue
        risks=[]
        for label in item.get('labels',[]):
            name=str(label.get('identifier',label.get('label',''))).lower()
            confidence=label.get('confidence',0)
            if confidence>=.55 and any(v==name or name.startswith(v+'_') for v in risk_labels):risks.append(name)
        if risks:
            excluded.append({'image_id':image_id,'reason':'local_vision_content_screen','risk_labels':risks});continue
        with Image.open(path) as image:
            image=image.convert('RGB');image.thumbnail((256,256));rgb=np.asarray(image,dtype=np.float32)
            gray=rgb.mean(axis=2);contrast=float(gray.std());mean=float(gray.mean())
        if contrast<1 or mean<2 or mean>253:
            excluded.append({'image_id':image_id,'reason':'extremely_low_display_quality'});continue
        accepted.append({**item,'source_path':source['source_path'],'source_dataset_id':source['source_dataset_id'],
            'original_sha256':source['source_sha256'],'admission':'pass','local_privacy':'passed',
            'admission_provider':'Apple Vision local screening adapter v1',
            'admission_limit':'Automated OCR/classification risk screen, not a guarantee of absence of sensitive content',
            'quality_scores':{'clarity':None,'exposure':None,'color_naturalness':None,'crop_potential':None},
            'technical_quality_proxy':{'luminance_mean':mean,'luminance_std':contrast},
            'theme_tags':['daily']})
    return accepted,excluded,pending


def execute(args,run_dir):
    from photo_engine import run_engine,compose_current_run
    started=time.monotonic();record={'format':'colorwalk-mac-run-v1','run_id':run_dir.name,'status':'running',
        'started_at':now(),'version':'0.8.3-no-cutout','model_provider':'Apple Vision local',
        'paid_model_calls':0,'network_requests':0,'reuse_previous_selection_or_processing_cache':False,
        'validation_scope':'本机运行记录，跨设备未实测',
        'foreground_segmentation':{'enabled':False,'model_calls':0,'background_removed':False},
        'photo_processing_policy':'opaque original scene; bounded face-led exposure correction, aspect-preserving crop and saturation'}
    path=run_dir/'run-record.json';write_json(path,record)
    try:
        if platform.system()!='Darwin':raise RuntimeError('macOS_required')
        if int(platform.mac_ver()[0].split('.')[0])<13:raise RuntimeError('macOS13_or_later_required')
        library,rows,duplicates,mode,total=inventory(args.library,run_dir.parent)
        record['input']={'source_root':str(library),'candidate_count':total,'unique_candidate_count':len(rows),
            'inventory_mode':mode,'files':rows,'duplicates':duplicates}
        work=run_dir/'work';work.mkdir()
        request=work/'native-inputs.json';native_path=work/'native-report.json'
        write_json(request,{'items':[{k:r[k] for k in ('image_id','source_path','source_sha256')} for r in rows]})
        record['input_manifest_sha256']=sha(request);write_json(path,record)
        print('读取完整图库：%d张，精确去重后%d张；开始本次 Apple Vision 分析。'%(total,len(rows)),flush=True)
        native=run_native(request,native_path,work)
        record['native']={'report':'work/native-report.json','sha256':sha(native_path),
            'task_calls':native.get('task_calls',native.get('total_task_calls',{})),
            'provider':native.get('model','Apple Vision'),
            'request_revisions':[{ 'image_id':r['image_id'],'tasks':r.get('task_revisions',{}) }
                                 for r in native.get('items',[])]}
        if rows and all(r.get('status')=='invalid_resource' for r in native.get('items',[])):
            raise RuntimeError('all_source_resources_invalid_not_empty_library')
        accepted,excluded,pending=adapt_records(native,rows)
        record['admission']={'accepted_count':len(accepted),'excluded':excluded,'pending':pending,
            'provider':'Apple Vision local adapter','model_aesthetic_scores':'not_available_null',
            'limits':'Local heuristic screening is not comprehensive content/privacy certification'}
        transparent_count=sum(row['reason']=='transparent_image' for row in excluded)
        record['admission']['transparent_excluded_count']=transparent_count
        if transparent_count:
            print('已跳过%d张透明背景图片，继续处理其余照片。'%transparent_count,flush=True)
        if not accepted and pending:raise RuntimeError('admission_evidence_unknown_not_zero_photos')
        layout=json.loads((ROOT/'design/layout.json').read_text());layout['asset_root']=str(ROOT)
        options=json.loads((ROOT/'config.json').read_text())
        options['run_id']=run_dir.name
        options['input_has_pending']=bool(pending)
        print('本机准入%d张；全候选联合选片与分配。'%len(accepted),flush=True)
        write_json(path,record)
        engine=run_engine(accepted,layout,run_dir/'engine',theme=args.color,options=options)
        quality_excluded=[row for row in engine.get('excluded',[]) if row.get('reason')=='unrecoverable_face_highlights']
        quality_excluded_count=len({row['source_sha256'] for row in quality_excluded})
        record['exposure_quality_gate']={'excluded_original_count':quality_excluded_count,
            'reason':'unrecoverable_face_highlights','details_in':'engine/run-report.json'}
        if quality_excluded_count:
            print('已跳过%d张高光细节不足的照片。'%quality_excluded_count,flush=True)
        if engine.get('status') in {'failed','error','incomplete'} or str(engine.get('status')).startswith('pending'):
            raise RuntimeError('engine_'+str(engine.get('status')))
        reference=match_color(engine['representative_hex']) if engine.get('representative_hex') else None
        if reference:write_json(run_dir/'color-reference.json',reference)
        composed=compose_current_run(run_dir/'engine',pantone_reference=reference)
        source_poster=Path(composed.get('composition_path',composed.get('path',run_dir/'engine/composition.png')))
        if not source_poster.is_absolute():source_poster=run_dir/'engine'/source_poster
        if not source_poster.is_file():raise RuntimeError('current_composition_missing')
        poster=run_dir/'poster.png';poster.write_bytes(source_poster.read_bytes())
        final_engine=json.loads((run_dir/'engine/run-report.json').read_text())
        corrected_count=len({row['source_sha256'] for row in final_engine.get('selected', [])
                             if (row.get('exposure_adjustment') or {}).get('applied')})
        if corrected_count:
            print('已对%d张偏亮照片进行曝光校正。'%corrected_count,flush=True)
        record['exposure_correction']={'corrected_selected_original_count':corrected_count,
                                       'parameters_in':'engine/run-report.json'}
        record.update(status='succeeded',completed_at=now(),elapsed_seconds=round(time.monotonic()-started,3),
            engine_report='engine/run-report.json',engine=final_engine,pantone=reference,
            poster={'file':'poster.png','sha256':sha(poster),'size':list(Image.open(poster).size)})
        write_json(path,record)
        print(json.dumps({'status':'succeeded','run':str(run_dir),'poster':str(poster),
            'selected_count':len(final_engine.get('selection',final_engine.get('selected',[]))),
            'theme_color':final_engine.get('theme_color'),'layout':final_engine.get('layout_kind'),
            'actual_model':'Apple Vision','paid_model_calls':0},ensure_ascii=False),flush=True)
        return 0
    except Exception as exc:
        record.update(status='failed',completed_at=now(),elapsed_seconds=round(time.monotonic()-started,3),
            error={'category':str(exc)[:2000],'type':type(exc).__name__},
            fallback_to_old_image=False)
        write_json(path,record)
        print(json.dumps({'status':'failed','error':record['error'],'record':str(path),
            'old_image_used':False},ensure_ascii=False),file=sys.stderr,flush=True)
        return 2


def main(argv=None):
    p=argparse.ArgumentParser(description='指定照片文件夹，完整本机分析、自动选片、当前加工与合成。')
    p.add_argument('--library');p.add_argument('--output',default=str(ROOT/'outputs'))
    p.add_argument('--color',choices=['auto','blue','yellow'],default='blue')
    args=p.parse_args(argv)
    if not args.library:
        chosen=subprocess.run(['/usr/bin/osascript','-e','POSIX path of (choose folder with prompt "选择要制作海报的照片文件夹")'],
                              capture_output=True,text=True)
        if chosen.returncode:
            print('已取消选择图库。',file=sys.stderr);return 2
        args.library=chosen.stdout.strip()
    out=Path(args.output).expanduser().absolute();out.mkdir(parents=True,exist_ok=True)
    run=out/('run-'+datetime.now().strftime('%Y%m%d-%H%M%S')+'-'+uuid.uuid4().hex[:8]);run.mkdir(mode=0o700)
    return execute(args,run.resolve())


if __name__=='__main__':raise SystemExit(main())
