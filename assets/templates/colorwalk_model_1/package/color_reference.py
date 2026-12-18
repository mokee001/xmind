"""Offline color reference lookup. No model, website or historical result cache."""
import json
import math
from pathlib import Path


def lab(hex_value):
    c=[int(hex_value.lstrip('#')[n:n+2],16)/255 for n in (0,2,4)]
    r,g,b=[v/12.92 if v<=.04045 else ((v+.055)/1.055)**2.4 for v in c]
    xyz=[(.4124564*r+.3575761*g+.1804375*b)/.95047,
         .2126729*r+.7151522*g+.0721750*b,
         (.0193339*r+.1191920*g+.9503041*b)/1.08883]
    f=[v**(1/3) if v>(6/29)**3 else v/(3*(6/29)**2)+4/29 for v in xyz]
    return [116*f[1]-16,500*(f[0]-f[1]),200*(f[1]-f[2])]


def match_color(hex_value, data_dir=None):
    root=Path(data_dir) if data_dir else Path(__file__).resolve().parent/'data'
    rows=json.loads((root/'pantone-coated.json').read_text())
    provenance=json.loads((root/'provenance.json').read_text())
    target=lab(hex_value)
    ranked=[]
    for row in rows:
        if not row['pantone'].lower().endswith('-c'):
            continue
        delta=math.sqrt(sum((a-b)**2 for a,b in zip(target,lab(row['hex']))))
        ranked.append((delta,row['pantone'],row['hex']))
    if not ranked:
        raise ValueError('color_reference_library_empty')
    delta,name,reference=min(ranked)
    return {'input_hex':hex_value.upper(),'match_code':name.upper().replace('-',' '),
        'match_hex':reference.upper(),'distance':round(delta,5),'distance_metric':'CIE76_D65',
        'library':'Pantoner third-party Coated C reference','source':provenance['source'],
        'source_url':provenance['source'],
        'source_commit':provenance['commit'],'source_license':'MIT',
        'official_pantone_library':False,'reference_entries':len(ranked),
        'model_calls':0,'network_requests':0}
