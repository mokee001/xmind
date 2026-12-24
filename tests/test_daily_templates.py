"""Contract, isolation and actual delivered-renderer checks without model calls."""

import base64
import hashlib
from io import BytesIO
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from xml.etree import ElementTree as ET

from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient
from PIL import Image, ImageOps
from pydantic import BaseModel, Field

from backend import daily_abstract, daily_template_routes as routes


class GenerateRequest(BaseModel):
    device_id: str
    selection_contract: str
    selection_sources: list[str] = Field(default_factory=lambda: ["all"])
    template: str = "auto"
    filters: list[str] = Field(default_factory=list)
    exclude_filters: list[str] = Field(default_factory=list)


class DailyTemplateTests(unittest.TestCase):
    def setUp(self):
        check = patch.object(routes.daily_model, "unavailable", return_value=None)
        self.check = check.start()
        self.addCleanup(check.stop)
        self.temp = TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.saved = {}
        self.pool = []
        def authorize(req, token):
            if token not in ("owner", "other") or req.device_id != "test-device":
                raise HTTPException(403, "denied")
            return token, token+"-"+"-".join(req.selection_sources), "template_1"
        self.gateway = SimpleNamespace(app=FastAPI(), GenerateRequest=GenerateRequest, _selection_request=authorize,
            existing=SimpleNamespace(OUTPUT_DIR=str(self.root / "output"),
                store=SimpleNamespace(save=lambda key, value: self.saved.update({key: value})),
                _scoped_store_name=lambda name, scope: name+"_"+scope),
            selection=SimpleNamespace(candidate_pool=lambda scope: {"photos": self.pool}, SelectionUnavailable=ValueError))
        (self.root / "output").mkdir()
        with patch.dict("os.environ", {"PHOTOWALL_DATA_DIR": str(self.root)}):
            routes.register(self.gateway)
        self.client = TestClient(self.gateway.app)
        self.headers = {"X-Account-Token": "owner"}

    def start(self, template="colorwalk_model_1", **extra):
        request = dict(device_id="test-device", selection_contract="contract", daily_template=template,
                       task_id="task-1", **extra)
        result = self.client.post(routes.ROUTE, json=request, headers=self.headers)
        self.assertEqual(result.status_code, 200, result.text)
        return result.json()

    def advance(self, job):
        result = self.client.post(routes.ROUTE+"/"+job["job_id"]+"/advance", headers=self.headers)
        self.assertEqual(result.status_code, 200, result.text)
        return result.json()

    def test_registry_and_unauthorized_start(self):
        catalog = self.client.get(routes.ROUTE+"/catalog").json()
        self.assertEqual([row["title"] for row in catalog["templates"] if row["id"] == "go_model_1"], ["gogo"])
        self.assertEqual({row["id"]: (row["theme"], row["category"]) for row in catalog["templates"]},
                         {"colorwalk_model_1": ("daily", "color"), "cool_model_1": ("daily", "abstract"),
                          "colorwalk_model_2": ("daily", "color"), "sticker_model_1": ("daily", "abstract"),
                          "petshare_model_1": ("pets", "pets"), "christmas_model_1": ("daily", "christmas"),
                          "traveljournal_model_1": ("daily", "daily"), "calendar_model_1": ("daily", "daily"),
                          "dailylife_model_1": ("daily", "daily"), "go_model_1": ("daily", "abstract"),
                          "petplanet_model_1": ("pets", "pets")})
        result = self.client.post(routes.ROUTE, json=dict(device_id="test-device", selection_contract="contract",
            daily_template="cool_model_1", task_id="task-2"))
        self.assertEqual(result.status_code, 403)

    def test_empty_color_renders_actual_package_and_replays_same_job(self):
        job = self.start()
        result = self.advance(job)
        self.assertEqual(result["state"], "completed", result)
        self.assertEqual(result["wall"]["photoIDs"], [])
        self.assertEqual(self.start()["job_id"], job["job_id"])
        self.assertEqual(self.start()["wall"], result["wall"])
        image = self.root / "output" / Path(result["wall"]["image_url"]).name
        with Image.open(image) as content:
            self.assertEqual(content.size, (1800, 2400))
        other = self.client.post(routes.ROUTE+"/"+job["job_id"]+"/advance", headers={"X-Account-Token": "other"})
        self.assertEqual(other.status_code, 404)

    def test_source_scope_cannot_change_under_same_id(self):
        self.start()
        response = self.client.post(routes.ROUTE, headers=self.headers, json=dict(device_id="test-device",
            selection_contract="contract", daily_template="colorwalk_model_1", task_id="task-1",
            selection_sources=["album:selected"]))
        self.assertEqual(response.status_code, 409)

    def test_color_evidence_bound_to_bytes_and_duplicate_receipt(self):
        image_path = self.root / "source.png"
        ImageOps.colorize(Image.linear_gradient("L").resize((1200, 1600)), "#10408b", "#329cfa").save(image_path)
        sha = hashlib.sha256(image_path.read_bytes()).hexdigest()
        self.pool = [{"sha256": sha, "path": str(image_path), "quality": .8, "tags": []}]
        job = self.advance(self.start())
        step = job["next"]["id"]
        route = routes.ROUTE+"/"+job["job_id"]
        image = self.client.get(route+"/source/"+step, headers=self.headers).content
        evidence = dict(sha256="0"*64, status="pass", faces=[], animals=[], attention=[])
        rejected = self.client.post(route+"/result/"+step, headers=self.headers, json=evidence)
        self.assertEqual(rejected.status_code, 422)
        evidence["sha256"] = hashlib.sha256(image).hexdigest()
        first = self.client.post(route+"/result/"+step, headers=self.headers, json=evidence)
        second = self.client.post(route+"/result/"+step, headers=self.headers, json=evidence)
        self.assertEqual(first.status_code, 200)
        self.assertEqual(first.json(), second.json())
        job = self.advance(first.json())
        self.assertEqual(job["state"], "completed", job)
        self.assertEqual(job["wall"]["photoIDs"], [sha])

    def assert_native_gradients(self, svg):
        root = ET.fromstring(svg)
        self.assertFalse(any(node.tag.split("}")[-1].lower() in ("foreignobject", "script")
                             for node in root.iter()))
        layout = ET.parse(routes.ROOT / "cool_model_1/package/Template/layout.svg")
        parents = {child: parent for parent in layout.iter() for child in parent}
        gradients = layout.findall(".//{*}foreignObject")
        self.assertEqual(len(gradients), 2)
        # CSS conic-gradient(from 90deg) starts at the right and runs clockwise.
        # Sample bottom, left and top, away from the discontinuity on the right.
        samples = [((238, 201, 27), (244, 146, 16), (246, 86, 10)),
                   ((189, 227, 249), (242, 213, 223), (208, 239, 235))]
        for old, colors in zip(gradients, samples):
            transform = parents[old]
            clip = parents[transform].attrib["clip-path"]
            clip_id = clip.removeprefix("url(#").removesuffix(")")
            self.assertIsNotNone(root.find(f".//{{*}}clipPath[@id='{clip_id}']"))
            group, = root.findall(f".//{{*}}g[@clip-path='{clip}']")
            layer, = group.findall(f"./{{*}}g[@transform='{transform.attrib['transform']}']")
            image, = layer.findall("./{*}image")
            for key in ("x", "y", "width", "height"):
                self.assertEqual(float(image.attrib[key]), float(old.attrib[key]))
            href = image.get("href") or image.get("{http://www.w3.org/1999/xlink}href")
            self.assertTrue(href and href.startswith("data:image/png;base64,"))
            with Image.open(BytesIO(base64.b64decode(href.split(",", 1)[1], validate=True))) as png:
                self.assertEqual(png.format, "PNG")
                rgba = png.convert("RGBA")
                self.assertIsNotNone(rgba.getbbox())
                for (x, y), expected in zip(((.5, .8), (.2, .5), (.5, .2)), colors):
                    pixel = rgba.getpixel((int(x * png.width), int(y * png.height)))
                    self.assertEqual(pixel[3], 255)
                    for actual, target in zip(pixel, expected):
                        self.assertAlmostEqual(actual, target, delta=5)

    def test_abstract_compose_rasterizes_both_clipped_conic_gradients(self):
        package = routes.ROOT / "cool_model_1/package/Template"
        svg = daily_abstract.compose(package, self.root, {}, "2026-12-18T08:00:00+00:00")
        self.assert_native_gradients(svg)

    def test_abstract_composition_upgrades_legacy_job_before_serving(self):
        job = self.start("cool_model_1")
        for _ in range(12):
            job = self.advance(job)
            if job["state"] == "render":
                break
        self.assertEqual(job["state"], "render", job)
        directory = self.root / "daily-template-jobs" / job["job_id"]
        layout = routes.ROOT / "cool_model_1/package/Template/layout.svg"
        (directory / "composition.svg").write_bytes(layout.read_bytes())
        url = routes.ROUTE + "/" + job["job_id"] + "/composition"
        with patch.object(daily_abstract, "compose", side_effect=AssertionError("job recomposed")):
            response = self.client.get(url, headers=self.headers)
        self.assertEqual(response.status_code, 200)
        self.assert_native_gradients(response.content)

    def test_empty_abstract_uses_fixed_art_and_generation_date(self):
        job = self.start("cool_model_1")
        for _ in range(12):
            job = self.advance(job)
            if job["state"] == "render":
                break
        self.assertEqual(job["state"], "render", job)
        response = self.client.get(routes.ROUTE+"/"+job["job_id"]+"/composition", headers=self.headers)
        self.assertEqual(response.status_code, 200)
        svg = response.text
        self.assert_native_gradients(svg)
        self.assertNotIn('id="photo01', svg)
        self.assertIn('id="text_month"', svg)
        self.assertNotIn('slot-8', svg)
        output = BytesIO()
        Image.new("RGB", (1800, 2400), "white").save(output, format="PNG")
        result = self.client.post(routes.ROUTE+"/"+job["job_id"]+"/artwork", headers=self.headers,
                                  content=output.getvalue())
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.json()["wall"]["template"], "cool_model_1")

    def test_unknown_model_evidence_cannot_become_empty_success(self):
        image_path = self.root / "source.png"
        Image.new("RGB", (300, 400), "red").save(image_path)
        self.pool = [{"sha256": hashlib.sha256(image_path.read_bytes()).hexdigest(),
                      "path": str(image_path), "quality": .8, "tags": []}]
        job = self.start("cool_model_1")
        with patch.object(routes, "model_call", return_value={"admission": "unknown", "regions": []}):
            job = self.advance(job)
        self.assertEqual(job["state"], "failed")
        self.assertNotIn("wall", job)

    def test_abstract_processes_selected_cutouts_and_fills_real_rectangular_slot(self):
        image_path = self.root / "source.png"
        Image.new("RGB", (800, 1000), "#5b8cab").save(image_path)
        sha = hashlib.sha256(image_path.read_bytes()).hexdigest()
        self.pool = [{"sha256": sha, "path": str(image_path), "quality": .8, "tags": []}]
        fact = {"admission": "pass", "clarity": 3, "exposure": 3, "regions": [
            {"kind": kind, "box": [.1, .1, .9, .9], "complete": True, "front": None, "fit": 3}
            for kind in ("object", "scene")]}
        def model(prompt, image, tokens=2600):
            if prompt.startswith("Compare original"):
                return {"usable": True}
            if "Requested kind:" in prompt:
                kind = "scene" if "Requested kind: scene" in prompt else "object"
                return {"usable": True, "kind": kind, "box": [.1, .1, .9, .9],
                        "polygon": [] if kind == "scene" else [[.1,.1],[.3,.1],[.5,.1],[.7,.1],
                            [.9,.1],[.9,.3],[.9,.5],[.9,.7],[.9,.9],[.7,.9],[.3,.9],[.1,.9]],
                        "view": "unknown", "toe_direction": "unknown"}
            return fact
        job = self.start("cool_model_1")
        with patch.object(routes, "model_call", side_effect=model):
            for _ in range(25):
                if job.get("next"):
                    route = routes.ROUTE+"/"+job["job_id"]
                    step = job["next"]["id"]
                    crop = self.client.get(route+"/source/"+step, headers=self.headers).content
                    with Image.open(BytesIO(crop)) as original:
                        mask = Image.new("RGBA", original.size)
                        subject = original.convert("RGBA").crop((10, 10, original.width-10, original.height-10))
                        mask.paste(subject, (10, 10))
                    output = BytesIO()
                    mask.save(output, format="PNG")
                    response = self.client.post(route+"/result/"+step, headers=self.headers, content=output.getvalue())
                    self.assertEqual(response.status_code, 200, response.text)
                    job = response.json()
                else:
                    job = self.advance(job)
                if job["state"] == "render":
                    break
            self.assertEqual(job["state"], "render", job)
        saved = json.loads((self.root / "daily-template-jobs" / job["job_id"] / "job.json").read_text())
        self.assertEqual(set(saved["processed"]), {"1", "2", "4"})
        self.assertEqual(set(saved["selected"]), {sha})
        self.assertEqual([entry["result"] for entry in saved["audit"] if entry["stage"] == "cutout"], ["pass", "pass"])


if __name__ == "__main__":
    unittest.main()
