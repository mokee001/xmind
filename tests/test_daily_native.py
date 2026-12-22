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
        self.raw_model_json = native.model_json
        model = patch.object(native, "model_json", side_effect=AssertionError("unexpected model call"))
        self.model = model.start()
        self.addCleanup(model.stop)

    def begin(self, template, count, **extra):
        for i in range(count):
            p = self.root / f"{i}.jpg"
            p.write_bytes(image_data(color=(i * 13, 70, 210)))
            self.pool.append(dict(sha256=sha256(p.read_bytes()).hexdigest(), path=str(p), quality=1, tags=[]))
        if self.pool:
            self.pool.append(self.pool[-1])
        job = self.start(template, **extra)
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
        self.assertEqual(done["wall"]["templateVersion"], "0.4.0")
        self.assertEqual(len(done["wall"]["photoIDs"]), 10)
        self.assertEqual(self.model.call_count, 11)
        self.assertTrue(self.model.call_args.kwargs["review"])
        self.assertEqual(Image.open(BytesIO(self.model.call_args.args[1])).size, (750, 1000))

    def assert_empty(self, job):
        self.assertEqual(job["state"], "render", job)
        spec = self.composition()
        self.assertEqual(spec["files"], [])
        plan = spec["plan"]
        self.assertEqual(plan["mode"], "empty")
        self.assertEqual(plan["photos"], [])
        self.assertEqual(plan["tile_fills"], {})
        self.assertEqual(len(plan["background_gradient"]), 3)
        self.assertEqual(len(plan["design"]["stars"]), 37)
        self.assertIsNone(plan["color_name"])
        self.assertIsNone(plan["card_color"])
        done = self.submit()
        self.assertEqual(done["state"], "completed")
        self.assertEqual(done["wall"]["photoIDs"], [])
        self.assertEqual(done["wall"]["templateVersion"], "0.4.0")
        self.assertEqual(self.submit(), done)

    def test_empty_album_requires_no_model_or_photo_material(self):
        self.check.return_value = "qwen_unavailable"
        self.assert_empty(self.advance(self.begin(native.CAPTCHA, 0)))
        self.check.assert_not_called()
        self.model.assert_not_called()

    def test_provider_outage_still_blocks_jobs_with_candidates(self):
        path = self.root / "one.jpg"
        path.write_bytes(image_data())
        self.pool.append(dict(sha256=sha256(path.read_bytes()).hexdigest(), path=str(path), quality=1, tags=[]))
        self.check.return_value = "qwen_unavailable"
        request = dict(device_id="test-device", selection_contract="contract", daily_template=native.CAPTCHA,
                       task_id="outage", color_scan_complete=True)
        res = self.client.post(routes.ROUTE, json=request, headers=self.headers)
        self.assertEqual(res.status_code, 503)
        self.model.assert_not_called()
        self.assertFalse(self.saved)

    def test_no_snapshot_needs_completed_scan_and_explicit_server_evidence(self):
        def missing(scope):
            raise self.gateway.selection.SelectionUnavailable("no snapshot")
        status = dict(stage="needs_photos", workerActive=False, resumeRequired=False, _input_count=0, _state="missing")
        self.gateway.selection.candidate_pool = missing
        self.gateway.selection.preparation = lambda scope: status
        request = dict(device_id="test-device", selection_contract="contract", daily_template=native.CAPTCHA,
                       task_id="scan", color_scan_complete=False)
        def start():
            return self.client.post(routes.ROUTE, json=request, headers=self.headers)
        self.assertEqual(start().status_code, 409)
        request["color_scan_complete"] = True
        for change in (dict(stage="queued"), dict(workerActive=True), dict(resumeRequired=True),
                       dict(_state="failed"), dict(_input_count=1), dict(_input_count=1, _state="awaiting_photos")):
            with patch.dict(status, change):
                self.assertEqual(start().status_code, 409)
        job = start().json()
        self.url = routes.ROUTE + "/" + job["job_id"]
        self.assert_empty(self.advance(job))
        request["color_scan_complete"] = False  # same job can resume without a new scan or model call
        self.assertEqual(start().json()["state"], "completed")
        self.model.assert_not_called()

    def test_held_photo_is_not_sent_or_misrepresented_as_output(self):
        job = self.begin(native.CAPTCHA, 1)
        job = self.send(job, dict(local_gate="held", risk_categories=["credential"]))
        self.assert_empty(self.advance(job))
        self.model.assert_not_called()

    def test_incomplete_scan_with_only_held_candidates_is_not_empty(self):
        job = self.begin(native.CAPTCHA, 1, color_scan_complete=False)
        job = self.send(job, dict(local_gate="held", risk_categories=["credential"]))
        self.assertEqual(self.advance(job)["state"], "failed")
        self.model.assert_not_called()
        self.assertFalse(self.saved)

    def test_explicit_rejection_does_not_trigger_paid_empty_review(self):
        job = self.grid(1)
        self.model.side_effect = [{**fact(), "admission": "exclude", "reason": "screenshot", "colors": []}]
        self.assert_empty(self.advance(self.advance(job)))
        self.assertEqual(self.model.call_count, 1)

    def test_unknown_never_passes_as_empty(self):
        job = self.grid(1)
        self.model.side_effect = [{**fact(), "admission": "unknown", "reason": "uncertain", "colors": []}]
        self.assertEqual(self.advance(self.advance(job))["state"], "failed")
        self.assertEqual(self.model.call_count, 1)
        self.assertFalse(self.saved)

    def test_partial_and_grid_background_fallback_are_explicit(self):
        job = self.grid(3)
        self.model.side_effect = [{**fact(), "simple_background": False} for _ in range(3)] + [native.PASS]
        for _ in range(4):
            job = self.advance(job)
        self.assertEqual(job["state"], "render", job)
        comp = self.composition()
        plan = comp["plan"]
        self.assertEqual(plan["mode"], "partial")
        self.assertEqual(len(plan["background_gradient"]), 3)
        self.assertEqual(set(plan["tile_fills"]), {"photo06", "photo05", "photo04", "photo09", "photo08", "photo07"})
        self.assertEqual([p["slot"] for p in plan["photos"]], ["photo03", "photo02", "photo01"])
        self.assertEqual(len(comp["files"]), 3)
        self.assertEqual(len(self.submit()["wall"]["photoIDs"]), 3)
        self.assertEqual(self.model.call_count, 4)
        self.assertEqual(self.model.call_args.args[0], native.package(native.CAPTCHA)[2].review_prompt(3))

    def test_ten_complex_images_produce_standard_grid_and_gradient(self):
        job = self.grid(10)
        self.model.side_effect = [{**fact(), "simple_background": False} for _ in range(10)] + [native.PASS]
        for _ in range(11):
            job = self.advance(job)
        self.assertEqual(job["state"], "render", job)
        plan = self.composition()["plan"]
        self.assertEqual((plan["mode"], len(plan["photos"]), plan["tile_fills"]), ("standard", 9, {}))
        self.assertEqual(len(plan["background_gradient"]), 3)
        self.assertEqual(len(self.submit()["wall"]["photoIDs"]), 9)

    def test_yellow_grid_rejects_blue_dominant_tile_and_busy_green_background(self):
        # Synthetic evidence includes two deliberately optimistic model responses.
        yellow, blue, green = (245, 215, 30, 255), (25, 75, 225, 255), (55, 165, 30, 255)
        grids = [bytes(yellow) * 4096] * 9
        grids.append(bytes(yellow) * 1152 + bytes(blue) * 2944)
        grids.append(b"".join(bytes(yellow if (i + i // 64) % 3 == 0 else green) for i in range(4096)))
        job = self.begin(native.CAPTCHA, len(grids))
        answers = []
        for i, grid in enumerate(grids):
            job = self.send(job, dict(width=800, height=800, local_gate="clear", risk_categories=[],
                preview_jpeg=b64(image_data((512, 512))), faces=[], text_bounds=[], pixels_rgba64=b64(grid)))
            answer = fact()
            item = answer["colors"][0]
            del item["name"]
            answer["colors"] = dict.fromkeys(("RED", "ORANGE", "YELLOW", "GREEN", "BLUE", "PURPLE"))
            answer["colors"]["YELLOW"] = item
            answer["scene"] = "nature" if i == 10 else "pet" if i == 9 else "object"
            answer["simple_background"] = i == 10
            answers.append(answer)
        self.model.side_effect = answers + [native.PASS]
        for _ in range(len(grids) + 1):
            job = self.advance(job)
        self.assertEqual(job["state"], "render", job)
        plan = self.composition()["plan"]
        self.assertEqual((plan["color_name"], plan["mode"]), ("YELLOW", "standard"))
        self.assertEqual(len(plan["background_gradient"]), 3)
        self.assertSetEqual(set(self.submit()["wall"]["photoIDs"]), {p["sha256"] for p in self.pool[:9]})

    def test_invalid_observation_can_only_be_omitted_if_standard_plan_remains(self):
        job = self.grid(10)
        self.model.side_effect = [fact() for _ in range(9)] + [{}, native.PASS]
        for _ in range(11):
            job = self.advance(job)
        self.assertEqual(job["state"], "render", job)
        plan = self.composition()["plan"]
        self.assertEqual(plan["mode"], "standard")
        self.assertNotIn(self.pool[9]["sha256"], self.submit()["wall"]["photoIDs"])
        self.assertEqual(self.model.call_count, 11)

    def test_color_ios_version_matches_service(self):
        _, config, _ = native.package(native.CAPTCHA)
        ios = Path(__file__).resolve().parents[1] / "photo-wall-app/modules/local-photo-curation/ios"
        runner = (ios / "DailyTemplateRunner.swift").read_text()
        self.assertIn(f'"{native.CAPTCHA}": "{config["version"]}"', runner)

    def test_qwen_payload_uses_shared_decoder(self):
        with patch.object(native.daily_model, "provider") as provider:
            client = provider.return_value
            def run(text):
                client._post.return_value = {"model": "qwen3.8-flash",
                                              "choices": [{"finish_reason": "stop", "message": {"content": text}}]}
                return self.raw_model_json("test", b"dummy")
            self.assertEqual(run("```json\n{}\n```"), {})
            self.assertEqual(client._post.call_args.args[0]["temperature"], 0)
            with self.assertRaisesRegex(ValueError, "duplicate_json_key"):
                run('{"admission":"exclude","admission":"pass"}')

    def test_provider_mismatch_and_invalid_envelope_are_fatal(self):
        choice = {"finish_reason": "stop", "message": {"content": "{}"}}
        with patch.object(native.daily_model, "provider") as provider:
            client = provider.return_value
            for reply in [{"choices": [choice]}, {"model": "other", "choices": [choice]},
                          *({"model": "qwen3.8-flash", "choices": choices}
                            for choices in (None, [], [choice, choice], [None], [{}], [{"message": 123}]))]:
                client._post.return_value = reply
                with self.assertRaisesRegex(RuntimeError, "invalid_model_response"):
                    self.raw_model_json("test", b"dummy")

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
