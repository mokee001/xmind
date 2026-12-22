#!/usr/bin/env python3
"""Build the portable source package from an explicit file allowlist."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import zipfile

FILES = [
    'run.command','README.txt','config/template.json','config/layout-slots.json',
    'config/design-assets.json','docs/portable.md',
    'src/Native.swift','src/PhotoProcessing.swift','src/Render.swift','src/main.swift',
    'src/pipeline.py','src/verify_run.py','src/release.py',
    'tests/test_pipeline.py','tests/test_portable.py',
]


def build_bundle(root):
    root=Path(root);contents={}
    for name in FILES:
        path=root/name
        if path.is_symlink() or not path.is_file():raise ValueError('Missing package source: '+name)
        contents[name]=path.read_bytes()
    version=json.loads(contents['config/template.json'])['version']
    manifest={'templateId':'pet-stare','version':version,
              'files':{name:hashlib.sha256(data).hexdigest() for name,data in contents.items()},
              'containsUserPhotos':False,'containsPreprocessedPhotos':False,'containsBuildCache':False}
    contents['manifest.json']=(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n').encode()
    buffer=io.BytesIO()
    with zipfile.ZipFile(buffer,'w',zipfile.ZIP_DEFLATED) as archive:
        for name,data in contents.items():
            info=zipfile.ZipInfo('pet-stare/'+name,date_time=(2026,12,10,0,0,0))
            info.create_system=3;info.external_attr=((0o100755 if name=='run.command' else 0o100644)<<16)
            info.compress_type=zipfile.ZIP_DEFLATED
            archive.writestr(info,data)
    return buffer.getvalue()


if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('output',type=Path);args=parser.parse_args()
    data=build_bundle(Path(__file__).resolve().parents[1])
    with args.output.open('xb') as stream:stream.write(data)
    print(f'{args.output}: {len(data)} bytes; SHA256 {hashlib.sha256(data).hexdigest()}')
