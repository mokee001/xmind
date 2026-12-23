"""Local Apple Vision requests. Decode the source, never a previous run's artifacts."""
import io
import numpy as np
from PIL import Image, ImageOps
import pillow_heif
import Vision as V
import Quartz as Q
import Foundation as F
import objc

pillow_heif.register_heif_opener()


class VisionError(RuntimeError):
    """Vision or an imaging bridge failed. The run must report an error."""


class Reject(Exception):
    """A valid result disqualifies this candidate only."""


def rgb(path,limit):
    with Image.open(path) as source:
        wh=source.size
        if source.format not in ('HEIF','JPEG','PNG','TIFF','WEBP','AVIF','HEIC','MPO') or getattr(source,'is_animated',False):
            raise Reject('非静态照片')
        source.draft('RGB',(limit,limit))
        im=ImageOps.exif_transpose(source)
        im.thumbnail((limit,limit),Image.Resampling.LANCZOS)
        # Use pixels only; in particular do not propagate GPS/EXIF to exported files.
        im=im.convert('RGB')
        im.info.clear()
        return im,None,wh


def handler(im):
    buf=io.BytesIO()
    im.save(buf,format='PNG')
    b=buf.getvalue()
    h=V.VNImageRequestHandler.alloc().initWithData_options_(F.NSData.dataWithBytes_length_(b,len(b)),{})
    if h is None:
        raise VisionError('VNImageRequestHandler 初始化失败')
    return h


def execute(h,requests,report):
    names=[type(r).__name__ for r in requests]
    if h is None or any(r is None for r in requests):
        raise VisionError('Apple Vision 请求初始化失败')
    calls=report.setdefault('calls',{})
    for name in names:
        calls[name]=calls.get(name,0)+1
    try:
        ok,err=h.performRequests_error_(requests,None)
        if not ok or err is not None:
            raise RuntimeError(str(err) if err is not None else '执行失败，系统未返回原因')
        for r in requests:
            # Empty observation arrays are valid; nil results are not.
            if r.results() is None:
                raise RuntimeError(type(r).__name__+' 缺少执行结果')
    except Exception as exc:
        raise VisionError('/'.join(names)+' '+str(exc)) from exc


def box(o):
    (x,y),(w,h)=o.boundingBox()
    return [float(x+w/2),float(1-y-h/2),float(w),float(h)]


def _alpha(obs,i,h,ctx,size):
    ids=F.NSIndexSet.indexSetWithIndex_(i)
    pix,err=obs.generateMaskedImageOfInstances_fromRequestHandler_croppedToInstancesExtent_error_(ids,h,False,None)
    if err is not None or pix is None:
        raise VisionError('Vision 实例蒙版提取失败 '+str(err))
    ci=Q.CIImage.imageWithCVPixelBuffer_(pix)
    img=ctx.createCGImage_fromRect_(ci,ci.extent())
    if img is None:
        raise VisionError('Vision 蒙版图像转换失败')
    # Encode in memory, so stale temporary files cannot supply a mask.
    data=F.NSMutableData.data()
    dest=Q.CGImageDestinationCreateWithData(data,'public.png',1,None)
    if dest is None:
        raise VisionError('无法创建蒙版 PNG 编码器')
    Q.CGImageDestinationAddImage(dest,img,None)
    if not Q.CGImageDestinationFinalize(dest):
        raise VisionError('Vision 蒙版编码失败')
    with Image.open(io.BytesIO(bytes(data))) as masked:
        if 'A' not in masked.getbands() or masked.size!=size:
            raise VisionError('前景实例蒙版通道或尺寸异常')
        return masked.getchannel('A')


def _foreground(im,c,report):
    with objc.autorelease_pool():
        h=handler(im)
        r=V.VNGenerateForegroundInstanceMaskRequest.alloc().init()
        execute(h,[r],report)
        if not r.results():
            raise Reject('未识别到前景主体')
        obs=r.results()[0]
        idx=obs.allInstances()
        if idx is None:
            raise VisionError('Vision 未返回实例索引')
        i=idx.firstIndex()
        if i==F.NSNotFound:
            raise Reject('前景实例数量为零')
        best=None
        x,y,a,b=c['face']
        w,hgt=im.size
        rect=tuple(map(round,((x-.34*a)*w,(y-.35*b)*hgt,(x+.34*a)*w,(y+.35*b)*hgt)))
        ctx=Q.CIContext.contextWithOptions_(None)
        while i!=F.NSNotFound:
            with objc.autorelease_pool():
                alpha=_alpha(obs,i,h,ctx,im.size)
                coverage=float(np.mean(np.asarray(alpha.crop(rect))))/255
                if best is None or coverage>best[0]:
                    best=coverage,alpha
                if coverage>.93:
                    break
            i=idx.indexGreaterThanIndex_(i)
        if best is None or best[0]<.8:
            raise Reject('前景覆盖面部不足')
        return best[1]


def segment(path,c,folder,report):
    im,_,_=rgb(path,2400)
    try:
        alpha=_foreground(im,c,report)
    except (Reject,VisionError):
        raise
    except Exception as exc:
        raise VisionError('VNGenerateForegroundInstanceMaskRequest '+str(exc)) from exc
    im.putalpha(alpha)
    im.save(folder/'foreground.png')
    return im


def points(face):
    x,y,a,b=box(face)
    data={}
    landmarks=face.landmarks()
    if landmarks is None:
        return {}
    for name in ('faceContour','leftEye','rightEye','outerLips','innerLips','nose','leftEyebrow','rightEyebrow'):
        group=getattr(landmarks,name)()
        if group is None:
            continue
        pts=group.normalizedPoints()
        data[name]=[[round(x+a*(pts[j][0]-.5),7),round(y+b*(.5-pts[j][1]),7)] for j in range(group.pointCount())]
    return data
