"""Resolve the open end of a hair bundle in coordinates aligned with its grain.

Use the source luminance for local ridges and the structure tensor for the
direction. All lengths below are fractions of the detected face width.
"""
import numpy as np


def step(x):
    x=np.clip(x,0,1)
    return x*x*(3-2*x)


def peaks(s, area, detail, spacing, spread, width, seed):
    """Place a few tapered locks at separated ridges on a 1D strip.
    The valleys between them have different lengths, following the photograph."""
    # Transverse profile shared by rows along the grain. Subpixeling makes
    # individual endpoints smooth even for a low-resolution source.
    centers=np.arange(-.6,.6,.001)
    k=np.clip(np.rint(1000*s[area]+600).astype(int),0,len(centers)-1)
    n=np.bincount(k,minlength=len(centers))
    d=np.bincount(k,weights=detail[area],minlength=len(centers))
    def average(sigma):
        w=np.exp(-.5*(np.arange(-70,71)/sigma)**2)
        return np.convolve(d,w,'same')/np.maximum(.1,np.convolve(n,w,'same'))
    grain=average(max(3.2,1400/width))-average(14)
    grain=np.clip(grain/(np.std(grain)+.04),-2,2)
    score=np.zeros_like(centers)
    for j in range(-6,7):
        base=spacing*(j+seed+.075*np.sin(j*3.63+.66))
        near=np.flatnonzero(abs(centers-base)<spacing*.22)
        if not len(near):continue
        i=near[np.argmax(-grain[near]-1.8*((centers[near]-base)/(.23*spacing))**2)]
        p=centers[i]
        offset=(centers-p)/spacing
        mag=.98+.15*np.sin(j*2.39+.65)-.1*grain[i]
        # Narrow the space between locks, with a soft crest and a thin gap.
        gap=np.exp(-5.7*abs(offset)**1.06)
        score+=mag*gap+.37*np.exp(-12*np.abs(offset-.19))
    return spread*(.16-np.interp(s,centers,score).astype('float32'))


def taper(base,arc,flow,sample,detail,width):
    """Split the bundle along narrow tapered valleys across the grain."""
    bend=flow*base*(2.36-7.2*base)
    coord=arc+bend
    # Choose transverse seams by the density of low-luminance rays.
    close=sample&(base<.14)&(base>-.01)
    i=np.clip(np.rint(1000*coord[close]+550).astype(int),0,1099)
    n=np.bincount(i,minlength=1100)
    d=np.bincount(i,weights=detail[close],minlength=1100)
    k=np.exp(-.5*(np.arange(-30,31)/max(3.8,2200/width))**2)
    grain=np.convolve(d,k,'same')/np.maximum(.01,np.convolve(n,k,'same'))
    limit=base.copy()
    gain=np.clip(580/width,.86,1.43)
    for j in range(-2,2):
        peak=round(550+1000*(.124*j-.003+.012*np.sin(j*2.25)))
        scores=grain[peak-21:peak+22]+.068*(np.arange(-21,22)/21)**2
        anchor=(peak-21+np.argmin(scores)-550)/1000
        depth=(.064+.017*np.cos(1.49*j+.16)+.023*np.clip(-scores.min(),-.1,.4))*gain
        # Shallow, narrow splits at the ends, fully opaque towards the root.
        depth*=1-.23*step((-arc-.10)/.11)
        transverse=coord-anchor
        slit=np.maximum(-transverse*.93,transverse*1.73)-(depth-base)*(.52+.09*np.sin(2.12*j+.8)-.094*step((width-440)/240))
        limit=np.minimum(limit,slit)
        if j%2==0:
            fine=np.abs(transverse+.029)-(.032*gain-base)*.34
            limit=np.minimum(limit,fine)
    return limit


def slope_along(sample,dx2,dy2,xy,side,vertical,default):
    if sample.sum()<20:return default
    a=float(np.median(dx2[sample]-dy2[sample]))
    b=float(np.median(xy[sample]))*side
    if not vertical:a=-a
    tilt=-2*b/max(.01,a+np.hypot(a,2*b))
    return float(np.clip(tilt,-1.2,1.2))


