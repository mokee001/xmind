"""Own generated files must never become new photos on repeated launches."""
import json
from pathlib import Path
import tempfile
from PIL import Image
from run import inventory

with tempfile.TemporaryDirectory(prefix='colorwalk-input-') as temporary:
    root=Path(temporary).resolve()
    Image.new('RGB',(20,30),(20,60,200)).save(root/'original.png')
    out=root/'custom-out';run=out/'run-old';run.mkdir(parents=True)
    (run/'run-record.json').write_text(json.dumps({'format':'colorwalk-mac-run-v1'}))
    Image.new('RGB',(20,30),(20,60,201)).save(run/'poster.png')
    Image.new('RGB',(20,30),(20,60,202)).save(out/'extra.png')
    assert inventory(root,out)[4]==1
    # A different output location must still exclude all previous run roots.
    (out/'extra.png').unlink()
    assert inventory(root,root/'another-output')[4]==1
    # Using the library root itself as output preserves originals but not runs.
    assert inventory(root,root)[4]==1
print('PASS: current/custom output subtree and prior run roots excluded; library-root output preserves original photos')
