"""Warm, low frequency photographic screen for the isolated portrait."""
import numpy as np
from PIL import Image,ImageFilter
from head import smooth

def _paper_adjustment(original, lum, alpha, mix, features, x, y, eye, radius, profile, metrics):
    # Work in eye-relative coordinates so framing and head tilt do not change
    # the measurement. Ignore transparent pixels and hair crossing the face.
    axis=(features['rightEye'].mean(0)-features['leftEye'].mean(0))/radius
    u=((x-eye[0])*axis[0]+(y-eye[1])*axis[1])/radius
    v=((y-eye[1])*axis[0]-(x-eye[0])*axis[1])/radius
    region=(abs(u)<.67)&(v>.25)&(v<.88)&(mix>.62)&(alpha>=245)
    if np.count_nonzero(region)<100:
        raise ValueError('面部有效区域不足，无法校准印刷色调')
    mid=float(np.median(lum[region]))
    warmth=float(np.median((original[:,:,0]-original[:,:,1])[region]))
    dark_hair=(v<-.45)&(v>-1.64)&(mix<.15)&(alpha>=245)&(lum>.012)
    hair=float(np.median(lum[dark_hair])) if dark_hair.any() else .5
    cool=float(np.clip((profile['warmth']-warmth)/.071,0,1))
    bright=float(np.clip((mid-profile['faceMidtone'])/.09,0,1))
    deep=float(smooth((.46-hair)/.32))
    metrics.update(faceMedian=round(mid,4),redGreen=round(warmth,4),
                   hairMedian=round(hair,4),warmCorrection=round(cool,3),
                   lightCorrection=round(bright,3),darkHair=round(deep,3))
    # Lower the paper white in broad, flat, bright areas. Keep highlights on
    # the glasses and avoid turning the frames or pupils orange.
    ink=mix*smooth((lum-.19)/.32)*(1-smooth((lum-.85)/.15))
    # Preserve the light on the bridge and local contours of the original.
    shade=1.36-1.88*np.exp(-((u/.455)**2+((v-.49)/.7)**2))
    transfer=cool*np.array([.036,-.032,-.046],np.float32)
    skin_delta=ink[:,:,None]*(transfer-.046*bright*shade[:,:,None])
    # Retain dark hair colour. A warm black point leaves room for ink dots.
    dark=(1-mix)*deep*(1-smooth((lum-.24)/.48))
    hair_delta=dark[:,:,None]*np.array([.086,.057,.054],np.float32)
    return np.clip(original+skin_delta+hair_delta,0,1),deep,bright

