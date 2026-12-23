"""Place a freshly segmented head and print at the final resolution."""
import json
from pathlib import Path
from PIL import Image,ImageChops
import numpy as np
from head import isolate
from native import Reject
from layout import SLOT as DESIGN_SLOT

ZOOM = 1.20
def portrait_slot():
    x,y,w,h = DESIGN_SLOT
    dx = round((w-16)*(ZOOM-1)/2)
    dy = round((h-15)*(ZOOM-1)/2)
    return x-dx,y-dy,w+2*dx,h+2*dy

SLOT = portrait_slot()
from screenprint import print_head

def settings():
    data=json.loads(Path(__file__).with_name('warm-print.json').read_text(encoding='utf-8'))
    lo,hi=data['pitchLimits']
    if (data['name']!='warm-print' or not 8<=lo<=hi<=32 or not .05<=data['strength']<=.65
        or not 5<=data['periodsAcrossEyes']<=25 or not 1<=data['maxScale']<=3
        or not 0<data['hairInk']<=1 or not 0<data['warmth']<.5 or not .1<data['faceMidtone']<.9):
        raise ValueError('印刷参数超出范围')
    return data

def placement(size, landmarks, front, span):
    x,y,w,h=SLOT
    mw,mh=size
    cx,cy=x+round((w-mw)/2),y+round((h-mh)/2)
    controls=[(k,landmarks[k].mean(0)) for k in ('leftEye','rightEye','outerLips')]
    r=max(6,round(.104*span))
    candidates=[]
    for a in set([cx,x+5,x+w-mw-5,max(x+5,cx-30),min(x+w-mw-5,cx+30)]):
        for b in set([cy,y+h-mh-5,min(y+h-mh-5,cy+30)]):
            if not x<=a<=x+w-mw or not y<=b<=y+h-mh:
                continue
            covered=[]
            for k,(u,v) in controls:
                px,py=round(a+u),round(b+v)
                covered.append(float(np.mean(front[py-r:py+r,px-r:px+r]))/255)
            candidates.append((max(0,max(covered)-.035)*3500+abs(a-cx)+abs(b-cy),a,b,max(covered)))
    _,a,b,cover=min(candidates)
    if cover>.18:
        raise Reject('星贴遮住主要眼口，无法在头像槽内调整')
    return (a,b),round(cover,4)

def prepare(im,c,d,front,profile,entry):
    failures=[]
    for compact in (False,True):
        info={'compact':compact}
        entry.setdefault('checks',[]).append(info)
        try:
            cut,skin,box=isolate(im,c,info,compact=compact)
            scale=min((SLOT[2]-16)/cut.width,(SLOT[3]-15)/cut.height)
            if scale>profile['maxScale']*ZOOM:
                raise Reject('有效头部像素不足，放大会损失细节')
            size=(round(cut.width*scale),round(cut.height*scale))
            features={k:(np.asarray(points)*im.size-box[:2])*(np.array(size)/cut.size) for k,points in c['lm'].items()}
            span=float(np.linalg.norm(features['leftEye'].mean(0)-features['rightEye'].mean(0)))
            if span<122: raise Reject('五官在成品上太小')
            xy,cover=placement(size,features,front,span)
            head=cut.resize(size,Image.Resampling.LANCZOS)
            areas=skin.resize(size,Image.Resampling.LANCZOS)
            alpha=np.asarray(head.getchannel('A'))
            for key in ('leftEye','rightEye','outerLips','nose'):
                pts=np.rint(features[key]).astype(int)
                if (np.any(pts<0) or np.any(pts>=size) or alpha[pts[:,1],pts[:,0]].min()<216):
                    raise Reject('五官有缺口')
            break
        except Reject as exc:
            info['reason']=str(exc)
            failures.append(str(exc))
    else:
        raise Reject(' / '.join(dict.fromkeys(failures)))
    info['result']='pass'
    period=round(float(np.clip(span/profile['periodsAcrossEyes'],*profile['pitchLimits'])),1)
    if abs(period-16)<.2:period=16
    metrics={'profile':profile['name'],'pitch':period,'eyeSpan':round(span,2),'strength':profile['strength']}
    printed=print_head(head,features,period,profile['strength'],areas,profile,metrics)
    if ImageChops.difference(printed.getchannel('A'),head.getchannel('A')).getbbox():
        raise RuntimeError('印刷改变了头像透明通道')
    cut.save(d/'head.png')
    printed.save(d/'photo_1.png')
    entry.update(crop=box,origin=list(xy),size=list(printed.size),print=metrics,eyeMouthOverlap=cover)
    return xy
