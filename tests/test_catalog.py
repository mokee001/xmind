"""Check the released packages offline, without a device or user photos."""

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
        self.assertEqual(len(items), 13)
        self.assertEqual({t["id"] for t in items}, {
            "template_1", "pets.five_pet_collage", "colorwalk_model_1", "cool_model_1",
            "sticker_model_1", "colorwalk_model_2", "petshare_model_1", "christmas_model_1",
            "traveljournal_model_1", "calendar_model_1", "dailylife_model_1", "go_model_1", "petplanet_model_1",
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
                if item["id"] == "colorwalk_model_1":
                    manifest = load((ROOT / item["descriptor"]).parent / "package/MANIFEST.json")
                    self.assertEqual(manifest["version"], spec["packageVersion"])
                    self.assertEqual(manifest["version"], item["version"])

    def test_colorwalk_new_package_does_not_inherit_previous_device_receipt(self):
        catalog = load(ROOT / "catalog.json")
        item = next(t for t in catalog["templates"] if t["id"] == "colorwalk_model_1")
        # These are the historical device facts, not the package update date.
        previous_app_revision = "f36b1a5a7c58a60d1b5158674501c88e407ec701"
        self.assertEqual(catalog["verifiedThrough"], max(row["displayAckDate"] for row in catalog["templates"]))
        self.assertEqual(catalog["appRevision"], previous_app_revision)
        self.assertEqual(item["version"], "0.8.3-no-cutout")
        self.assertEqual(item["lastDeviceVerified"], {
            "version": "0.8.1-no-cutout", "displayAckDate": "2026-12-18",
            "appRevision": previous_app_revision,
        })
        self.assertNotEqual(item["version"], item["lastDeviceVerified"]["version"])
        # Only a fresh confirmation for this package may update the current date.
        proof = item["validation"]
        self.assertEqual(proof["status"], "device_verified")
        self.assertEqual(proof["version"], item["version"])
        self.assertEqual(item["displayAckDate"], "2026-12-21")
        self.assertEqual(proof["date"], item["displayAckDate"])
        self.assertGreater(proof["date"], item["lastDeviceVerified"]["displayAckDate"])
        self.assertEqual(proof["startedAt"], "2026-12-21T17:05:35+08:00")
        self.assertEqual(proof["displayAckAt"], "2026-12-21T17:11:30+08:00")
        self.assertEqual(proof["displayAckAt"][:10], item["displayAckDate"])
        self.assertLess(proof["startedAt"], proof["displayAckAt"])
        self.assertEqual(proof["record"], "docs/colorwalk-0.8.3-20261221.md")
        summary = (ROOT / proof["record"]).read_text(encoding="utf-8")
        self.assertIn(proof["version"], summary)
        self.assertIn(proof["displayAckAt"][11:19], summary)

    def test_new_native_templates_have_separate_current_receipts(self):
        from datetime import datetime
        items = {row["id"]: row for row in load(ROOT / "catalog.json")["templates"]}
        runner = (APP / "modules/local-photo-curation/ios/DailyTemplateRunner.swift").read_text()
        receipts = set()
        for key, title, category in (("sticker_model_1", "镭射贴纸", "abstract"),
                                     ("colorwalk_model_2", "颜色验证码", "color"),
                                     ("petshare_model_1", "宠物盯", "pets"),
                                     ("petplanet_model_1", "宠物星球", "pets"),
                                     ("christmas_model_1", "圣诞限定", "christmas"),
                                     ("traveljournal_model_1", "旅行日记", "daily"),
                                     ("calendar_model_1", "那年今日老黄历", "daily"),
                                     ("dailylife_model_1", "我的日常", "daily"),
                                     ("go_model_1", "超赞", "abstract")):
            with self.subTest(template=key):
                item = items[key]
                descriptor = load(ROOT / item["descriptor"])
                self.assertEqual((item["entry"], item["name"]), (key, title))
                service_title = "gogo" if key == "go_model_1" else title
                self.assertEqual((descriptor["category"], descriptor["title"]), (category, service_title))
                proof = item["validation"]
                self.assertEqual(proof["status"], "device_verified")
                self.assertEqual(proof["version"], item["version"])
                self.assertIn(f'"{key}": "{item["version"]}"', runner)
                start, end = map(datetime.fromisoformat, (proof["startedAt"], proof["displayAckAt"]))
                self.assertIsNotNone(start.tzinfo)
                self.assertLess(start, end)
                self.assertEqual(proof["date"], item["displayAckDate"])
                self.assertEqual(end.date().isoformat(), proof["date"])
                self.assertNotIn(end, receipts)
                receipts.add(end)
                summary = (ROOT / proof["record"]).read_text()
                for text in (key, title, item["version"], descriptor["sha256"],
                             start.strftime("%H:%M:%S"), end.strftime("%H:%M:%S")):
                    self.assertIn(text, summary)
                if key == "go_model_1":
                    # Earlier on the same day the development build used /publish.
                    # Only a new cloud job after the ten-template rollout qualifies.
                    self.assertEqual(item["english"], service_title)
                    self.assertEqual(item["descriptor"], "assets/templates/go_model_1/template.json")
                    self.assertEqual(item["version"], "1.0.2")
                    self.assertEqual(proof["route"], "publish-last-wall")
                    self.assertGreaterEqual(start, datetime.fromisoformat("2026-12-23T12:45:49+08:00"))
                    self.assertEqual(proof["record"], "docs/go-1.0.2-20261223.md")
                    self.assertIn(service_title, summary)
                    self.assertIn(proof["route"], summary)

    def test_petplanet_delivery_matches_ios_and_verified_release(self):
        key = "petplanet_model_1"
        root = ROOT / "templates" / key / "reference"
        check = load(root / "交付校验.json")
        self.assertEqual(digest(root / "交付清单.json").hex(), check["inventorySha256"])
        for entry in check["files"]:
            with self.subTest(file=entry["path"]):
                self.assertEqual(digest(root / entry["path"]).hex(), entry["sha256"])
        spec = load(ASSETS / key / "template.json")
        manifest = ASSETS / key / "package/manifest.json"
        self.assertEqual(digest(manifest).hex(), spec["assetManifestSHA256"])
        ios = APP / "modules/local-photo-curation/ios"
        layout = ios / "Resources" / (key + "--layout.json")
        self.assertEqual(digest(layout).hex(), load(manifest)["layout.json"])
        self.assertEqual(digest(layout), digest(root / "运行材料/设计快照/layout.json"))
        self.assertEqual(load(layout)["version"], spec["packageVersion"])
        self.assertEqual(load(layout)["detailLimit"], 9)
        self.assertTrue((ios / "PetPlanet/PetPlanetTemplate.swift").is_file())
        self.assertTrue((APP / "assets/themes/pet-planet.svg").is_file())
        item = next(t for t in load(ROOT / "catalog.json")["templates"] if t["id"] == key)
        proof = item["validation"]
        self.assertEqual(proof["version"], "1.2.0")
        self.assertEqual(proof["startedAt"], "2026-12-24T17:10:47.873+08:00")
        self.assertEqual(proof["displayAckAt"], "2026-12-24T17:26:25.837+08:00")
        self.assertIn("C01", proof["scope"])
        self.assertIn("C02 至 C05 仅做离线回放", proof["scope"])

    def test_christmas_delivery_and_implementation(self):
        root = ROOT / "templates/christmas_model_1/reference"
        manifest = load(root / "交付校验.json")
        self.assertEqual(digest(root / "交付清单.json").hex(), manifest["inventorySha256"])
        assets = ASSETS / "christmas_model_1/package"
        selected = []
        for item in manifest["files"]:
            key = Path(item["path"])
            if key.parent.name == "源码":
                path = root / "源码" / key.name
            elif key.parent.name == "设计快照":
                path = assets / key
            else:
                continue
            self.assertEqual(digest(path).hex(), item["sha256"])
            selected.append(key)
        self.assertEqual(len(set(selected)), 11)
        for name in ("ChristmasVision.swift", "ChristmasGraphics.swift"):
            self.assertTrue((APP / "modules/local-photo-curation/ios" / name).is_file())

    def test_sticker_red_cover_has_its_own_receipt_after_the_ticket_version(self):
        from datetime import datetime
        item = next(t for t in load(ROOT / "catalog.json")["templates"] if t["id"] == "sticker_model_1")
        previous, current = item["lastDeviceVerified"], item["validation"]
        self.assertEqual((previous["version"], current["version"]), ("0.2.4", "0.2.5"))
        self.assertNotEqual(previous["record"], current["record"])
        self.assertLess(datetime.fromisoformat(previous["displayAckAt"]), datetime.fromisoformat(current["startedAt"]))
        self.assertLess(current["startedAt"], current["resumedAt"])
        self.assertLess(current["resumedAt"], current["displayAckAt"])
        summary = (ROOT / current["record"]).read_text()
        self.assertIn("A 款整条红封面", summary)
        self.assertIn(current["resumedAt"][11:19], summary)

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
        self.assertEqual(set(templates), {"colorwalk_model_1", "cool_model_1",
                                         "sticker_model_1", "colorwalk_model_2", "petshare_model_1",
                                         "christmas_model_1", "traveljournal_model_1", "calendar_model_1", "dailylife_model_1", "go_model_1",
                                         "petplanet_model_1"})
        for key in templates:
            for asset in (ASSETS / key).rglob("*"):
                if asset.is_file() and "__pycache__" not in asset.parts and asset.name != ".DS_Store":
                    self.assertIn(asset, sources)
