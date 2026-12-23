"""Estimate original eye and lip detail before any cutout or print effect."""
import numpy as np
from PIL import Image, ImageOps, ImageFilter


def measure(album, c):
    with Image.open(album/c['file']) as source:
        im = ImageOps.exif_transpose(source)
        wh = np.array(im.size)
        width = c['face'][2]*wh[0]
        detail = []
        for feature in ('leftEye', 'rightEye', 'outerLips'):
            center = wh*np.mean(c['lm'][feature],axis=0)
            rect = np.rint([*(center-.125*width),*(center+.125*width)])
            crop = im.crop(tuple(map(int,rect))).convert('L').resize((128,128),Image.Resampling.LANCZOS)
            a = np.asarray(crop,dtype=float)
            soft = np.asarray(crop.filter(ImageFilter.GaussianBlur(1.65)),dtype=float)
            detail.append(round(float(np.percentile(abs(a-soft),95)),2))
    effective = min(1,width/800)
    q = c['q']
    value = .4*effective + .35*q + .25*min(1,float(np.mean(detail))/17) if q is not None else None
    return dict(score=round(100*value,2) if value is not None else None,facePixels=round(width),
                quality=round(q,3) if q is not None else None,featureDetail=detail,orientedSize=wh.tolist())
