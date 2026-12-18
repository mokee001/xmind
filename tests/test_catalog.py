"""Check the four released packages offline, without a device or user photos."""

import hashlib
import json
from pathlib import Path
import unittest

from backend.five_pet_job import TEMPLATE_VERSION
from deploy.install_daily_templates import read_bundle

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "assets/templates"
APP = ROOT / "photo-wall-app"
NATIVE = APP / "modules/echoo-engine/Sources/EchooApple"


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def digest(path):
    return hashlib.sha256(path.read_bytes()).digest()


class ReleaseCatalogTests(unittest.TestCase):
    def test_catalog_matches_version_and_canvas(self):
        items = load(ROOT / "catalog.json")["templates"]
        self.assertEqual(len(items), 4)
        self.assertEqual({t["id"] for t in items}, {
            "template_1", "pets.five_pet_collage", "colorwalk_model_1", "cool_model_1"
        })
        self.assertEqual({(ROOT / t["descriptor"]).parent for t in items},
                         {p for p in ASSETS.iterdir() if p.is_dir()})
        for item in items:
            with self.subTest(template=item["id"]):
                spec = load(ROOT / item["descriptor"])
                self.assertEqual(spec.get("version", spec.get("packageVersion")), item["version"])
                canvas = spec["canvas"]
                if isinstance(canvas, dict):
                    canvas = [canvas["width"], canvas["height"]]
                self.assertEqual(canvas, item["canvas"])
                if item["id"] != "pets.five_pet_collage":
                    self.assertEqual(item["id"], spec.get("id", spec.get("template_id")))

    def test_first_display_mirrors_cloud_assets(self):
        base = ASSETS / "template_1"
        for name in ["bg.png", "template.json", "fonts/momo-zhuanji-handwriting-4.0.ttf"]:
            self.assertEqual(digest(base / name), digest(APP / "assets/first-display" / Path(name).name))

    def test_five_pet_layers_and_native_version(self):
        base = ASSETS / "five_pet"
        layout = load(base / "layout.json")
        self.assertEqual(layout["version"], TEMPLATE_VERSION)
        self.assertIn(f'templateVersion = "{TEMPLATE_VERSION}"', (NATIVE / "FivePetRenderer.swift").read_text())
        assets = {layer["asset"] for layer in layout["layers"] if layer["kind"] == "static"}
        self.assertEqual(assets, {str(p.relative_to(base)) for p in (base / "static").glob("*.png")})
        for name in assets | {"layout.json"}:
            self.assertEqual(digest(base / name), digest(NATIVE / "Resources/FivePet" / name))

    def test_daily_bundle_is_complete(self):
        sources, templates = read_bundle(ROOT, ROOT)
        self.assertEqual(set(templates), {"colorwalk_model_1", "cool_model_1"})
        for key in templates:
            for asset in (ASSETS / key).rglob("*"):
                if asset.is_file() and "__pycache__" not in asset.parts and asset.name != ".DS_Store":
                    self.assertIn(asset, sources)
