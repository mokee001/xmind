"""Derive the head matte from this run's Vision instance and face measurements.
No template photo, per-subject coordinates or precomputed trimap.
"""
import numpy as np
from PIL import Image, ImageDraw, ImageFilter
from native import Reject
from locks import tips

def smooth(x):
    x=np.clip(x,0,1)
    return x*x*(3-2*x)

def gray(x):
    return Image.fromarray(np.clip(x*255+.5,0,255).astype('uint8'))

def blur(x,r):
    return np.asarray(gray(x).filter(ImageFilter.GaussianBlur(r)),np.float32)/255

def curve(points):
    # Catmull-Rom interpolation of Vision's ordered face contour
    p=np.vstack((points[0],points,points[-1]))
    t=np.linspace(0,1,16,endpoint=False)[:,None]
    out=[]
    for a,b,c,d in zip(p,p[1:],p[2:],p[3:]):
        out.append(b+.5*((c-a)*t+(2*a-5*b+4*c-d)*t**2+(3*(b-c)+d-a)*t**3))
    return np.vstack(out+[points[-1:]])

def path_for_side(rgb,matte,cx,cy,width,side,roll,shift,compact):
    """Track one connected image boundary. Prefer Vision transitions; use local
    colour edges with a curved shape prior where shoulders enter the instance."""
    t=np.linspace(-.66,1.16,260)[:,None]
    rad=np.linspace(.18,1.15,195)[None,:]
    baseline=shift-roll*np.clip(t,-.70,.30)*.60
    lean=side*roll
    def read(a,delta):
        x=np.rint(cx+width*(baseline+side*(rad+delta))).astype(int)
        y=np.rint(cy+width*t).astype(int)
        return a[np.clip(y,0,a.shape[0]-1),np.clip(x,0,a.shape[1]-1)]
    outer=read(matte,.025)
    inner=read(matte,-.025)
    gap=inner-outer
    lc=read(rgb,-.023)
    rc=read(rgb,.023)
    edge=np.clip(np.linalg.norm(lc-rc,axis=2)/90,0,1)
    prior=.761+.03*lean-.13*np.maximum(-t-.25,0)**2
    prior-=np.minimum(.30,(.20-lean*.44+compact*.08)*np.maximum(t-.11,0))
    prior-=.13*smooth((t-.64)/.46)
    cost=((rad-prior)/.19)**2
    cost+=2.4*(1-inner)-4.5*np.maximum(gap,0)-.80*edge
    # Hair against coloured fabric, including the collar and the other shoulder.
    sat=lc.max(2)-lc.min(2)
    cost+=smooth((t-.11)/.29)*(1.4*smooth((sat-38)/27)+1.45*smooth((lc[:,:,2]-lc[:,:,0]-6)/23))
    cost+=4.4*smooth((.58-rad)/.125)*(1-smooth((t-.15)/.39))
    choices=np.arange(-3,4)
    prev=cost[0]
    back=[]
    for row in cost[1:]:
        ext=np.pad(prev,3,constant_values=1e6)
        opts=np.stack([ext[k:k+len(prev)] for k in range(7)])+.23*choices[:,None]**2
        back.append(np.argmin(opts,axis=0)-3)
        prev=row+np.min(opts,axis=0)
    j=int(np.argmin(prev))
    trace=[j]
    for step in back[::-1]:
        j+=step[j]
        trace.append(j)
    r=rad[0,trace[::-1]]
    # Smooth unstable local transitions, while retaining soft extremities of a true silhouette.
    kernel=np.exp(-.5*(np.arange(-15,16)/5)**2)
    r=np.convolve(np.pad(r,15,mode='edge'),kernel/kernel.sum(),'valid')
    return t.ravel(),r,baseline.ravel()

