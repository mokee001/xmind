"""go / 85:2047. Fixed artwork in Figma paint order, from the 2026-12-21 snapshot."""
from pathlib import Path
from PIL import Image, ImageOps

import json,hashlib

SNAPSHOT = Path(__file__).resolve().parent / "设计快照"
ASSETS = SNAPSHOT / "assets"
SIZE = (1800, 2400)
SLOT = (380, 940, 1040, 1001)


def validate():
    design=json.loads((SNAPSHOT/'board.json').read_text(encoding='utf-8'))
    names=['sticker_go','sticker_star3','photo_1','sticker_star2','Mind in Motion','sticker_star1']
    if (design.get('node')!='85:2047' or tuple(design['canvas'])!=SIZE or
            [v['name'] for v in design['layers']]!=names or tuple(design['layers'][2]['frame'])!=SLOT):
        raise ValueError('GO 设计快照或槽位异常')
    for r in design['layers']:
        if r['name']=='photo_1':
            continue
        path=SNAPSHOT/r['path']
        if path.parent!=ASSETS or path.is_symlink() or hashlib.sha256(path.read_bytes()).hexdigest()!=r['sha256']:
            raise ValueError('固定素材校验失败 '+r['name'])
        with Image.open(path) as im:im.verify()
    return design['sourceSHA256']


def _image(name):
    with Image.open(ASSETS / (name + ".png")) as im:
        return im.convert("RGBA")


def _paint(canvas, name, origin, size, cs):
    """Apply an orthogonal Figma local transform with centered FILL mapping."""
    src = _image(name)
    x, y = origin
    w, h = size
    c, s = cs
    scale = max(w / src.width, h / src.height)
    cx = x + (c*w - s*h)/2
    cy = y + (s*w + c*h)/2
    a, b = c/scale, s/scale
    inverse = (a, b, src.width/2 - a*cx - b*cy,
               -b, a, src.height/2 + b*cx - a*cy)
    # Transparent gutters in both star assets lie outside their painted bounds.
    layer = src.transform(SIZE, Image.Transform.AFFINE, inverse, Image.Resampling.BILINEAR)
    canvas.alpha_composite(layer)


def front():
    fg=Image.new('RGBA',SIZE)
    _paint(fg, "sticker_star2", (1190.5081787109375, 1563),
           (560.2852783203125, 560.2852783203125), (.9642324447631836, .26505807042121887))
    stars = _image("sticker_star1")
    padded = Image.new("RGBA", (2296,1646))
    padded.alpha_composite(stars)
    fg.alpha_composite(padded.resize((1148,823),Image.Resampling.BOX),(402,594))
    return fg.getchannel("A")


def render(head=None, xy=None):
    """Return a new RGB poster. Supply an already scaled RGBA cutout in frame coordinates."""
    canvas = Image.new("RGBA", SIZE, "white")
    canvas.alpha_composite(_image("sticker_go"), (0, 101))
    _paint(canvas, "sticker_star3", (471.72332763671875, 608),
           (634.20458984375, 751.1249389648438), (.8310950994491577, .5561302900314331))
    if head is not None:
        if head.mode != "RGBA" or xy is None:
            raise ValueError("photo_1 requires an RGBA layer and frame origin")
        canvas.alpha_composite(head, tuple(xy))
    _paint(canvas, "sticker_star2", (1190.5081787109375, 1563),
           (560.2852783203125, 560.2852783203125), (.9642324447631836, .26505807042121887))

    # The export is tightly cropped black text on white. Preserve the ink offset.
    ink = ImageOps.invert(_image("Mind-in-Motion").convert("L"))
    ink = ink.transform((449,43), Image.Transform.AFFINE, (1,0,-.453674,0,1,-.446045),
                        Image.Resampling.BILINEAR)
    canvas.paste((0,0,0,255), (675,2151,1124,2194), ink)
    # Exact half-size scaling keeps sticker_star1's fractional right and bottom boundaries.
    stars = _image("sticker_star1")
    padded = Image.new("RGBA", (2296,1646))
    padded.alpha_composite(stars)
    canvas.alpha_composite(padded.resize((1148,823), Image.Resampling.BOX), (402,594))
    return canvas.convert("RGB")
