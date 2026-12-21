"""Verify the exact packaged source and fixed design assets; no model calls."""
import hashlib
import json
from pathlib import Path
import sys


def verify(root):
    root = Path(root).resolve()
    manifest = json.loads((root / 'package-manifest.json').read_text())
    for item in manifest['files']:
        relative = Path(item['path'])
        if relative.is_absolute() or '..' in relative.parts:
            raise ValueError('unsafe_manifest_path')
        path = root / relative
        if not path.is_file() or path.is_symlink() or not path.resolve().is_relative_to(root):
            raise ValueError('missing_or_unsafe_package_file')
        if hashlib.sha256(path.read_bytes()).hexdigest() != item['sha256']:
            raise ValueError('package_file_hash_mismatch: ' + str(relative))
    return len(manifest['files'])


if __name__ == '__main__':
    try:
        print('包内文件完整性通过：%d 项' % verify(sys.argv[1]))
    except Exception as error:
        print('PACKAGE_CHECK_FAILED:', str(error)); sys.exit(2)