def isolate(im,c,metrics,compact=False):
    ow,oh=im.size
    lm={k:np.asarray(v,dtype=np.float32)*np.array([ow,oh],np.float32) for k,v in c['lm'].items()}
    left,right=(lm[n].mean(0) for n in ('leftEye','rightEye'))
    center=(left+right)/2
    span=float(np.linalg.norm(right-left))
    axis=(right-left)/max(span,1.)
    normal=np.array([-axis[1],axis[0]],np.float32)
    line=lm['faceContour']
    width=float(np.ptp(line@axis))
    if width<135 or axis[0]<.77 or not .28<span/width<.61 or len(line)<9:
        raise Reject('双眼距离或头部角度不足以可靠去颈')
    if line[0,0]>line[-1,0]:line=line[::-1]
    eye=center
    box=np.rint([*(eye-np.array([1.38,1.62])*width),*(eye+np.array([1.38,1.33])*width)]).astype(int)
    box=np.minimum(np.maximum(box,0),[ow,oh,ow,oh])
    ox,oy=box[:2]
    roi=im.crop(tuple(box))
    w,h=roi.size
    cx,cy=eye-[ox,oy]
    line=line-[ox,oy]
    roll=float(axis[1])
    shift=float(np.clip(((line[0]+line[-1])*.5-[cx,cy])[0]/width,-.16,.16))
    down=float((line-[cx,cy]).dot(normal).max()/width)
    if not .47<down<1.12:raise Reject('下巴定位不可靠')
    color=np.asarray(roi.convert('RGB'),np.float32)
    va=np.asarray(roi.getchannel('A'),np.float32)/255
    blurred=np.asarray(roi.convert('RGB').filter(ImageFilter.GaussianBlur(max(1,width*.007))),np.float32)
    yy,xx=np.indices((h,w),dtype='float32')
    x=(xx-cx)/width
    y=(yy-cy)/width
    u=x*axis[0]+y*axis[1]
    v=y*axis[0]-x*axis[1]
    # A rounded skin-area stencil derived from jaw and forehead, for colour calibration.
    edges=(line-[cx,cy])@axis/width
    arc=np.linspace(0,np.pi,64)
    top=(np.outer(np.cos(arc)*np.ptp(edges)/2+(edges.max()+edges.min())/2,axis)
         +np.outer(-.51*np.sin(arc)-.018,normal))*width+[cx,cy]
    chin=curve(line)
    skin=Image.new('L',(w,h))
    ImageDraw.Draw(skin).polygon([tuple(q) for q in np.rint(np.vstack((chin,top))).astype(int).tolist()],255)
    skin=skin.filter(ImageFilter.GaussianBlur(max(.85,width*.0024)))
    face=np.asarray(skin,np.float32)/255
    lum=color@np.array([.299,.587,.114],np.float32)
    low=blur(lum/255,max(1,width*.004))*255
    detail=np.clip((lum-low)/25,-1,1)
    sample=(v>0)&(v<.43)&(np.abs(u)<.30)&(face>.95)
    if not sample.any():raise Reject('面部采样失败')
    skin_l=float(np.median(low[sample]))
    # Detect head cut off by a photo boundary using continuous segments, not isolated hairs.
    edge_width=min(.42,.7*span/width)
    crown=(np.abs(u-shift)<edge_width)&(v<-.15)&(va>.5)
    if not crown.any():raise Reject('前景缺少头顶')
    high=float(-np.percentile(v[crown],1))
    metrics.update(faceWidth=round(width,1),roll=round(roll,3),crown=round(high,3),chin=round(down,3))
    if high<.47 or high>1.47:raise Reject('发顶高度异常')
    # Suppress other instances outside the active face. The center of the jaw
    # uses ONLY the jaw path, never colour selection (necks have similar colour).
    # Hair has locally oriented fine lines. Woven coats and background noise
    # have much less consistent gradient direction, even in the same colour.
    dy,dx=np.gradient(blur(lum/255,max(.65,width*.001))*255)
    window=width*.026
    xx2=blur(dx**2/36,window)*36
    yy2=blur(dy**2/36,window)*36
    xy2=blur(dx*dy/72+.5,window)*72-36.28
    coherence=np.clip(np.hypot(xx2-yy2,2*xy2)/(xx2+yy2+1.1),0,1)
    field=blur(coherence,width*.018)
    rr,gg,bb=blurred.transpose(2,0,1)
    chroma=blurred.max(2)-blurred.min(2)
    hair=(field>.315)&(bb-rr<8)&(chroma<47)&(low<.79*skin_l)&(face<.08)&(va>.68)
    silhouette=np.zeros_like(x)
    fringe=np.zeros_like(x)
    for side in (-1,1):
        t,r,base=path_for_side(blurred,va,cx,cy,width,side,roll,shift,int(compact))
        rows=y[:,0]
        side_x=side*(x-np.interp(rows,t,base).astype('float32')[:,None])
        radius=np.interp(rows,t,r).astype('float32')[:,None]
        # The cap opens up toward the crown for buns and loose hair.
        rad=radius+.006+.10*smooth((-y-.33)/.29)-.038*smooth((y-.14)/.23)

        distance=rad-side_x
        # The side angled down by head tilt can retain longer, independent locks.
        lean=np.clip(roll*side,-.43,.43)
        # Follow the same lock downwards. Terminate at the first sustained
        # break in oriented hair support instead of tracing the shirt below it.
        sel=hair&(side_x>.235)&(side_x<radius)&(v>.03)
        support=sel.sum(1)/width
        groups=np.arange(.015,1.2,.026)
        samples=np.interp(groups,rows,support,right=0)
        avg=np.convolve(samples,[.15,.25,.30,.2,.1],'same')
        start=max(.09,.27+.4*lean)
        breaks=groups[(avg<.082)&(groups>=start)]
        end=breaks[0] if len(breaks) else groups[-1]
        length=min(down+.19+.185*lean,end+.007)
        length=max(length-.092*compact,start)
        metrics['left' if side<0 else 'right']=round(float(length),3)
        delta=length-y
        long=float(smooth((length-.31)/.39))
        # Blend diverging strands into the jaw at short lengths. Following
        # the motion of a longer lock keeps the last pixels pointed.
        support_x=side_x[sel&(y>length-.16)&(y<length-.025)]
        mid=float(np.median(support_x)) if support_x.size>16 else .56
        mid=np.clip(mid,.36,.72)
        center_x=mid+.055*long-.088*long*smooth((delta+.01)/.13)
        center_x+=.07*long*smooth((delta-.11)/.32)
        outer=side*(u-shift*.55)
        gate=.255+.066*smooth((y-.29)/.54)-.19*lean
        inner=gate+.033*np.sin(6.2*y+lean)+.032*y*y-.055*smooth((y-.66)/.26)
        # Use a curved, asymmetrical tip. Its direction comes from this
        # side's hair support. Texture from the source softly breaks up the edge.
        travel=side_x-center_x
        reach=np.maximum(0,delta)
        half=.23*long+.19
        taper=np.sqrt(reach+.001)*half+.35*reach
        tip=np.minimum(delta-.28*(travel-.02)**2,taper-np.abs(travel))
        if long<.45:
            # Ear-length hair follows a swept-back arc close to the cheek.
            tip=delta+.080-.74*np.maximum(side_x-.54,0)-.43*(side_x-.5)**2
            turn=smooth((.92-side_x)/.44)
            sweep=.252+.185*turn+.085*turn**3+.12*long
            tip=np.minimum(tip+.12,sweep-v)
            tip=np.minimum(tip,.27-v+np.clip(-lean,0,.35)*1.18+.24*long)
            # Keep the top and ear but lose dark material immediately below short hair.
            tip+=smooth((.12-abs(tip))/.1)*.025*detail
            tip+=.040*(field-.32)+.014*detail
        tips(side,length,long,mid,lean,width,side_x,y,face,va,radius,field,
             detail,xx2,yy2,xy2,inner,distance,tip,metrics)
        if long<.45:
            tip=np.maximum(tip,np.minimum(length-.046-y,side_x-.56))
        lock=np.minimum(np.minimum(side_x-inner,tip),distance)
        lock=np.minimum(lock,outer-.20+.11*lean)
        fine=smooth((y-length+.31)/.17) if long>.45 else smooth((side_x-.335)/.14)*smooth((y+.44)/.16)
        fine*=smooth((.12-abs(lock))/.095)
        fringe=np.maximum(fringe,fine)
        mask=np.maximum(lock,np.minimum(.105-v,distance))
        # Feather individual strands using the recorded contrast across
        # nearby pixels. The mask never paints into a transparent region.
        pixel_wave=(lum-blur(lum/255,max(1,width*.012))*255)
        stroke=np.clip((pixel_wave+detail*4)/17,-1,1)
        focus=smooth((.075-abs(mask))/.06)*smooth((v-.15)/.20)
        mask+=focus*(.018*stroke+.045*(field-.34))*(1-.92*fine)
        mask+=fine*.0021*stroke
        side_weight=(side_x>=0)
        head=smooth(.5+mask/(.022-.012*fine)+detail*(.21-.12*fine))
        silhouette=np.where(side_weight,head,silhouette)
    # Keep local colour and texture where recorded by the Vision matte.
    # Dark locks against saturated collars receive continuously varying alpha.
    band=smooth((np.maximum(v,y)-.015)/.19)*smooth((np.abs(u)-.18)/.15)
    cloth=np.maximum(smooth((bb-rr-1)/12),smooth((chroma-40)/28))
    # Skin-like regions below and outside the contour cannot be hair.
    warm=smooth((rr-bb-11)/20)
    light=smooth((low/max(skin_l,60)-.57)/.21)
    throat=smooth((v-.32)/.20)*smooth((.63-abs(u))/.18)
    silhouette*=1-band*cloth
    silhouette*=1-smooth((v-.29)/.15)*throat*np.maximum(light,warm*smooth((low/max(skin_l,60)-.31)/.28))
    # Preserve the jaw, eyes and mouth even in very dark or light skin.
    # Remove stray woven fabric on the side where the texture field breaks.
    fabric=smooth((.33-field)/.20)*smooth((v-.28)/.145)
    # Only strong, noisy isotropic patches support the fabric decision.
    weave=blur(abs(detail),width*.024)
    fabric*=smooth((weave-.105)/.13)
    silhouette*=1-.98*fabric*smooth((abs(u)-.36)/.135)
    # Colour fringes from clothing or grass in shoulder gaps.
    local_r,local_g,local_b=color.transpose(2,0,1)
    spill=np.maximum(smooth((local_g-local_r-4)/14),smooth((local_r-local_g-24)/30))
    spill*=smooth((v-.38)/.16)*(1-face)
    silhouette*=1-spill
    # A softly regularized fringe follows genuine texture, not isolated noise.
    norm=blur(silhouette,max(.8,width*.0075))
    limit=smooth((norm-.30)/.40+detail*.17)
    silhouette=limit+(.23+.61*fringe)*(silhouette-limit)
    # Keep the skin of an ear that overlaps the jaw before excluding neck skin.
    ear=smooth((.35-v)/.08)*smooth((.65-np.abs(u-shift))/.070)*smooth((.43-np.abs(v))/.10)
    ear*=smooth((np.abs(u-shift)-.35)/.08)*smooth((v+.08)/.16)
    # Close narrow gaps immediately along the jaw on the ear side.
    raw=va*np.maximum(face,np.maximum(silhouette,ear*smooth((.32-v)/.10)*(1-fringe)))
    raw*=smooth((raw-.012)/.11)
    smooth_body=blur(raw,width*.025)
    below=smooth((v-.33)/.11)
    raw*=1-below*(1-face)*(1-smooth((smooth_body-.13)/.29))*(1-.946*fringe)
    # One connected matte rooted on this face, with a soft translucent fringe.
    shrunk=gray(raw).resize((max(1,w//4),max(1,h//4)),Image.Resampling.BOX)
    connected=shrunk.point(lambda v:255 if v>92 else 0)
    seed=tuple(int(q) for q in (([cx,cy]+normal*.22*width)*[connected.width/w,connected.height/h]))
    if connected.getpixel(seed)!=255:raise Reject('面部和前景不连通')
    ImageDraw.floodfill(connected,seed,120)
    keep=connected.point(lambda v:255 if v==120 else 0).filter(ImageFilter.MaxFilter(5)).resize((w,h),Image.Resampling.BILINEAR)
    alpha=raw*np.asarray(keep,np.float32)/255
    alpha=blur(alpha,.67)
    alpha*=smooth((blur(alpha,max(1,width*.0045))-.065)/.21)
    # Collapse isolated serrations left by low-resolution Vision instance maps.
    ring=blur(alpha,max(1,width*.006))
    alpha+=.46*(smooth((ring-.19)/.62+.16*detail)-alpha)*smooth((.46-abs(ring-.5))/.31)
    # Keep narrow high-contrast strands at the outer fringe. Within a
    # dark sweep lower the opacity of weak texture against a dark wall.
    fibre=blur(alpha,max(1,width*.020))
    rim=smooth((.93-fibre)/.66)*fringe*(1-face)
    alpha*=np.clip(1-rim*(.084+.095*smooth((28-lum)/18)-.35*detail),.54,1.28)
    alpha=np.clip(alpha,0,1)
    alpha=.57*alpha+.43*blur(alpha,.93)
    # Unmix dark hair on very bright backgrounds near the crown.
    above=(v<-.31)&(va>.97)&(np.abs(u)<.39)
    if above.any():
        dark_top=float(smooth((125-float(np.median(lum[above])))/88))
        support=blur(alpha,width*.048)
        sky=smooth((-v-.37)/.22)*smooth((.96-support)/.36)*dark_top
        pale=smooth((lum-93)/140)
        alpha*=1-sky*pale
        color*=1-(sky*pale*.77)[:,:,None]
    opaque=alpha>.55
    if not opaque.any():raise Reject('蒙版为空')
    # Check missed face parts, clipped outer hair and any retained neck bridge.
    coverage=float(opaque[face>.97].mean())
    neck=(np.abs(u)<.085)&(v>down+.025)
    leak=float(opaque[neck].mean()) if neck.any() else 0.
    clipping=float(max(np.count_nonzero(q) for q in (opaque[0],opaque[:,0],opaque[:,-1],opaque[-1]))/width)
    metrics.update(coverage=round(coverage,4),neck=round(leak,4),border=round(clipping,3))
    if coverage<.96:raise Reject('面部覆盖不足')
    if leak>.006:raise Reject('颈部中央仍有残留')
    for nx,ny,nw,nh in c.get("otherFaces",[]):
        x0,y0,x1,y1=np.rint([(nx-.44*nw)*ow-ox,(ny-.43*nh)*oh-oy,(nx+.44*nw)*ow-ox,(ny+.45*nh)*oh-oy]).astype(int)
        if np.count_nonzero(opaque[max(0,y0):max(0,y1),max(0,x0):max(0,x1)])>.002*width**2:
            raise Reject("前景与另一张脸相连")
    if clipping>.048:raise Reject('发顶或侧发与照片边缘相切')
    outalpha=gray(alpha)
    bound=outalpha.point(lambda z:255 if z>10 else 0).getbbox()
    if bound is None:raise Reject('头部区域为空')
    bx,by,br,bt=bound
    aspect=(br-bx)/(bt-by)
    metrics['aspect']=round(aspect,3)
    if not .52<aspect<1.52:raise Reject('头像比例与槽位不符')
    # Remove background colour bleeding at translucent boundaries, never repaint the face.
    near=1-smooth((alpha-.1)/.85)
    inner=blur(alpha,width*.009)
    clean=color.copy()
    for i in range(3):
        avg=blur(color[:,:,i]/255*alpha,width*.009)*255/np.maximum(inner,.04)
        clean[:,:,i]+=near*.68*(avg-color[:,:,i])
    clean[alpha<.002]=0
    head=Image.fromarray(np.clip(clean+.5,0,255).astype('uint8'))
    head.putalpha(outalpha)
    return head.crop(bound),skin.crop(bound),[int(ox+bx),int(oy+by),int(ox+br),int(oy+bt)]
