#!/usr/bin/env python3
"""Check the portable package's declared source/config/material bytes."""
import hashlib
import json
from pathlib import Path
import sys

root=Path(__file__).resolve().parent
manifest=json.loads((root/'MANIFEST.json').read_text())
for row in manifest['files']:
    relative=Path(row['path'])
    if relative.is_absolute() or '..' in relative.parts:raise ValueError('unsafe_manifest_path')
    p=root/relative
    if p.is_symlink() or not p.is_file() or hashlib.sha256(p.read_bytes()).hexdigest()!=row['sha256']:
        raise ValueError('package_file_mismatch: '+row['path'])
    if row.get('executable') and not p.stat().st_mode&0o111:
        raise ValueError('launcher_not_executable')
print(json.dumps({'status':'package_files_verified','files':len(manifest['files']),'model_calls':0}))