def tips(side, length, hanging, mid, lean, width, side_x, y, face, va,
         radius, field, detail, xx2, yy2, xy2, inner, distance, tip, metrics):
    # Limit processing to a strip. Leave the entire face and top of the head untouched.
    vertical=hanging>.45
    top=length-.54 if vertical else -.61
    bottom=length+.16 if vertical else length+.31
    region=(y>top)&(y<bottom)&(side_x>-.08)&(side_x<1.18)
    if not region.any():return
    row,col=np.nonzero(region)
    loc=np.s_[row.min():row.max()+1,col.min():col.max()+1]
    z=side_x[loc]
    t=y[loc]
    ok=(va[loc]>.58)&(face[loc]<.45)&(z>.12)&(z<radius[loc[0]]+.03)
    supported=ok&(field[loc]>.29)
    mode='falling' if vertical else 'swept'
    label='left' if side<0 else 'right'
    def get_slope(area,default):
        return slope_along(area,xx2[loc],yy2[loc],xy2[loc],side,vertical,default)
    if vertical:
        sample=supported&(t>length-.17)&(t<length-.026)&(abs(z-mid)<.15)
        slope=get_slope(sample,.28)
        flow=np.clip(.26+1.18*slope,-.92,1.12)
        # Bend towards the observed tangent at the end of a lock.
        rise=t-length
        extend=step((lean+.02)/.28)*step((.53-mid)/.13)
        arc=z-mid
        fall=.236*arc-.42*arc**2+.009*extend
        # Follow the measured bend on near-vertical hair, too.
        inclination=step((flow+.15)/.78)
        rounded=.36*flow*arc-1.88*arc**2
        weight=inclination*(.57+.43*extend)
        base=length-.015+(weight*fall+(1-weight)*rounded)-t
        base=taper(base,arc,flow,sample,detail[loc],width)
        # The inward turn from the side and a final outward sweep.
        cap=.155-arc+.061*step((-rise-.07)/.235)-.047*step((rise+.127)/.099)+.027*step((rise+.049)/.062)
        # Reduce a flat edge where a short bob turns back toward the face.
        straight=step((.8-abs(flow))/.64)
        cap-=(.05+.025*straight)*step((rise+.10)/.11)*(1-extend)
        # Flare at most one final wisp beneath the outer bend.
        outside=arc-.124-.54*rise-2.3*rise**2
        spur=np.minimum(.007-rise,.012*step((.024-rise)/.076)-abs(outside))
        cap=np.maximum(cap,spur)
        base=np.minimum(base,cap)
        a=step((rise+.37)/.115)
        tip[loc]=tip[loc]*(1-a)+a*base
        inside=mid-(.226+.126*extend)+1.35*(rise+.205)**2+8.2*np.maximum(rise+.20,0)**2
        weight=step((rise+.515)/.208)
        inner[loc]+=weight*(np.maximum(inside,.022)-inner[loc])
        distance[loc]+=a*.067
    else:
        # Look for the change of direction from temple to ear, then allow
        # the outward sweep and the thin curl below to end independently.
        endzone=(t<.105)&(t>-.13)&supported&(z>.54)&(z<.99)
        if endzone.sum()<width*.25:return
        edge=np.percentile(z[endzone],95)
        if edge<.62:return
        outer=np.clip(edge,.64,.91)
        pivot=outer-.036
        level=np.clip(np.median(t[endzone&(z>edge-.055)]),-.09,.04)
        slope=get_slope(endzone,.62)
        flow=np.clip(.20+.38*slope,.40,.89)
        down=t-level
        bundle=down-flow*(z-pivot)-.42*(z-pivot)**2
        offset=peaks(bundle,endzone,detail[loc],.058,.053,width,.14)
        # A shallow bend from temple to tip. The inner, shorter layers
        # curl toward the ear, exposing the background between them.
        bend=.040*step((down+.19)/.15)+.018*step((down+.38)/.275)
        radial=pivot-.060+bend+offset*step((down+.216)/.154)-.91*np.maximum(bundle-.001,0)
        sweep=np.minimum(radial-z,.109-bundle)
        curl_x=pivot-.131-.041*down-4.72*(down-.151)**2
        strand=.016*step((.265-down)/.101)-np.abs(z-curl_x)
        strand=np.minimum(strand,.247-down)
        cheek=pivot-.070-.83*down-z-.023*step((down-.091)/.093)
        folded=np.maximum(sweep,np.maximum(np.minimum(pivot-.148-z,cheek),strand))
        a=step((down+.495)/.16)*step((.49-down)/.068)*step((z-.32)/.07)
        distance[loc]=distance[loc]*(1-a)+a*np.minimum(distance[loc]+.05,folded)
    metrics[label+'Grain']={'mode':mode,'slope':round(slope,3),'flow':round(float(flow),3),
                            'center':round(float(mid if vertical else pivot),3),
                            'level':round(float(length if vertical else level),3)}