def print_head(im,features,period,amount,skin=None,profile=None,metrics=None):
    w,h=im.size
    y,x=np.indices((h,w),dtype='float32')
    original=np.asarray(im,dtype='float32')[:,:,:3]/255.
    lum=original@np.array([.299,.587,.114],np.float32)
    # Local shadow recovery uses the original features and retains their coordinates.
    eye=np.mean([features['leftEye'].mean(0),features['rightEye'].mean(0)],axis=0)
    radius=np.linalg.norm(features['leftEye'].mean(0)-features['rightEye'].mean(0))
    if not np.isfinite(radius) or radius<1:
        raise ValueError('无法根据眼部关键点计算网距')
    local=np.exp(-.57*(((x-eye[0])/radius)**2+((y-eye[1]-.28*radius)/radius)**2))
    boost=np.clip((.54-float(np.median(lum[local>.71])))*.78,0,.119)
    if metrics is not None:
        metrics['shadowLift']=round(float(boost),4)
    deep=bright=0.
    mix=np.asarray(skin.filter(ImageFilter.GaussianBlur(22)),np.float32)/255. if skin is not None else None
    if profile is not None:
        if mix is None:
            raise ValueError('暖调试印缺少面部区域')
        if metrics is None:
            metrics={}
        original,deep,bright=_paper_adjustment(original,lum,np.asarray(im.getchannel('A')),mix,features,x,y,eye,radius,profile,metrics)
        lum=original@np.array([.299,.587,.114],np.float32)
    original=np.clip(original+boost*local[:,:,None]*np.sin(np.pi*np.sqrt(lum))[:,:,None],0,1)
    lum=original@np.array([.299,.587,.114],np.float32)
    paper=np.array([1.,.968,.93],np.float32)
    seed=np.random.default_rng(85)
    tone=np.clip((original-.46)*1.092+.46,0,1)
    tone=tone*paper+np.array([.065,.018,.010],np.float32)*np.sin(np.pi*lum[:,:,None])
    tone+=np.clip((.105-lum)[:,:,None],0,.105)*np.array([.19,.115,.065],np.float32)
    # Modulate dot area rather than uniformly tint the photograph. At high
    # coverage the unprinted holes become the smaller circles.
    def cell(u,v):
        return np.hypot((u+.5)%1-.5,(v+.5)%1-.5)
    def screen(px,py):
        u,v=(px+py)/(period*2**.5),(py-px)/(period*2**.5)
        r=cell(u,v)
        ri=cell(u+.5,v+.5)
        return np.where(r<=.5,np.pi*r*r,1-np.pi*ri*ri)
    coverage=1-np.asarray(Image.fromarray((lum*255).astype('uint8')).filter(ImageFilter.GaussianBlur(period*.19)),dtype='float32')/255.
    threshold=sum(screen(x+i,y+j) for i in [-.24,.24] for j in [-.24,.24])*.25
    # Keep eyes and lips legible, but let ink carry across the rest of the face.
    feature=np.zeros_like(lum)
    for name,weight in [('leftEye',.83),('rightEye',.83),('outerLips',.52),('nose',.20)]:
        pts=features[name]
        center=pts.mean(0)
        rx,ry=np.maximum(np.ptp(pts,axis=0)*np.array([.69,.75]),[32,29])
        feature=np.maximum(feature,weight*np.exp(-(((x-center[0])/rx)**2+((y-center[1])/ry)**2)**1.45))
    mid=smooth((lum-.024)/.30)
    strength=amount*(1-feature)*(.22+.78*mid)*(.61+.39*local)
    if skin is not None:
        ink=.29+(profile['hairInk']-.29)*deep if profile is not None else .29
        strength*=ink+(1-ink)*mix
        if profile is not None:
            strength*=1+.85*deep*(1-mix)*(1-mid)+.07*bright*mix
            coverage=np.clip(coverage+.046*bright*mix*(1-feature),0,1)
        detail=lum-np.asarray(Image.fromarray((lum*255).astype('uint8')).filter(ImageFilter.GaussianBlur(2.2)),np.float32)/255
        tone+=(.45-.65*deep)*detail[:,:,None]*(1-mix[:,:,None])
        tone=original+(.55+.45*mix[:,:,None])*(tone-original)
    # Reduce excessive chroma in saturated patches, especially coloured hair.
    # No saturation gain is applied. Keep the intended warm paper and printed inks.
    chroma=np.ptp(original,axis=2)
    sat=1-.18*smooth((chroma-.34)/.30)
    neutral=(tone@np.array([.299,.587,.114],np.float32))[:,:,None]
    tone=neutral+(tone-neutral)*sat[:,:,None]
    if metrics is not None:
        metrics['minSaturationScale']=round(float(sat.min()),4)
    # Fine hairs keep the photographic edge even on light and patterned backgrounds.
    edge=np.asarray(im.getchannel('A').filter(ImageFilter.MinFilter(9)).filter(ImageFilter.GaussianBlur(2)),np.float32)/255.
    strength*=edge
    dot=np.zeros_like(tone)
    for channel,shift in enumerate([-.021,0.,.018]):
        ink=smooth((coverage+.017+shift-threshold)/.17+.5)
        dot[:,:,channel]=np.asarray(Image.fromarray((ink*255).astype('uint8')).filter(ImageFilter.GaussianBlur(.85)),np.float32)/255.
    # Tinted shadows, warm light gaps and a little paper grain.
    diff=(coverage[:,:,None]-dot)*strength[:,:,None]
    color=tone+diff*np.where(diff<0,np.array([.76,1.08,1.11]),np.array([1.12,1.02,.90]))
    color=original*(1-edge[:,:,None])+color*edge[:,:,None]
    color+=seed.normal(0,.010,(h,w,1))
    res=Image.fromarray((color*255+.5).clip(0,255).astype(np.uint8))
    res.putalpha(im.getchannel('A'))
    return res
