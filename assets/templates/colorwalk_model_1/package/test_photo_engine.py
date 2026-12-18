"""Synthetic full-RGB verification; no user photos or native model requests."""
import inspect
import json
import tempfile
from pathlib import Path
import unittest

import numpy as np
from PIL import Image

import photo_engine as photo


def records(directory, count=12):
    y, x = np.mgrid[:800, :600]; result = []
    for i in range(count):
        rgb = np.stack((20+(y//8+i)%25, 70+(x//7+i)%55, 185+(x//9+y//12+i)%60), axis=2).astype(np.uint8)
        file = directory/f"source-{i}.png"; Image.fromarray(rgb).save(file); digest = photo.core._sha(file.read_bytes())
        result.append({"image_id": f"synthetic_{i}", "source_path": str(file), "render_path": str(file),
                       "original_sha256": digest, "render_sha256": digest, "oriented_size": [600, 800],
                       "admission": "pass", "local_privacy": "passed", "quality_scores": {k: None for k in photo.core.QUALITY_KEYS},
                       "evidence": {"status": "known", "render_sha256": digest,
                                    "coordinate_basis": "exif_oriented_normalized_top_left",
                                    "faces": [], "animals": [], "attention": [[0, 0, 1, 1]]}})
    return result


def layout():
    root = Path(__file__).resolve().parent
    doc = json.loads((root/"design/layout.json").read_text()); doc["asset_root"] = str(root)
    return doc


FAST = {"analysis_long_edge": 128, "crop_scales": [1], "grid_fractions": [.5]}


class PhotoEngineTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="photo-engine-"); self.path = Path(self.temp.name).resolve()
    def tearDown(self): self.temp.cleanup()

    def test_standard_ten_real_geometry_opaque_rgb_and_exact_gap(self):
        source = records(self.path); doc = layout(); output = self.path/"run"
        report = photo.run_engine(source, doc, output, options=FAST)
        self.assertEqual(report["status"], "rendered", report)
        self.assertEqual(report["selected_slot_count"], 10); self.assertEqual(report["distinct_original_count"], 10)
        self.assertEqual(len(report["all_candidate_ids"]), 12)
        self.assertEqual(report["canonical_uncovered_photo_pixels"], 593)
        self.assertFalse(report["foreground_segmentation_enabled"]); self.assertEqual(report["foreground_model_calls"], 0)
        self.assertNotIn("cutout_provider", inspect.signature(photo.run_engine).parameters)
        by_name = {row["slot"]: row for row in report["selection"]}
        ten = by_name["photo10"]
        self.assertEqual(ten["processed_size"], [669, 669]); self.assertEqual(ten["visible_fit_window"], [0, 0, 262, 669])
        self.assertLess(ten["soft_metrics"]["attention"], .95)  # It remains eligible; no old attention hard gate.
        for row in report["selection"]:
            with Image.open(output/row["processed_path"]) as tile:
                self.assertEqual(tile.mode, "RGB"); self.assertEqual(tile.getbands(), ("R", "G", "B"))
                if row["slot"] == "photo10":
                    rgb = np.asarray(tile)
                    self.assertTrue(np.all(rgb[:, 262:] == rgb[:, 261:262]))
            l, t, r, b = row["roi_source_pixels"]; left, top, right, bottom = row["visible_fit_window"]
            self.assertAlmostEqual((right-left)/(r-l), (bottom-top)/(b-t), places=9)
            self.assertLessEqual(row["extra_crop_zoom"], 1.12)
            self.assertTrue(all(v is None for v in row["raw_quality_scores"].values()))
        with Image.open(report["composition_path"]) as image:
            rgb = np.asarray(image)
            self.assertTrue(np.all(rgb[876, :593] == 255))  # Preserve Figma's 593-pixel fine gap.
        self.assertEqual(len(report["composition"]["consumed"]), 10)

    def test_compose_only_current_processed_photos_and_real_representative(self):
        source = records(self.path); output = self.path/"run"
        report = photo.run_engine(source, layout(), output, options=FAST)
        for row in source: Path(row["source_path"]).unlink()
        result = photo.compose_current_run(output, {"input_hex": report["representative_hex"], "match_code": "7683 C"})
        self.assertEqual(result["representative_hex"], report["representative_hex"])
        with Image.open(result["composition_path"]) as image: pixels = np.asarray(image)
        expected = np.array([int(report["representative_hex"][i:i+2], 16) for i in (1, 3, 5)])
        owner, _ = photo.core.make_visibility(layout()["canvas"], layout()["slots"], layout()["card"])
        self.assertTrue(np.any(np.all(pixels == expected, axis=2) & (owner >= 0)))
        file = output/report["selection"][0]["processed_path"]; file.write_bytes(file.read_bytes()+b"tamper")
        with self.assertRaisesRegex(photo.EngineError, "current_run_png_digest_mismatch"):
            photo.compose_current_run(output)

    def test_float_extents_and_all_candidates_remain_available(self):
        cfg = photo._config(None); doc = photo._layout(layout())
        candidates = [{"size": size, "analysis": Image.new("RGB", (128, 97), (20, 100, 220)),
                       "native": {"faces": [], "animals": [], "attention": []}, "quality_mean": None}
                      for size in ((1023, 779), (1179, 1456), (1168, 1752))]
        edges, _, _, complete = photo._candidate_edges(candidates, doc, cfg, "blue")
        self.assertFalse(complete); self.assertEqual(len(edges), 10)
        self.assertTrue(all(len(row) == 3 for row in edges))
        for row in edges:
            for pi, options in enumerate(row):
                for edge in options:
                    l, t, r, b = edge["roi"]
                    self.assertTrue(0 <= l < r <= candidates[pi]["size"][0])
                    self.assertTrue(0 <= t < b <= candidates[pi]["size"][1])

    def test_joint_matching_and_wrong_frame_are_not_silently_replaced(self):
        self.assertEqual(photo.core.maximum_weight_assignment([[10, 9], [9, None]]), [1, 0])
        wrong = layout(); wrong["source"]["figma_node"] = "967:6331"
        with self.assertRaisesRegex(photo.EngineError, "wrong_photo_template_design_node"):
            photo.run_engine([], wrong, self.path/"wrong", options=FAST)
        with self.assertRaisesRegex(photo.EngineError, "this_template_requires_rgb_without_segmentation"):
            photo.run_engine([], layout(), self.path/"unsupported", options={"foreground_segmentation_enabled": True})


if __name__ == "__main__": unittest.main(verbosity=2)
