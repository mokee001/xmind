"""Synthetic RGB-only fallback checks; no native analysis is invoked."""
import hashlib
import inspect
import json
import platform
from pathlib import Path
import tempfile
import unittest

import numpy as np
from PIL import Image

import photo_fallback as fallback


def sha(path): return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def design():
    slots = [{"name": f"photo{row*2+col+1:02d}", "x": col*200, "y": row*100,
              "width": 200, "height": 100, "paintOrder": row*2+col, "rotation": 0,
              "shape": "rectangle", "role": "photo"} for row in range(5) for col in range(2)]
    return {"canvas": {"width": 400, "height": 500}, "slots": slots,
            "card": {"x": 160, "y": 210, "width": 80, "height": 110, "cornerRadius": 3,
                     "sampleColor": {"x": 163, "y": 213, "width": 74, "height": 74, "cornerRadius": 3},
                     "title_position": [163, 289], "label_position": [163, 300], "hex_position": [163, 310]}, "decorations": []}


def records(folder, count, wide=False):
    result = []; width, height = (1200, 300) if wide else (600, 300)
    y, x = np.mgrid[:height, :width]
    for index in range(count):
        pixels = np.stack((15+(x*70//width+y//5+index*3)%75, 80+(x*80//width+y//9+index*2)%80,
                           210+(x//12+y//7+index)%40), axis=2).astype(np.uint8)
        path = folder/f"source-{index}.png"; Image.fromarray(pixels).save(path); digest = sha(path)
        result.append({"image_id": f"fixture_{index}", "source_path": str(path), "render_path": str(path),
                       "original_sha256": digest, "render_sha256": digest, "oriented_size": [width, height],
                       "admission": "pass", "local_privacy": "passed", "quality_scores": {},
                       "evidence": {"status": "known", "render_sha256": digest,
                                    "coordinate_basis": "exif_oriented_normalized_top_left", "faces": [], "animals": [], "attention": []}})
    return result


def make_red(record):
    path = Path(record["source_path"])
    with Image.open(path) as image: values = np.asarray(image).copy()[..., ::-1]
    Image.fromarray(values).save(path); digest = sha(path)
    record.update(original_sha256=digest, render_sha256=digest); record["evidence"]["render_sha256"] = digest


FAST = {"analysis_long_edge": 128, "score_sample_size": 32, "crop_scales": [1], "grid_fractions": [0., .5, 1.]}


class PhotoFallbackTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="rgb-only-few-"); self.path = Path(self.temp.name).resolve()
    def tearDown(self): self.temp.cleanup()

    def test_one_through_nine_dense_full_bleed_and_rgb_current_consumption(self):
        photos = records(self.path, 9); original = {row["image_id"]: sha(row["source_path"]) for row in photos}
        self.assertNotIn("cutout_provider", inspect.signature(fallback.run_few).parameters)
        for count in range(1, 10):
            with self.subTest(count=count):
                output = self.path/f"few-{count}"
                result = fallback.run_few(photos[:count], design(), output, options=FAST)
                self.assertEqual(result["status"], "rendered", result)
                self.assertEqual(result["selected_slot_count"], count)
                self.assertEqual(result["layout"]["card"], design()["card"])
                self.assertEqual(result["coverage_excluding_card"], 1.)
                coverage = np.zeros((500, 400), dtype=np.uint8)
                for slot, row in zip(result["layout"]["slots"], result["selection"]):
                    coverage[slot["y"]:slot["y"]+slot["height"], slot["x"]:slot["x"]+slot["width"]] += 1
                    self.assertEqual(sha(output/row["processed_path"]), row["processed_sha256"])
                    self.assertLessEqual(row["extra_crop_zoom"], 1.12); self.assertEqual(row["saturation_factor"], 1.1)
                    with Image.open(output/row["processed_path"]) as image:
                        self.assertEqual(image.format, "PNG"); self.assertEqual(image.mode, "RGB")
                self.assertTrue(np.all(coverage == 1))
                self.assertEqual({row["path"] for row in result["composition"]["consumed"]}, {row["processed_path"] for row in result["selection"]})
                if count >= 5: self.assertTrue(result["same_source_reuse"]["attempted"])
        for record in photos:
            self.assertEqual(sha(record["source_path"]), original[record["image_id"]]); Path(record["source_path"]).unlink()
        recomposed = fallback.compose_current_run(self.path/"few-9")
        self.assertEqual(len(recomposed["consumed"]), 9)

    def test_five_sources_try_disjoint_local_reuse_before_dense_reflow(self):
        photos = records(self.path, 5, wide=True)
        result = fallback.run_few(photos, design(), self.path/"reuse", options=FAST)
        self.assertEqual(result["status"], "rendered", result)
        self.assertFalse(result["reflow_performed"])
        self.assertEqual(result["selected_slot_count"], 10)
        self.assertEqual(result["distinct_original_count"], 5)
        counts = {}
        for row in result["selection"]: counts[row["original_sha256"]] = counts.get(row["original_sha256"], 0)+1
        self.assertEqual(set(counts.values()), {2})
        for pair in result["same_source_reuse"]["pairs"]:
            self.assertLessEqual(pair["effective_visible_overlap_over_smaller_area"], .30)
            self.assertGreaterEqual(pair["visible_patch_mean_absolute_difference"], 8.)

    def test_known_large_pool_few_theme_and_zero_theme_have_truthful_scope(self):
        photos = records(self.path, 12)
        for row in photos[3:]: make_red(row)
        result = fallback.run_few(photos, design(), self.path/"mixed", options=FAST)
        self.assertEqual(result["status"], "rendered", result)
        self.assertEqual(result["complete_source_pool_count"], 12)
        self.assertEqual(len(result["all_candidate_ids"]), 12)
        self.assertEqual(result["theme_qualified_resource_count"], 3)
        self.assertEqual(len(result["theme_excluded"]), 9)
        self.assertEqual({row["image_id"] for row in result["selection"]}, {row["image_id"] for row in photos[:3]})
        for row in photos[:3]: make_red(row)
        empty = fallback.run_few(photos, design(), self.path/"red-only", options=FAST)
        self.assertEqual(empty["status"], "no_photos"); self.assertIsNone(empty["representative_hex"])
        self.assertEqual(empty["selection"], []); self.assertEqual(empty["composition"]["consumed"], [])
        self.assertEqual(empty["composition"]["pantone_status"], "not_applicable_no_photos")

    def test_ten_known_theme_sources_and_unknowns_never_become_few(self):
        photos = records(self.path, 12)
        result = fallback.run_few(photos, design(), self.path/"enough", options=FAST)
        self.assertEqual(result["status"], "incomplete")
        self.assertEqual(result["reason"], "few_photo_fallback_requires_known_theme_pool_below_ten")
        self.assertFalse((self.path/"enough/composition.png").exists())
        for row in photos[3:]: row["admission"] = "pending"
        pending = fallback.run_few(photos, design(), self.path/"pending", options=FAST)
        self.assertEqual(pending["status"], "incomplete")
        self.assertEqual(pending["reason"], "source_availability_unknown_or_pending")
        self.assertFalse((self.path/"pending/composition.png").exists())
        photos[0]["evidence"]["status"] = "unknown"
        unknown = fallback.run_few(photos[:1], design(), self.path/"unknown", options=FAST)
        self.assertEqual(unknown["status"], "incomplete"); self.assertFalse((self.path/"unknown/composition.png").exists())

    def test_zero_only_fixed_title_and_no_dynamic_color(self):
        doc = design(); assets = self.path/"assets"; assets.mkdir()
        Image.new("RGBA", (8, 8), (1, 2, 3, 255)).save(assets/"title.png")
        doc["asset_root"] = str(self.path); doc["card"]["title_asset"] = "assets/title.png"
        result = fallback.run_few([], doc, self.path/"zero", options=FAST)
        self.assertEqual(result["status"], "no_photos"); self.assertIsNone(result["representative_hex"])
        with Image.open(self.path/"zero/composition.png") as image:
            self.assertEqual(image.mode, "RGB"); self.assertEqual(image.getpixel((163, 289)), (1, 2, 3))
            self.assertEqual(image.getpixel((170, 220)), (255, 255, 255))
        self.assertIsNone(fallback.compose_current_run(self.path/"zero")["representative_hex"])
        with self.assertRaises(fallback.EngineError): fallback.compose_current_run(self.path/"zero", {"input_hex": "#FFFFFF", "match_code": "000 C"})

    def test_modified_processed_bytes_cannot_be_recomposed(self):
        photos = records(self.path, 1); output = self.path/"tamper"
        result = fallback.run_few(photos, design(), output, options=FAST)
        path = output/result["selection"][0]["processed_path"]; path.write_bytes(path.read_bytes()+b"changed")
        with self.assertRaises(fallback.EngineError): fallback.compose_current_run(output)

    def test_changed_current_render_before_processing_stops(self):
        photos = records(self.path, 1)
        cfg = fallback._config(FAST)
        prepared = fallback.core._prepare(photos, {key: cfg[key] for key in fallback.core.DEFAULTS})
        Path(photos[0]["render_path"]).write_bytes(b"changed")
        with self.assertRaisesRegex(fallback.EngineError, "render_changed_before_processing"):
            fallback.run_few(photos, design(), self.path/"changed-render", options=FAST, prepared=prepared)

    def test_known_theme_hidden_by_card_is_incomplete_not_a_fake_color(self):
        photos = records(self.path, 1); record = photos[0]
        pixels = np.zeros((500, 400, 3), dtype=np.uint8); pixels[:] = (230, 40, 20)
        pixels[180:320, 140:260] = (20, 90, 230)
        Image.fromarray(pixels).save(record["source_path"]); digest = sha(record["source_path"])
        record.update(original_sha256=digest, render_sha256=digest, oriented_size=[400, 500])
        record["evidence"]["render_sha256"] = digest
        doc = design(); doc["card"].update(x=100, y=100, width=200, height=300)
        output = self.path/"hidden-theme"
        result = fallback.run_few(photos, doc, output, options=FAST)
        self.assertEqual(result["theme_qualified_resource_count"], 1)
        self.assertEqual(result["status"], "incomplete")
        self.assertEqual(result["reason"], "no_theme_preserving_dense_crop")
        self.assertIsNone(result.get("representative_hex"))
        self.assertFalse((output/"composition.png").exists())
        self.assertFalse((output/"selection.json").exists())


class EmptyStateFontTests(unittest.TestCase):
    @unittest.skipUnless(platform.system() == "Darwin", "Mac system-font check")
    def test_empty_state_has_distinct_chinese_glyphs(self):
        font = fallback.core._font(30, {}, prefer_cjk=True)
        glyphs = [bytes(font.getmask(letter)) for letter in "暂无可用照片"]
        self.assertEqual(len(set(glyphs)), 6, "empty-state characters must not all be missing-glyph boxes")


if __name__ == "__main__": unittest.main(verbosity=2)
