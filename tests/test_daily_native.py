"""Exercise the real daily-template routes and the shipped selectors offline."""
import base64
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import unittest
from unittest.mock import patch

from PIL import Image
from backend import daily_native as native, daily_template_routes as routes

if __package__:
    from . import test_daily_templates as fixtures
else:
    import test_daily_templates as fixtures


def image_data(size=(800, 800), color=(5, 60, 220), fmt="JPEG"):
    buf = BytesIO()
    im = Image.new("RGBA" if len(color) == 4 else "RGB", size, color)
    im.paste((252, 251, 250), (1, 1, 10, 10))
    im.save(buf, format=fmt)
    return buf.getvalue()


def b64(data):
    return base64.b64encode(data).decode()


def fact():
    return {"admission": "pass", "reason": "none", "scene": "nature", "simple_background": True,
            "clarity": 4, "colors": [{"name": "BLUE", "strength": 4, "regions": [
                {"box": [.05, .05, .95, .95], "subject_preserved": True,
                 "content_id": "a", "decoration_suitable": True}]}]}


class NativeTests(unittest.TestCase):
    start = fixtures.DailyTemplateTests.start
    advance = fixtures.DailyTemplateTests.advance

    def setUp(self):
        fixtures.DailyTemplateTests.setUp(self)
        model = patch.object(native, "model_json", side_effect=AssertionError("unexpected model call"))
        self.model = model.start()
        self.addCleanup(model.stop)

    def begin(self, template, count):
        for i in range(count):
            p = self.root / f"{i}.jpg"
            p.write_bytes(image_data(color=(i * 13, 70, 210)))
            self.pool.append(dict(sha256=sha256(p.read_bytes()).hexdigest(), path=str(p), quality=1, tags=[]))
        if self.pool:
            self.pool.append(self.pool[-1])
        job = self.start(template)
        self.assertEqual(job["candidate_count"], count)
        self.url = routes.ROUTE + "/" + job["job_id"]
        return job

    def send(self, job, data):
        key = job["next"]["id"]
        raw = self.client.get(self.url + "/source/" + key, headers=self.headers).content
        data["sha256"] = sha256(raw).hexdigest()
        res = self.client.post(self.url + "/result/" + key, json=data, headers=self.headers)
        self.assertEqual(res.status_code, 200, res.text[:180])
        return res.json()

    def grid(self, n):
        job = self.begin(native.CAPTCHA, n)
        for _ in range(n):
            job = self.send(job, dict(width=800, height=800, local_gate="clear", risk_categories=[],
                preview_jpeg=b64(image_data((512, 512))), faces=[], text_bounds=[],
                pixels_rgba64=b64(bytes((10, 80, 220, 255)) * 4096)))
        self.model.assert_not_called()
        return job

    def composition(self):
        res = self.client.get(self.url + "/composition", headers=self.headers)
        self.assertEqual(res.status_code, 200)
        self.assertNotIn(str(self.root), res.text)
        data = res.json()
        for item in data["files"]:
            url = self.url + "/material/" + item["id"]
            self.assertEqual(self.client.get(url, headers={"X-Account-Token": "other"}).status_code, 404)
            material = self.client.get(url, headers=self.headers)
            self.assertEqual(sha256(material.content).hexdigest(), item["sha256"])
        self.assertEqual(self.client.get(self.url + "/material/912", headers=self.headers).status_code, 404)
        return data

    def submit(self):
        data = image_data((1800, 2400), fmt="PNG")
        return self.client.post(self.url + "/artwork", headers=self.headers, content=data).json()

    def test_grid_all_candidates_and_poster_review_once(self):
        job = self.grid(10)
        self.model.side_effect = [fact() for _ in range(10)] + [native.PASS]
        for _ in range(11):
            job = self.advance(job)
        self.assertEqual(job["state"], "render")
        comp = self.composition()
        self.assertEqual(len(comp["plan"]["photos"]), 10)
        self.assertEqual(len(comp["files"]), 10)
        self.assertEqual(comp["plan"]["color_name"], "BLUE")
        self.assertEqual(sum(p["decorate"] for p in comp["plan"]["photos"]), 1)
        done = self.submit()
        self.assertEqual(self.submit(), done)
        self.assertEqual(done["wall"]["title"], "颜色验证码")
        self.assertEqual(done["wall"]["templateVersion"], "0.3.3")
        self.assertEqual(len(done["wall"]["photoIDs"]), 10)
        self.assertEqual(self.model.call_count, 11)
        self.assertTrue(self.model.call_args.kwargs["review"])
        self.assertEqual(Image.open(BytesIO(self.model.call_args.args[1])).size, (750, 1000))

    def test_held_photo_is_not_sent_or_misrepresented_as_output(self):
        job = self.begin(native.CAPTCHA, 1)
        job = self.send(job, dict(local_gate="held", risk_categories=["credential"]))
        job = self.advance(job)
        self.assertEqual(job["state"], "failed")
        self.assertIn("照片不足", job["error"])
        self.model.assert_not_called()
        self.assertFalse(self.saved)

    def test_model_failure_does_not_repeat_on_resume(self):
        job = self.grid(2)
        self.model.side_effect = RuntimeError("qwen_timeout")
        self.assertEqual(self.advance(job)["state"], "failed")
        self.assertEqual(self.advance(self.start(native.CAPTCHA))["state"], "failed")
        self.assertEqual(self.model.call_count, 1)
        self.assertFalse(self.saved)

    def test_first_four_strict_and_later_unknown_never_selected(self):
        job = self.grid(6)
        self.model.side_effect = [fact() for _ in range(4)] + [{}, fact()]
        for _ in range(6):
            job = self.advance(job)
            self.assertEqual(job["state"], "processing")
        self.assertEqual(self.advance(job)["state"], "failed")
        state = json.loads((self.root / "daily-template-jobs" / job["job_id"] / "job.json").read_text())
        self.assertNotIn("fact", state["records"][4])
        self.assertEqual(state["same_color_counts"]["BLUE"], 5)

    def test_invalid_review_never_saves(self):
        job = self.grid(10)
        self.model.side_effect = [fact() for _ in range(10)] + [{**native.PASS, "crop_problem": True}]
        for _ in range(11):
            job = self.advance(job)
        self.assertEqual(self.submit()["state"], "failed")
        self.assertFalse(self.saved)
        self.assertEqual(self.model.call_count, 11)

    def test_sticker_ios_pins_match_the_delivered_design(self):
        package, config, _ = native.package(native.STICKER)
        ios = Path(__file__).resolve().parents[1] / "photo-wall-app/modules/local-photo-curation/ios"
        runner = (ios / "DailyTemplateRunner.swift").read_text()
        renderer = (ios / "StickerTemplate.swift").read_text()
        version = config["version"]
        self.assertIn(f'"{native.STICKER}": "{version}"', runner)
        self.assertIn(f'design.version == "{version}"', renderer)
        for name in ("config.json", "assets/background.png", "assets/silver-glitter.png",
                     *(f"assets/fallback/{slot}.png" for slot in config["slots"])):
            digest = sha256((package / name).read_bytes()).hexdigest()
            self.assertIn(f'"{name}": "{digest}"', renderer, name)

    def test_sticker_zero_candidates_only_designated_assets(self):
        job = self.advance(self.begin(native.STICKER, 0))
        self.assertEqual(job["state"], "render")
        info = self.composition()
        self.assertEqual(len(info["files"]), 8)
        self.assertTrue(all(m["kind"] == "asset" for m in info["files"]))
        self.assertTrue(all(s["status"] == "fallback" for s in info["plan"]["slots"].values()))
        wall = self.submit()["wall"]
        self.assertEqual((wall["title"], wall["templateVersion"], wall["photoIDs"]), ("镭射贴纸", "0.2.5", []))
        self.model.assert_not_called()

    def test_sticker_rejection_reassigns_and_prevents_stale_step(self):
        job = self.begin(native.STICKER, 1)
        data = dict(faces=[dict(box=[.4, .25, .18, .2], quality=.8, roll=0, yaw=0)], classes=[],
                    brightness=.48, edge=.4, poses=[], full_bodies=[])
        job = self.advance(self.send(job, data))
        self.assertEqual(job["next"]["action"], "sticker-process")
        self.assertNotIn("source", job["next"]["spec"])
        self.assertIn("target", job["next"]["spec"])
        self.assertEqual(job["next"]["spec"]["mode"], "person")
        first = job["next"]["slot"]
        png = b64(image_data((40, 40), (20, 80, 220, 255), "PNG"))
        meta = dict(size=[40, 40], faces=[], alpha_centroid=[.5, .5], touches_crop_edges=[False]*4)
        job = self.advance(self.send(job, dict(meta=meta, png=png)))
        self.assertNotEqual(job["next"]["slot"], first)
        meta["faces"] = [[.2, .1, .4, .3]]
        job = self.advance(self.send(job, dict(meta=meta, png=png)))
        self.assertEqual(job["state"], "render")
        plan = self.composition()
        self.assertEqual(sum(item["kind"] == "processed" for item in plan["files"]), 1)
        self.assertEqual(plan["plan"]["slots"][first]["status"], "fallback")
        self.assertEqual(self.submit()["wall"]["photoIDs"], [self.pool[0]["sha256"]])
        self.model.assert_not_called()

    def test_changed_evidence_and_cross_account_denied(self):
        self.begin(native.STICKER, 1)
        self.assertEqual(self.client.post(self.url + "/result/0", headers=self.headers, json={}).status_code, 422)
        self.assertEqual(self.client.get(self.url + "/source/0", headers={"X-Account-Token": "other"}).status_code, 404)
        self.assertEqual(self.client.get(self.url + "/composition", headers=self.headers).status_code, 409)
        self.assertFalse(self.saved)
