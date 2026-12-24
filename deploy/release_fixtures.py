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


def go_source(name):
    """Use the verifiable ten-template service, even after album or route upgrades."""
    if name == "backend/daily_album.py":
        return frozen("album-ten-102.py.gz")
    if name == "backend/daily_template_routes.py":
        return frozen("routes-ten-102.py.gz")
    return (ROOT / name).read_bytes()
