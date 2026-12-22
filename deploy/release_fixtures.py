"""Test-only, byte-exact inputs for historical release tools. Never installed."""

import gzip
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FIXTURES = Path(__file__).with_name("fixtures")
GRID = "assets/templates/colorwalk_model_2/template.json"


def frozen(name):
    data = (FIXTURES / name).read_bytes()
    return gzip.decompress(data) if name.endswith(".gz") else data


def historical(name):
    """The other five original descriptors are unchanged across the grid update."""
    return frozen("colorwalk-033.json") if name == GRID else (ROOT / name).read_bytes()
