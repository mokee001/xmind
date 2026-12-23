"""Fresh album walk, local Vision screening and measurement for GO."""
import json
import math
import os
import re
import time
from pathlib import Path
import numpy as np
from PIL import Image, UnidentifiedImageError
from separation import estimate
from native import V, objc, VisionError, Reject, rgb, handler, execute, box, points


PHOTOS={'.jpeg','.jpg','.webp','.heif','.heic','.png','.avif','.tif','.tiff','.jpe','.jfif'}
RISK_TAGS={'screenshot','screen_shot','document','receipt','passport','identity_document','credit_card',
           'nudity','violence','medical_imaging','surveillance','bank_statement','chat_screenshot'}
PRIVATE=re.compile(r'\b\d{13,19}\b|\b1[3-9]\d{9}\b|\b[\w.+-]+@[\w.-]+\.\w+|银行卡|身份证|密码|病历|password|passcode',re.I)


def _screen(text, codes, tags):
    if codes or set(tags) & RISK_TAGS:
        return True
    if len(text)>15 or sum(math.prod(box(t)[2:]) for t in text)>.10:
        return True
    for observation in text:
        # Process recognized text on device only; never persist OCR strings.
        for candidate in observation.topCandidates_(1):
            if PRIVATE.search(str(candidate.string()).replace(' ','')):
                return True
    return False


def analyze(p,report):
    if any(t in p.stem.casefold() for t in ('截图','截屏','screenshot','screen shot')):
        return '截图',[]
    im,_,orig=rgb(p,768)
    w,h=im.size
    if min(orig)<360:
        return '原片尺寸太小',[]
    with objc.autorelease_pool():
        v=handler(im)
        q=V.VNDetectFaceCaptureQualityRequest.alloc().init()
        execute(v,[q],report)
        people=sorted(q.results(),key=lambda f:(-box(f)[2],*box(f)[:2]))
        if not people:
            return '无人脸',[]
        boxes=[box(f) for f in people]
        if max(b[2]*w for b in boxes)<65:
            return '脸部占比太小',[]
        cls=V.VNClassifyImageRequest.alloc().init()
        read=V.VNRecognizeTextRequest.alloc().init()
        read.setRecognitionLevel_(V.VNRequestTextRecognitionLevelFast)
        bar=V.VNDetectBarcodesRequest.alloc().init()
        req=V.VNDetectFaceLandmarksRequest.alloc().init()
        execute(v,[req,cls,read,bar],report)
        tags=[str(t.identifier()) for t in cls.results() if t.confidence()>.1]
        if _screen(read.results(),bar.results(),tags):
            return '本地风险或信息密度筛查未通过',[]
        inst=[]
        for i,f in enumerate(people):
            x,y,a,b=boxes[i]
            if a<=0 or b<=0 or min(x,1-x)<.74*a or y<.94*b or y+.57*b>.99 or a*w*max(orig)/max(w,h)<205:
                continue
            if any(j!=i and abs(x-u)<.70*a+.55*wa and abs(y-vy)<.78*b+.45*hb
                   for j,(u,vy,wa,hb) in enumerate(boxes)):
                continue
            sf=min(req.results(),key=lambda r:math.dist(box(r),boxes[i]),default=None)
            if sf is None or math.dist(box(sf),boxes[i])>min(.14,.42*max(a,b)):
                continue
            lm=points(sf)
            if any(len(lm.get(k,()))<count for k,count in
                   [('faceContour',12),('leftEye',3),('rightEye',3),('outerLips',4),('nose',3)]):
                continue
            if not all(math.isfinite(s) and 0<s<1 for group in lm.values() for pt in group for s in pt):
                continue
            area=(round((x-.39*a)*w),round((y-.42*b)*h),round((x+.39*a)*w),round((y+.4*b)*h))
            patch=im.crop(area)
            if min(patch.size)<12:
                continue
            gray=np.asarray(patch.convert('L'),float)
            mean=float(gray.mean())
            sharp=float(np.abs(np.diff(gray,axis=0)).mean()+np.abs(np.diff(gray,axis=1)).mean())
            if sharp<3 or mean<35 or mean>238 or gray.std()<12:
                continue
            quality=f.faceCaptureQuality()
            yaw=f.yaw()
            if yaw is not None and abs(float(yaw))>1.04:
                continue
            lips=np.array(lm['outerLips'])
            expression=np.ptp(lips[:,1])/b+np.ptp(lips[:,0])/a*.55
            inst.append(dict(index=i,face=boxes[i],otherFaces=[o for j,o in enumerate(boxes) if i!=j],
                             yaw=round(float(yaw),3) if yaw is not None else None,lm=lm,
                             expr=round(float(expression),3),q=float(quality) if quality is not None else None,
                             dim=orig,headroom=round(y/b,3),side=round(min(x,1-x)/a,3),single=len(people)==1,
                             meanLuma=round(mean,2),contrast=round(float(gray.std()),2),
                             colorClipped=round(float(np.mean(np.max(np.asarray(patch),axis=2)>=253)),4)))
        return ('candidate' if inst else '边界、关键点、角度、相邻人物或成像不合格'),[estimate(im,c) for c in inst]


def _files(album, out):
    def fail(err):
        raise err
    if not album.is_dir():
        raise NotADirectoryError('图库不可用')
    files=[]
    bundle=Path(__file__).resolve().parent.parent
    for root,dirs,names in os.walk(album,followlinks=False,onerror=fail):
        here=Path(root)
        dirs[:]=[d for d in dirs if not d.startswith('.') and not d.casefold().endswith('.photoslibrary')
                 and not (here/d).is_symlink() and (here/d).resolve() not in (out.resolve(),bundle)
                 and not (here/d/'.go-output').is_file()]
        for name in names:
            p=here/name
            if name.startswith('.') or p.suffix.casefold() not in PHOTOS or p.is_symlink():
                continue
            if p.is_file():
                files.append(p)
    return sorted(files,key=lambda p:p.relative_to(album).as_posix())


def scan(album,out,report):
    start=time.monotonic()
    files=_files(album,out)
    report.setdefault('calls',{})
    report.update(total=len(files),candidatePhotos=0,candidateFaces=0,pending=0,qualified=0,excluded=0)
    data=dict(total=len(files),inputs=[],candidates=[],pendingNames=[])
    try:
        for n,p in enumerate(files,1):
            name=p.relative_to(album).as_posix()
            try:
                status,inst=analyze(p,report)
            except (Reject, Image.DecompressionBombError) as exc:
                status,inst='排除 '+str(exc),[]
            except UnidentifiedImageError:
                status,inst='无法解码的图片格式',[]
            except OSError as exc:
                if 'truncated' in str(exc).casefold():
                    status,inst='照片数据损坏',[]
                else:
                    data['pendingNames'].append(name)
                    report['pending']+=1
                    status,inst='待读取 '+type(exc).__name__,[]
            data['inputs'].append([n,name,status])
            if inst:
                report['candidatePhotos']+=1
            report['candidateFaces']+=len(inst)
            for c in inst:
                data['candidates'].append(dict(c,file=name,n=n))
            if n%20==0 or n==len(files):
                print(f"已检查 {n}/{len(files)} 张，初筛 {report['candidateFaces']} 个头像",flush=True)
        data['state']='scanned'
    except Exception as exc:
        data.update(state='error',reason=f'{type(exc).__name__}: {exc}',file=name)
        raise
    finally:
        data.update(seconds=round(time.monotonic()-start,2),calls=dict(report['calls']))
        (out/'scan.json').write_text(json.dumps(data,ensure_ascii=False,indent=2,allow_nan=False),encoding='utf-8')
    return data
