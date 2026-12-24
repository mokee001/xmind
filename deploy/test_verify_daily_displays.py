import copy
from datetime import datetime, timezone
import json
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory
import unittest

from PIL import Image

if __package__:
    from .verify_daily_displays import EXPECTED, STAGES, timestamp, verify
else:
    from verify_daily_displays import EXPECTED, STAGES, timestamp, verify


def base36(value):
    digits = ""
    while value:
        value, index = divmod(value, 36)
        digits = "0123456789abcdefghijklmnopqrstuvwxyz"[index] + digits
    return digits


class DisplayProofTests(unittest.TestCase):
    device = "PHOTOWALL-E590"
    since = timestamp("2026-12-18T15:41:00+08:00")

    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name) / "echo-display-1234-abc"
        self.directory.mkdir()
        self.history = {"records": []}
        self.events = []
        self.images = []
        self.automation = None
        for n, (template, (_, title)) in enumerate(EXPECTED.items()):
            start = self.since + 1000 * (n + 1)
            task = "echo-" + base36(start) + "-xyz"
            revision = str(9007199254740992 + n)
            for i, stage in enumerate(STAGES):
                row = dict(id=task, event=stage, atMs=start + i * 10)
                if stage == "preview_download":
                    row["outcome"] = "ok"
                if stage in ("publish_accepted", "display_ack_observed"):
                    row["revision"] = revision
                self.events.append(row)
            path = self.directory / f"{start + 15}-sample.png"
            self.images.append(path)
            with Image.new("RGB", (1800, 2400), ("#78bbff", "#a3cf13")[n]) as image:
                image.paste("#ffffff", (20, 40, 300, 800))
                image.save(path)
            date = datetime.fromtimestamp((start + 49) / 1000, tz=timezone.utc)
            self.history["records"].append(dict(
                id=self.device + ":" + revision, revision=revision, title=title,
                taskId=task, templateId=template, date=date.isoformat(timespec="milliseconds"),
                image={"uri": f"file:///app/Documents/{self.directory.name}/{path.name}"}))

    def check(self, template_id=None):
        for name, value in (("history", self.history), ("display-timings", self.events),
                            ("automation", self.automation)):
            if value is not None:
                (self.directory / (name + ".json")).write_text(json.dumps(value))
        return verify(self.directory, self.device, self.since, template_id)

    def single(self, template, title):
        row = self.history["records"][0]
        row.update(templateId=template, title=title)
        self.history["records"] = [row]
        self.events = [event for event in self.events if event["id"] == row["taskId"]]
        for event in self.events:
            if event["event"] != "preview_download":
                event["templateId"] = template
        self.automation = {"task": {"id": row["taskId"], "mode": template, "state": "succeeded",
                                    "templateId": template, "previewUri": row["image"]["uri"]}}
        self.images[1].unlink()
        return row

    def test_sticker_accepts_its_clear_outer_rim_but_not_invisible_rgb_noise(self):
        template = "sticker_model_1"
        self.single(template, "镭射贴纸")
        with Image.open(self.images[0]) as poster:
            image = poster.convert("RGBA")
        alpha = Image.new("L", image.size)
        alpha.paste(255, (10, 10, 1790, 2390))
        image.putalpha(alpha)
        image.save(self.images[0])
        self.assertEqual(list(self.check(template)), [template])
        # Clear the only visible detail. Hidden RGB is still varied.
        alpha.paste(0, (20, 40, 300, 800))
        image.putalpha(alpha)
        image.save(self.images[0])
        with self.assertRaisesRegex(ValueError, "solid-color sticker"):
            self.check(template)

    def test_red_cover_requires_the_current_fixed_header_even_with_a_valid_ack(self):
        template = "sticker_model_1"
        self.single(template, "镭射贴纸")
        self.check(template)
        def current():
            return verify(self.directory, self.device, self.since, template, sticker_version="0.2.5")
        with self.assertRaisesRegex(ValueError, "sticker header differs"):
            current()
        bg = Path(__file__).resolve().parents[1] / "assets/templates/sticker_model_1/package/assets/background.png"
        with Image.open(bg) as im:
            artwork = im.convert("RGBA")
        artwork.putpixel((1000, 1000), (22, 33, 44, 255))
        artwork.save(self.images[0])
        self.assertEqual(current()[template]["sticker_version"], "0.2.5")
        artwork.putpixel((1000, 341), (22, 33, 44, 0))
        artwork.save(self.images[0])
        with self.assertRaisesRegex(ValueError, "sticker header differs"):
            current()

    def test_petshare_needs_its_own_history_and_hardware_revision(self):
        template = "petshare_model_1"
        record = self.single(template, "宠物盯")
        self.assertEqual(self.check(template)[template]["revision"], record["revision"])
        self.events[-1]["templateId"] = "pets.five_pet_collage"
        with self.assertRaisesRegex(ValueError, "different template"):
            self.check(template)
        self.events[-1]["templateId"] = template
        self.events[-1]["revision"] = "another-publication"
        with self.assertRaisesRegex(ValueError, "revisions disagree"):
            self.check(template)

    def daily_proof(self, template, title):
        record = self.single(template, title)
        proof = self.check(template)[template]
        self.assertEqual((proof["task"], proof["revision"]), (record["taskId"], record["revision"]))
        record["title"] = "错误的模板名称"
        with self.assertRaisesRegex(ValueError, "unexpected template title"):
            self.check(template)
        record["title"] = title
        self.events[-1]["templateId"] = "christmas_model_1"
        with self.assertRaisesRegex(ValueError, "different template"):
            self.check(template)
        self.events[-1]["templateId"] = template
        self.events[-1]["revision"] = "another-publication"
        with self.assertRaisesRegex(ValueError, "revisions disagree"):
            self.check(template)
        self.events[-1]["revision"] = record["revision"]
        with Image.open(self.images[0]) as poster:
            image = poster.convert("RGBA")
        image.putpixel((800, 1100), (34, 55, 99, 254))
        image.save(self.images[0])
        with self.assertRaisesRegex(ValueError, "fully opaque"):
            self.check(template)

    def test_travel_journal_requires_its_own_fresh_display(self):
        self.daily_proof("traveljournal_model_1", "旅行日记")

    def test_almanac_requires_its_own_fresh_display(self):
        self.daily_proof("calendar_model_1", "那年今日老黄历")

    def test_daily_life_requires_its_own_fresh_display(self):
        self.daily_proof("dailylife_model_1", "我的日常")

    def test_go_display(self):
        self.daily_proof("go_model_1", "超赞")

    def test_petplanet_requires_its_own_fresh_display(self):
        self.daily_proof("petplanet_model_1", "宠物星球")

    def test_christmas_requires_its_own_task_and_hardware_ack(self):
        template = "christmas_model_1"
        record = self.single(template, "圣诞限定")
        proof = self.check(template)[template]
        self.assertEqual((proof["task"], proof["revision"]), (record["taskId"], record["revision"]))
        self.events[-1]["templateId"] = "petshare_model_1"
        with self.assertRaisesRegex(ValueError, "different template"):
            self.check(template)
        self.events[-1]["templateId"] = template
        self.events[-1]["revision"] = "another-publication"
        with self.assertRaisesRegex(ValueError, "revisions disagree"):
            self.check(template)

    def test_christmas_requires_an_opaque_full_size_poster(self):
        template = "christmas_model_1"
        self.single(template, "圣诞限定")
        with Image.open(self.images[0]) as poster:
            image = poster.convert("RGBA")
        image.crop((0, 0, 1800, 2399)).save(self.images[0])
        with self.assertRaisesRegex(ValueError, "1800×2400 PNG"):
            self.check(template)
        image.putpixel((900, 1200), (34, 55, 99, 254))
        image.save(self.images[0])
        with self.assertRaisesRegex(ValueError, "fully opaque"):
            self.check(template)

    def test_color_captcha_requires_opaque_pixels_including_interior(self):
        template = "colorwalk_model_2"
        record = self.single(template, "颜色验证码")
        self.assertEqual(self.check(template)[template]["task"], record["taskId"])
        with Image.open(self.images[0]) as poster:
            image = poster.convert("RGBA")
        image.putpixel((900, 1200), (34, 55, 99, 254))
        image.save(self.images[0])
        with self.assertRaisesRegex(ValueError, "fully opaque"):
            self.check(template)

    def test_new_template_cannot_use_another_identity_or_incomplete_receipt(self):
        template = "colorwalk_model_2"
        record = self.single(template, "颜色验证码")
        with self.assertRaisesRegex(ValueError, "unknown template ID"):
            self.check("typo")
        with self.assertRaisesRegex(ValueError, "missing post-release"):
            self.check("sticker_model_1")
        with self.assertRaisesRegex(ValueError, "missing post-release"):
            self.check()
        record["title"] = "色彩漫步"
        with self.assertRaisesRegex(ValueError, "unexpected template title"):
            self.check(template)
        record["title"] = "颜色验证码"
        ack = self.events.pop()
        with self.assertRaisesRegex(ValueError, "stages"):
            self.check(template)
        self.events.append({**ack, "templateId": "colorwalk_model_1"})
        with self.assertRaisesRegex(ValueError, "different template"):
            self.check(template)
        self.events[-1].pop("templateId")
        with self.assertRaisesRegex(ValueError, "missing template ID"):
            self.check(template)
        self.events[-1] = {**ack, "revision": "other"}
        with self.assertRaisesRegex(ValueError, "revisions disagree"):
            self.check(template)
        self.events[-1] = ack
        self.automation["task"]["mode"] = "color"
        with self.assertRaisesRegex(ValueError, "contradicts"):
            self.check(template)

    def test_single_template_never_substitutes_an_older_receipt(self):
        template = "sticker_model_1"
        record = self.single(template, "镭射贴纸")
        self.history["pending"] = {"templateId": template, "timingId": "newer"}
        with self.assertRaisesRegex(ValueError, "pending"):
            self.check(template)
        self.history.pop("pending")
        self.events.append(dict(event="invoked", id="newer", atMs=self.since + 2000, templateId=template))
        with self.assertRaisesRegex(ValueError, "newer task"):
            self.check(template)
        self.events[-1]["templateId"] = "colorwalk_model_2"
        self.assertEqual(list(self.check(template)), [template])
        newer = {**record, "date": str(self.since + 3000), "taskId": "echo-" + base36(self.since + 2500) + "-other"}
        self.history["records"].insert(0, newer)
        with self.assertRaisesRegex(ValueError, "missing invocation"):
            self.check(template)

    def test_original_single_template_still_accepts_legacy_journals(self):
        self.images[1].unlink()
        self.assertEqual(list(self.check("colorwalk_model_1")), ["colorwalk_model_1"])

    def test_two_exact_receipts_and_untouched_old_rows(self):
        self.assertEqual(timestamp(str(self.since)), self.since)
        with self.assertRaises(ValueError):
            timestamp("2026-12-18T15:41:00")
        old = {**self.history["records"][0], "date": "2025-01-01T00:00:00Z",
               "taskId": "old-task", "id": "old:1", "image": {}}
        self.history["records"].append(old)
        self.events.insert(0, dict(id="old-task", event="attempt_failed", atMs=1))
        self.automation = {"task": {"id": "old-task", "mode": "color", "startedAt": 1, "state": "failed"}}
        before = copy.deepcopy(self.history)
        result = self.check()
        self.assertEqual(set(result), set(EXPECTED))
        self.assertEqual(result["cool_model_1"]["revision"], "9007199254740993")
        self.assertEqual(json.loads((self.directory / "history.json").read_text()), before)

    def test_optional_automation_matches_one_completed_task(self):
        current = self.history["records"][1]
        self.automation = {"task": {"id": current["taskId"], "mode": "abstract",
                                    "state": "succeeded", "templateId": current["templateId"]}}
        self.assertEqual(len(self.check()), 2)
        self.automation["task"]["state"] = "failed"
        with self.assertRaisesRegex(ValueError, "contradicts"):
            self.check()
        self.automation["task"].update(id="newer", startedAt=self.since + 5000)
        with self.assertRaisesRegex(ValueError, "newer task"):
            self.check()

    def test_old_receipt_or_pre_release_start_never_counts(self):
        self.since += 1001
        with self.assertRaisesRegex(ValueError, "before this release"):
            self.check()
        self.since += 50
        with self.assertRaisesRegex(ValueError, "missing post-release"):
            self.check()

    def test_catalog_generation_or_publish_alone_is_not_display(self):
        full = self.events
        for i, stage in enumerate(STAGES):
            with self.subTest(stage=stage), self.assertRaises(ValueError):
                self.events = full[:i] + full[i + 1:]
                self.check()

    def test_cannot_join_other_tasks_or_revisions(self):
        for key, value in (("id", "other"), ("revision", "9007199254740993"),
                           ("revision", 9007199254740992), ("templateId", "template_1"),
                           ("atMs", 1)):
            original = self.events[5]
            self.events[5] = {**original, key: value}
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                self.check()
            self.events[5] = original
        self.history["records"][0]["id"] = "other:9007199254740992"
        with self.assertRaisesRegex(ValueError, "device"):
            self.check()

    def test_failed_or_incomplete_attempt_cannot_borrow_old_evidence(self):
        self.events.insert(3, {**self.events[2], "event": "attempt_failed"})
        with self.assertRaisesRegex(ValueError, "failed attempt"):
            self.check()
        self.events.insert(4, {**self.events[0], "atMs": self.events[2]["atMs"]})
        with self.assertRaisesRegex(ValueError, "stages"):
            self.check()

    def test_missing_or_reused_images_fail(self):
        shutil.copyfile(self.images[1], self.images[0])
        with self.assertRaisesRegex(ValueError, "identical"):
            self.check()
        for data in (b"not a png", self.images[0].read_bytes()[:128], None):
            if data is None:
                self.images[0].unlink()
            else:
                self.images[0].write_bytes(data)
            with self.assertRaises(ValueError):
                self.check()
        self.images[0].symlink_to(self.images[1])
        with self.assertRaisesRegex(ValueError, "unsafe"):
            self.check()

    def test_wrong_dimensions_and_blank_output_fail(self):
        for size in ((180, 240), (1800, 2400)):
            Image.new("RGB", size, "black").save(self.images[0])
            with self.assertRaises(ValueError):
                self.check()

    def test_6767_shifted_down_236_pixels_fails_even_with_display_receipt(self):
        # Reproduce a displaced snapshot with the bottom cropped off.
        with Image.open(self.images[1]) as poster:
            shifted = Image.new("RGBA", poster.size)
            shifted.paste(poster, (0, 236))
        self.assertEqual(shifted.getbbox(), (0, 236, 1800, 2400))
        shifted.save(self.images[1])
        with self.assertRaisesRegex(ValueError, "cool_model_1: transparent top edge"):
            self.check()

    def test_6767_each_transparent_edge_is_rejected_independently(self):
        with Image.open(self.images[1]) as source:
            original = source.convert("RGBA")
        for edge, rect in (("top", (0, 0, 1800, 1)), ("bottom", (0, 2399, 1800, 2400)),
                           ("left", (0, 0, 1, 2400)), ("right", (1799, 0, 1800, 2400))):
            with self.subTest(edge=edge):
                image = original.copy()
                image.paste((255, 255, 255, 0), rect)
                image.save(self.images[1])
                with self.assertRaisesRegex(ValueError, "transparent " + edge + " edge"):
                    self.check()

    def test_6767_tolerates_antialiasing_but_a_stray_pixel_cannot_hide_a_clear_row(self):
        with Image.open(self.images[1]) as source:
            image = source.convert("RGBA")
        image.paste((0, 0, 0, 128), (0, 0, 1800, 1))
        image.paste((0, 0, 0, 0), (0, 0, 3, 3))
        image.paste((0, 0, 0, 255), (0, 2399, 1800, 2400))
        image.save(self.images[1])
        self.assertEqual(len(self.check()), 2)
        image.paste((0, 0, 0, 0), (0, 0, 1799, 1))
        image.save(self.images[1])
        with self.assertRaisesRegex(ValueError, "transparent top edge"):
            self.check()

    def test_6767_edge_rule_does_not_apply_to_colorwalk(self):
        with Image.open(self.images[0]) as source:
            image = source.convert("RGBA")
        image.paste((0, 0, 0, 0), (0, 0, 1800, 1))
        image.save(self.images[0])
        self.assertEqual(len(self.check()), 2)

    def test_no_external_image_or_unconfirmed_task(self):
        record = self.history["records"][0]
        self.history["pending"] = {"timingId": record["taskId"]}
        with self.assertRaisesRegex(ValueError, "pending"):
            self.check()
        self.history.pop("pending")
        record["image"]["uri"] = "https://example.invalid/preview.png"
        with self.assertRaisesRegex(ValueError, "URI"):
            self.check()


if __name__ == "__main__":
    unittest.main()
