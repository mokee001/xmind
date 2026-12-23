"""Pre-matting proxies only. Final mask checks run after segmentation."""
import numpy as np
from PIL import ImageFilter
def estimate(im,c):
    a=np.asarray(im.filter(ImageFilter.GaussianBlur(1.4)),float)
    h,w=a.shape[:2]
    x,y,fw,fh=np.array(c['face'])*[w,h,w,h]
    def pixels(s,t):
        return a[np.clip(np.rint(t).astype(int),0,h-1),np.clip(np.rint(s).astype(int),0,w-1)]
    metrics={}
    for part,axis in [('top',0),('left',-1),('right',1)]:
        t=np.linspace(-.35,.28,16)[:,None]
        k=np.linspace(.48,1.25,28)[None,:]
        u,v=(x+t*fw,y-k*fh) if not axis else (x+axis*k*fw,y+t*fh)
        visible=(u>0)&(v>0)&(u<w-1)&(v<h-1)
        p=pixels(u,v)
        distance=np.linalg.norm(p[:,2:]-p[:,:-2],axis=-1)/1.732
        distance*=visible[:,2:]&visible[:,:-2]
        principal=np.max(distance,axis=1)
        extras=np.maximum(0,(distance>30).sum(axis=1)-3)
        metrics[part]=float(np.median(np.clip(principal/60,0,1)/(1+extras*.11)))
    jaw=np.array(c['lm']['faceContour'][5:12])*[w,h]
    metrics['jaw']=float(np.clip(np.median(np.linalg.norm(pixels(jaw[:,0],jaw[:,1]-.042*fh)-pixels(jaw[:,0],jaw[:,1]+.042*fh),axis=1))/83,0,1))
    # Estimate the colour difference between lateral hair and clothes at the shoulders.
    gap=[]
    for sign in (-1,1):
        def region(dx,dy):
            xx,yy=np.meshgrid(np.linspace(-.08,.08,10),np.linspace(-.07,.07,8))
            return np.median(pixels(x+sign*(dx+xx)*fw,y+(dy+yy)*fh),axis=(0,1))
        gap.append(np.linalg.norm(region(.51,.22)-region(.75,.84)))
    metrics['hairVsClothing']=float(np.clip(min(gap)/96,0,1))
    ease=np.dot(list(metrics.values()),[.18,.16,.16,.25,.25])
    c['separation']={k:round(v,3) for k,v in metrics.items()}
    c['ease']=round(float(ease),3)
    return c
