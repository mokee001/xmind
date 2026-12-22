#!/usr/bin/env python3
"""Portable, local-only reference template prototype. Python standard library only."""
import argparse
import hashlib
import html
import json
import math
import platform
import random
import shutil
import subprocess
import sys
import uuid
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def load(path):
    return json.loads(Path(path).read_text(encoding='utf-8'))


def save(path, value):
    Path(path).write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class CommandFailure(RuntimeError):
    def __init__(self, command, code, log, tail):
        self.details = {'command': command, 'exitCode': code, 'log': str(log), 'outputTail': tail}
        super().__init__(f'{command} failed (exit {code}): {tail.strip()}')


def execute(command, log):
    log.parent.mkdir(parents=True, exist_ok=True)
    tail = []
    with log.open('w', encoding='utf-8') as stream:
        child = subprocess.Popen(list(map(str, command)), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            for line in child.stdout:
                stream.write(line); stream.flush()
                print(line, end='', flush=True)
                tail = (tail + [line])[-25:]
            code = child.wait()
        finally:
            child.stdout.close()
            if child.poll() is None:
                child.terminate(); child.wait()
    if code:
        raise CommandFailure(Path(command[0]).name, code, log, ''.join(tail))


def native(binary, *args):
    run = Path(binary).parent.parent
    execute([binary, *args], run/'logs'/f'{args[0]}-{uuid.uuid4().hex[:8]}.log')


def compile_runtime(run):
    if platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise ValueError('UNSUPPORTED_SYSTEM: requires an Apple Silicon Mac running macOS 14 or newer')
    if int(platform.mac_ver()[0].split('.')[0]) < 14:
        raise ValueError('UNSUPPORTED_MACOS: Apple Vision animal pose and foreground masks require macOS 14+')
    if sys.version_info < (3, 9):
        raise ValueError('PYTHON_TOO_OLD: requires Python 3.9+')
    if not shutil.which('xcrun'):
        raise ValueError('SWIFT_TOOLCHAIN_MISSING: install Xcode Command Line Tools with xcode-select --install')
    binary = run/'.build/pet-native'
    binary.parent.mkdir()
    execute(['xcrun', 'swiftc', '-O', '-target', 'arm64-apple-macosx14.0',
             *[ROOT/'src'/p for p in ['Native.swift','PhotoProcessing.swift','Render.swift','main.swift']],
             '-o', binary], run/'logs/compile.log')
    return binary


def collect_model_calls(run):
    scan = next((p for p in [run/'scan/scan.private.json', run/'scan/scan.partial.json'] if p.exists()), None)
    calls = load(scan).get('modelCalls', []) if scan else []
    for p in sorted((run/'processed').glob('*/model-call.json')):
        call = load(p)
        if call.get('invoked'):
            calls.append({'sourceID': p.parent.name, **call})
    return calls


def fallback_policy(config, candidate_count):
    ids = [s['id'] for s in config['photoSlots']]
    count = min(candidate_count, len(ids))
    active = config['rules']['fallbackOrder'][:count]
    mode = 'standard' if count == len(ids) else 'zero' if count == 0 else 'insufficient_photos'
    return {'triggered': mode != 'standard', 'mode': mode, 'eligibleCount': candidate_count,
            'requiredCount': len(ids), 'usedCount': count, 'activeSlots': active,
            'omittedSlots': [i for i in ids if i not in active],
            'output': config['rules']['fallbackPolicy'][mode],
            'relaxedEligibility': False, 'reusedPhotoWithinPoster': False}


def validate_config(config):
    def finite(v): return isinstance(v,(int,float)) and not isinstance(v,bool) and math.isfinite(v)
    canvas=config.get('canvas',{})
    if any(not finite(canvas.get(k)) or canvas[k]<=0 for k in ['width','height','exportScale']):
        raise ValueError('INVALID_CONFIG: canvas dimensions and scale must be positive')
    if canvas['width']*canvas['height']*canvas['exportScale']**2 > 40_000_000:
        raise ValueError('INVALID_CONFIG: output exceeds 40 million pixels')
    slots=config.get('photoSlots')
    if not isinstance(slots,list) or not 1<=len(slots)<=12: raise ValueError('INVALID_CONFIG: requires 1–12 photo slots')
    ids=[s.get('id') for s in slots]
    if any(not isinstance(i,str) or not i for i in ids) or len(set(ids))!=len(ids): raise ValueError('INVALID_CONFIG: duplicate or missing slot IDs')
    for s in slots:
        if any(not finite(s.get(k)) for k in ['centerX','centerY','width','height','rotation']) or s['width']<=0 or s['height']<=0:
            raise ValueError('INVALID_CONFIG: invalid slot geometry')
    border=config.get('photoBorder')
    if not finite(border) or border<=0 or any(2*border>=min(s['width'],s['height']) for s in slots):
        raise ValueError('INVALID_CONFIG: border must leave a positive inner oval')
    if sorted(config['rules']['fallbackOrder'])!=sorted(ids):raise ValueError('INVALID_CONFIG: fallback order must name each slot once')
    policy=config['rules'].get('fallbackPolicy',{})
    if set(policy)!={'standard','insufficient_photos','zero'} or not all(isinstance(v,str) and v for v in policy.values()):
        raise ValueError('INVALID_CONFIG: requires explicit standard, insufficient and zero-photo outcomes')
    for key in ['minAnimalConfidence','minClassificationConfidence','minHeadLandmarkConfidence','minNeckConfidence','maxPeopleClassificationConfidence']:
        v=config['rules'].get(key)
        if not finite(v) or not 0<=v<=1:raise ValueError('INVALID_CONFIG: invalid confidence threshold '+key)
    for kind in ['paper','ovals']:
        p=config['colorRules'][kind]
        if not finite(p.get('L')) or not 0<=p['L']<=1 or not finite(p.get('C')) or not 0<=p['C']<=.4 or not p.get('hues') or not all(finite(h) for h in p['hues']):
            raise ValueError('INVALID_CONFIG: invalid color palette')
    for theme in ['cat','dog','mixed']:
        value=config['themes'][theme]
        if len(value['title'])!=2 or len(value['badge'])!=2 or not value['captions'] or not all(isinstance(s,str) and s for s in value['title']+value['badge']+value['captions']):raise ValueError('INVALID_CONFIG: incomplete theme')
    for m in config['motifs']:
        if not all(finite(m.get(k)) for k in ['centerX','top']):raise ValueError('INVALID_CONFIG: invalid motif geometry')


def slot_projection(config):
    slots=[{'id':'paper','type':'background','geometry':{'x':0,'y':0,'width':config['canvas']['width'],'height':config['canvas']['height'],'rotation':0},'zIndex':0,'binding':'theme.paper'}]
    for p in config['photoSlots']:
        geo={'x':p['centerX']-p['width']/2,'y':p['centerY']-p['height']/2,'width':p['width'],'height':p['height'],'rotation':p['rotation']}
        slots.append({'id':p['id'],'type':'image','geometry':geo,'zIndex':2,'binding':'selection.'+p['id'],'contentMode':'subject-fit','mask':{'kind':'ellipse'}})
        slots.append({'id':'caption-'+p['id'],'type':'text','geometry':{**geo,'y':p['centerY']+p['height']/2-39,'height':34},'zIndex':3,'binding':'caption.'+p['id'],'overflow':'shrink'})
    for m in config['motifs']:
        geo={'x':m['centerX']-172.5,'y':m['top'],'width':345,'height':86,'rotation':0}
        slots.append({'id':m['id'],'type':'text','geometry':geo,'zIndex':1,'binding':'theme.title','overflow':'shrink'})
        slots.append({'id':'badge-'+m['id'],'type':'text','geometry':{**geo,'x':m['centerX']-41,'y':m['top']+114,'width':82,'height':47},'zIndex':1,'binding':'theme.badge','overflow':'shrink'})
    return {'templateId':config['templateId'],'version':config['version'],'source':config['source'],'canvas':config['canvas'],'slots':slots,'note':'Generated from template.json; edit the source configuration, not this projection.'}


def palette(spec):
    """One common in-gamut OKLCH chroma, rather than per-channel RGB clipping."""
    def linear(L, C, degrees):
        a, b = C * math.cos(math.radians(degrees)), C * math.sin(math.radians(degrees))
        l, m, s = (L + .3963377774*a + .2158037573*b)**3, (L - .1055613458*a - .0638541728*b)**3, (L - .0894841775*a - 1.291485548*b)**3
        return (4.0767416621*l-3.3077115913*m+.2309699292*s, -1.2684380046*l+2.6097574011*m-.3413193965*s, -.0041960863*l-.7034186147*m+1.707614701*s)
    C=spec['C']
    for _ in range(1024):
        if all(-1e-9<=v<=1+1e-9 for h in spec['hues'] for v in linear(spec['L'],C,h)):break
        C*=.98
    else:raise ValueError('INVALID_PALETTE: cannot map palette into sRGB')
    def encode(v):
        v=max(0,min(1,v))
        return round(255*(12.92*v if v<=.0031308 else 1.055*v**(1/2.4)-.055))
    colors=['#'+''.join(f'{encode(v):02X}' for v in linear(spec['L'],C,h)) for h in spec['hues']]
    return colors, {'L':spec['L'],'commonC':C,'hues':spec['hues'],'colors':colors}


def head_geometry(row, animal, rules, aspect_ratio):
    box=animal['box']
    poses=[]
    for p in row.get('poses',[]):
        nose=p.get('nose',{})
        if nose.get('confidence',0)<rules['minHeadLandmarkConfidence']: continue
        if not (box['x']-.12 <= nose['x'] <= box['x']+box['width']+.12 and box['y']-.12 <= nose['y'] <= box['y']+box['height']+.12): continue
        points=[v for k,v in p.items() if k!='neck' and v['confidence']>=rules['minHeadLandmarkConfidence']]
        if len(points)<rules['minHeadPoints']:continue
        poses.append((sum(v['confidence'] for v in points),p,points))
    if not poses:return None
    _,pose,points=max(poses,key=lambda v:v[0])
    if any(pose.get(k,{}).get('confidence',0)<.5 for k in ['leftEye','rightEye','leftEarTop','rightEarTop']):return None
    xs=[p['x']*row['width'] for p in points];ys=[(1-p['y'])*row['height'] for p in points]
    span=max(xs)-min(xs)
    if span<rules['minHeadWidthPixels']:return None
    # A source with an ear at the original edge cannot safely invent the missing ear.
    if min(xs)<.015*row['width'] or max(xs)>.985*row['width'] or min(ys)<.015*row['height']:return None
    eye1,eye2=pose['leftEye'],pose['rightEye']
    angle=math.degrees(math.atan2((eye2['y']-eye1['y'])*row['height'],abs(eye2['x']-eye1['x'])*row['width']))
    width=span*1.65
    x=(min(xs)+max(xs))/2-width/2
    y=min(ys)-width*.18
    height=width*aspect_ratio
    crop=[x/row['width'],y/row['height'],width/row['width'],height/row['height']]
    neck=pose.get('neck',{})
    if neck.get('confidence',0)<rules['minNeckConfidence']:return None
    if neck['y']>=pose['nose']['y']-rules['minNeckDropHeadWidths']*span/row['height']:return None
    if crop[1]+crop[3]>1.0 or abs(angle)>rules['maxEyeTiltDegrees']:return None
    return {'crop':crop,'headSpanPixels':span,'eyeTiltDegrees':angle,'landmarkConfidence':sum(v['confidence'] for v in points)/len(points),'points':pose}


def candidates(scan, config, species):
    rules=config['rules']; accepted=[]; rejected=[];seen=set()
    border=config['photoBorder']
    aspect_ratio=max((s['height']-2*border)/(s['width']-2*border) for s in config['photoSlots'])
    for row in scan['records']:
        reason=None
        animals=row.get('animals',[])
        if row['status']!='decoded':reason=row['status']
        elif not animals:reason='no_animal_detected'
        elif rules['requireSingleAnimal'] and len(animals)!=1:reason='multiple_animals'
        elif row.get('humanFaceCount',0)>rules['maxHumanFaces']:reason='human_face_present'
        elif row.get('textArea',0)>rules['maxTextArea']:reason='text_area_exceeds_draft_limit'
        elif animals[0]['confidence']<rules['minAnimalConfidence']:reason='animal_confidence_below_draft_limit'
        elif species!='auto' and animals[0]['species']!=species:reason='species_filter'
        if reason is None:
            animal=animals[0]
            labels={x['label']:x['confidence'] for x in row.get('classification',[])}
            classifier=labels.get(animal['species'],0)
            opposite=labels.get('dog' if animal['species']=='cat' else 'cat',0)
            if labels.get('people',0)>rules['maxPeopleClassificationConfidence']:
                reason='people_classification_exceeds_draft_limit'
            elif classifier < rules['minClassificationConfidence'] or classifier<=opposite:
                reason='species_unconfirmed_by_classifier'
            else:
                head=head_geometry(row,animal,rules,aspect_ratio)
                if not head:reason='head_landmarks_or_resolution_unsuitable'
                elif row['id'] in seen:reason='duplicate_file_content'
                else:
                    seen.add(row['id'])
                    # Explicit composition score, not a claim of aesthetic or identity recognition.
                    score=30*head['landmarkConfidence']+20*min(head['headSpanPixels']/550,1)+10*animal['confidence']+10*classifier
                    accepted.append({**row,'animal':animal,'head':head,'compositionScore':score,'classifierConfidence':classifier})
        if reason:rejected.append({'id':row.get('id'),'relativePath':row['relativePath'],'reason':reason})
    return accepted,rejected


def assign(pool, slots, seed):
    """Exact maximum-weight one-to-one matching over the complete candidate pool."""
    # DP over slot masks, with each source consumed at most once. All candidates considered.
    count=len(slots);dp={0:(0.0,[])}
    for c in sorted(pool,key=lambda c:c['id']):
        next_dp=dict(dp)
        for mask,(value,pairs) in dp.items():
            for i,slot in enumerate(slots):
                if mask&(1<<i):continue
                # Tilt is a soft placement preference. No photo is mirrored or digitally rotated upright.
                tilt_fit=max(0,1-abs(c['head']['eyeTiltDegrees']+slot['rotation'])/60)
                digest=hashlib.sha256(f"{seed}:{c['id']}:{slot['id']}".encode()).digest()
                tie=int.from_bytes(digest[:4],'big')/2**32
                score=c['compositionScore']+8*tilt_fit+5*tie
                new=mask|(1<<i);proposal=value+score
                if new not in next_dp or proposal>next_dp[new][0]:next_dp[new]=(proposal,pairs+[(i,c)])
        dp=next_dp
    return sorted(dp[(1<<count)-1][1]) if count else []


def process(binary, gallery, run, selected, settings=None):
    run_id=load(run/'run.json')['runID']
    for i,c in selected:
        folder=run/'processed'/c['id']
        # Within one invocation, identical source processing can serve a second color variant.
        # Each fresh run creates a new folder and never imports prior processing output.
        if not folder.exists():
            folder.mkdir(parents=True)
            save(folder/'request.json',{'runID':run_id,'box':c['animal']['box'],'sourceID':c['id'],'crop':c['head']['crop'],'processing':settings or {}})
            native(binary,'cutout',gallery/c['relativePath'],folder/'request.json',folder)
        result=load(folder/'processing.json')
        if result.get('runID')!=run_id or result.get('sourceID')!=c['id']:
            raise ValueError('PROCESSING_PROVENANCE_MISMATCH: '+c['relativePath'])
        if result['alphaFraction']<.005 or result['instanceOverlap']<.4:
            raise ValueError(f"CUTOUT_QUALITY_REVIEW_REQUIRED: {c['relativePath']}")


def build_variant(binary, gallery, config_path, config, run, pool, seed, label):
    by_id={s['id']:s for s in config['photoSlots']}
    policy=fallback_policy(config,len(pool))
    slots=[by_id[s] for s in policy['activeSlots']]
    selected=assign(pool,slots,seed)
    process(binary,gallery,run,selected,config.get('photoProcessing'))
    found={c['animal']['species'] for _,c in selected}
    theme=next(iter(found)) if len(found)==1 else 'mixed'
    words=config['themes'][theme]
    colors,palette_details=palette(config['colorRules']['ovals'])
    papers,paper_details=palette(config['colorRules']['paper'])
    rng=random.Random(seed);rng.shuffle(colors)
    captions=words['captions'].copy();rng.shuffle(captions)
    assignments=[]
    for j,(i,c) in enumerate(selected):
        assignments.append({'slotID':slots[i]['id'],'sourceID':c['id'],'source':c['relativePath'],'cutout':f"processed/{c['id']}/cutout.png",'cutoutSHA256':sha256(run/'processed'/c['id']/'cutout.png'),'mask':f"processed/{c['id']}/mask.png",'maskSHA256':sha256(run/'processed'/c['id']/'mask.png'),'processingRecord':f"processed/{c['id']}/processing.json",'crop':c['head']['crop'],'caption':captions[j%len(captions)],'color':colors[j%len(colors)],'compositionScore':c['compositionScore'],'animalConfidence':c['animal']['confidence'],'classifierConfidence':c['classifierConfidence'],'model':'Apple Vision VNGenerateForegroundInstanceMaskRequest'})
    plan={'version':config['version'],'runID':load(run/'run.json')['runID'],'seed':seed,'paper':papers[seed%len(papers)],'title':words['title'],'badge':words['badge'],'theme':theme,'assignments':assignments,'omittedSlots':policy['omittedSlots'],'mode':policy['mode'],'fallback':policy,'palette':palette_details,'paperPalette':paper_details,'captionsAreObservedEmotions':False}
    save(run/f'{label}.plan.json',plan)
    verify_plan(run,plan)
    (run/'.pending').mkdir(exist_ok=True)
    native(binary,'render',config_path,run/f'{label}.plan.json',run/'.pending'/f'{label}.png')
    return plan


def verify_plan(run, plan):
    run_id=load(run/'run.json')['runID']
    if plan.get('runID')!=run_id:raise ValueError('PLAN_RUN_MISMATCH')
    seen=set()
    for a in plan['assignments']:
        if a['sourceID'] in seen:raise ValueError('DUPLICATE_SOURCE_IN_POSTER')
        seen.add(a['sourceID'])
        base=run/'processed'/a['sourceID']
        metadata=load(base/'processing.json'); call=load(base/'model-call.json')
        if metadata.get('runID')!=run_id or metadata.get('sourceID')!=a['sourceID'] or call.get('runID')!=run_id or call.get('status')!='succeeded':
            raise ValueError('PROCESSING_PROVENANCE_MISMATCH: '+a['slotID'])
        for key in ['cutout','mask']:
            path=(run/a[key]).resolve()
            if path != (base/(key+'.png')).resolve() or not path.is_file() or sha256(path)!=a[key+'SHA256']:
                raise ValueError('PROCESSED_FILE_MISSING_OR_CHANGED: '+a['slotID'])


def write_review(run, plans, report):
    # This is a static local evidence index, not a frontend product or a remote service.
    parts=['<!doctype html><meta charset="utf-8"><title>宠物盯 · 本轮生成记录</title>',
           '<style>body{font:16px system-ui;margin:32px;background:#f6f4ee;color:#241d19}section{display:flex;gap:24px;flex-wrap:wrap}figure{margin:0 0 24px}img.poster{width:340px;max-width:90vw}img.sample{width:200px;background:#ddd}table{border-collapse:collapse}td,th{padding:8px;border-bottom:1px solid #ccc}code{font-size:12px}</style>',
           '<h1>宠物盯 · 本轮生成记录</h1><p>全流程本机处理 · 原图只读 · 仅引用本次运行文件</p>',
           f"<p>{report['totalImages']} 张图片 / {report['candidateCount']} 张候选 / {report['processedImages']} 张本轮加工。</p><section>"]
    for name,plan in plans.items():parts.append(f'<figure><img class="poster" src="{name}.png"><figcaption>{name} · seed {plan["seed"]} · {len(plan["assignments"])} 张<br>{html.escape(plan["fallback"]["output"])}</figcaption></figure>')
    parts.append('</section><h2>原图与本轮抠图对照</h2>')
    shown=set()
    for plan in plans.values():
        for a in plan['assignments']:
            if a['sourceID'] in shown:continue
            shown.add(a['sourceID']);base='processed/'+a['sourceID']
            parts.append(f'<figure><figcaption>{html.escape(a["source"])}</figcaption><img class="sample" src="{base}/source-normalized.png"> <img class="sample" src="{base}/cutout.png"></figure>')
    parts.append('<h2>槽位来源</h2><table><tr><th>版本</th><th>槽位</th><th>原片</th><th>加工文件</th></tr>')
    for name,plan in plans.items():
        for a in plan['assignments']:parts.append(f'<tr><td>{name}</td><td>{a["slotID"]}</td><td>{html.escape(a["source"])}</td><td><code>{a["cutout"]}</code></td></tr>')
    parts.append('</table>')
    (run/'review.html').write_text('\n'.join(parts),encoding='utf-8')


def write_record(run, plans, report):
    lines=['宠物盯 · 本次自动运行记录', f'运行编号：{report["runID"]}',
           f'版本：{report["templateVersion"]}；扫描解码图片：{report["totalImages"]}；合格候选：{report["candidateCount"]}；实际加工不同原片：{report["processedImages"]}。',
           '选片与分配：程序自动完成；无手选清单、手工蒙版或历史加工缓存。',
           '图片模型：Apple Vision 系统内置模型；实际调用如下（具体 request revision 见 model-calls.json）：']
    lines += [f'  {name}: {count} 次' for name,count in report['requestCounts'].items()]
    lines += ['曝光与边缘修正是确定性本机算法，不另算模型调用。', '']
    for name,plan in plans.items():
        lines += [f'{name}.png / seed {plan["seed"]} / 兜底：{"是" if plan["fallback"]["triggered"] else "否"} / {plan["mode"]}',plan['fallback']['output']]
        by_id={a['slotID']:a for a in plan['assignments']}
        for slot in load(run/'template.snapshot.json')['photoSlots']:
            a=by_id.get(slot['id'])
            lines.append(f'  {slot["id"]}: {a["source"]} → {a["cutout"]}' if a else f'  {slot["id"]}: 隐藏照片、彩底、边框和短句（照片不足兜底）')
        lines.append('')
    lines += ['以上路径均相对于本次输出目录；完整哈希、裁切、蒙版与模型记录见 *.plan.json、processed/ 和 artifacts.json。',
              '运行成功不代替人工视觉确认；系统模型输出在不同系统版本间可能变化。']
    (run/'运行记录.txt').write_text('\n'.join(lines)+'\n',encoding='utf-8')


def artifact_manifest(run):
    files=[run/'lemon.png',run/'alternate.png',run/'lemon.plan.json',run/'alternate.plan.json',run/'template.snapshot.json']
    files += [p for p in sorted((run/'processed').glob('*/*')) if p.is_file()]
    return {str(p.relative_to(run)):{'sha256':sha256(p),'bytes':p.stat().st_size} for p in files}


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('gallery',type=Path)
    parser.add_argument('--seed',type=int,default=42)
    parser.add_argument('--species',choices=['auto','cat','dog'],default='auto')
    parser.add_argument('--output',type=Path)
    parser.add_argument('--config',type=Path,default=ROOT/'config/template.json')
    args=parser.parse_args()
    gallery=args.gallery.expanduser().resolve()
    run=(args.output or ROOT/'runs'/(datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')+'-'+uuid.uuid4().hex[:8])).resolve()
    if run==gallery or gallery in run.parents:raise ValueError('OUTPUT_MUST_BE_OUTSIDE_GALLERY')
    run.mkdir(parents=True,exist_ok=False)
    run_id=uuid.uuid4().hex
    started=datetime.now(timezone.utc).isoformat()
    stage='preflight'
    save(run/'run.json',{'runID':run_id,'startedAt':started,'status':'running','templateRoot':str(ROOT),'gallery':str(gallery),'seed':args.seed,'species':args.species})
    print('RUN: '+str(run),flush=True)
    try:
        if not gallery.is_dir():raise ValueError('GALLERY_NOT_FOUND: '+str(gallery))
        stage='validate_configuration'
        config=load(args.config)
        validate_config(config)
        save(run/'template.snapshot.json',config)
        save(run/'layout-slots.json',slot_projection(config))
        source_hashes={str(p.relative_to(ROOT)):sha256(p) for p in sorted((ROOT/'src').glob('*')) if p.is_file()}
        stage='compile_runtime'
        binary=compile_runtime(run)
        stage='scan_gallery'
        native(binary,'scan',gallery,run/'scan')
        scan=load(run/'scan/scan.private.json')
        native(binary,'contacts',run/'scan/scan.private.json',run/'contact-sheets')
        pool,rejected=candidates(scan,config,args.species)
        save(run/'selection.json',{'candidateCount':len(pool),'candidates':pool,'rejected':rejected,'rejectionCounts':dict(Counter(x['reason'] for x in rejected)),'ruleStatus':config['rules']['status']})
        print(f'Candidates: {len(pool)}',flush=True)
        plans={}
        for i,label in enumerate(['lemon','alternate']):
            stage='process_and_render_'+label
            plans[label]=build_variant(binary,gallery,run/'template.snapshot.json',config,run,pool,args.seed+i,label)
        processed=list((run/'processed').glob('*/processing.json')) if (run/'processed').exists() else []
        calls=collect_model_calls(run)
        save(run/'model-calls.json',calls)
        stage='verify_and_publish'
        for plan in plans.values():verify_plan(run,plan)
        if source_hashes!={name:sha256(ROOT/name) for name in source_hashes}:
            raise ValueError('RUNTIME_CHANGED_DURING_RUN: rerun with unchanged package sources')
        report={'status':'generated_pending_visual_review','runID':run_id,'startedAt':started,'finishedAt':datetime.now(timezone.utc).isoformat(),'templateVersion':config['version'],'totalImages':sum(r['status']=='decoded' for r in scan['records']),'inventoriedFiles':len(scan['records']),'scanFailures':scan['failures'],'candidateCount':len(pool),'processedImages':len(processed),'actualModelCalls':len(calls),'requestCounts':dict(Counter(c['request'] for c in calls)),'posters':list(plans),'fallback':{k:v['fallback'] for k,v in plans.items()},'manualPhotoSelection':False,'manualMasks':False,'externalModelCalls':0,'crossDeviceTested':False,'appIntegrated':False,'rulesConfirmed':False,'fallbackAuthorized':True,'os':platform.mac_ver()[0],'architecture':platform.machine(),'python':platform.python_version(),'sourceFiles':{str(p.relative_to(ROOT)):sha256(p) for p in sorted((ROOT/'src').glob('*')) if p.is_file()},'configSHA256':sha256(run/'template.snapshot.json')}
        for label in plans:(run/'.pending'/f'{label}.png').replace(run/f'{label}.png')
        save(run/'artifacts.json',{'runID':run_id,'files':artifact_manifest(run)})
        save(run/'report.json',report);write_review(run,plans,report);write_record(run,plans,report)
        state=load(run/'run.json');state.update(status='succeeded',finishedAt=report['finishedAt']);save(run/'run.json',state)
        print('OUTPUT: '+str(run),flush=True)
    except Exception as error:
        calls=collect_model_calls(run)
        save(run/'model-calls.json',calls)
        diagnostics=[]
        for p in sorted((run/'processed').glob('*/processing-failure.json')):
            diagnostics.append({'file':str(p.relative_to(run)),**load(p)})
        scan_path=run/'scan/scan.private.json'
        if scan_path.exists():
            diagnostics += [{'source':r['relativePath'],'status':r['status'],'error':r.get('error')} for r in load(scan_path)['records'] if r['status'] in ['decode_failed','analysis_failed']]
        enumeration_failure=run/'scan/enumeration-failure.json'
        if enumeration_failure.exists():diagnostics.append(load(enumeration_failure))
        save(run/'failure.json',{'status':'failed','runID':run_id,'stage':stage,'message':str(error),'type':type(error).__name__,'command':getattr(error,'details',None),'diagnostics':diagnostics,'actualModelCalls':len(calls),'fallbackTriggered':False})
        state=load(run/'run.json');state.update(status='failed',stage=stage);save(run/'run.json',state)
        for filename in ['lemon.png','alternate.png','report.json']:
            (run/filename).unlink(missing_ok=True)
        print('FAILURE RECORD: '+str(run/'failure.json'),file=sys.stderr)
        raise


if __name__=='__main__':
    try:main()
    except Exception as e:print('ERROR: '+str(e),file=sys.stderr);sys.exit(1)
