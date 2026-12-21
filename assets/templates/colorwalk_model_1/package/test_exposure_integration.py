"""Source-plan to final-RGB exposure integration, using synthetic local inputs.

No native request, external model, network, or user photograph is used here.
Assertions test observable tone/identity properties rather than cloning the curve.
"""
from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import numpy as np
from PIL import Image, ImageEnhance

import photo_engine as photo


FAST = {"analysis_long_edge": 512, "score_sample_size": 32,
        "crop_scales": [1.0], "grid_fractions": [0.0, .5, 1.0]}
FACE = [.2788, .27738, .30209, .22657]  # known normalized top-left xywh fixture


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def canonical():
    root = Path(__file__).resolve().parent
    result = json.loads((root / "design/layout.json").read_text())
    result["asset_root"] = str(root)
    return result


def small_ten_slots():
    """Compact real matching/reuse path; this is a synthetic test design."""
    return {"canvas": {"width": 400, "height": 500},
            "slots": [{"name": "photo%02d" % (row * 2 + col + 1),
                       "x": col * 200, "y": row * 100, "width": 200, "height": 100,
                       "paintOrder": row * 2 + col, "rotation": 0,
                       "shape": "rectangle", "role": "photo"}
                      for row in range(5) for col in range(2)],
            "card": {"x": 160, "y": 210, "width": 80, "height": 110, "cornerRadius": 3,
                     "sampleColor": {"x": 163, "y": 213, "width": 74, "height": 74, "cornerRadius": 3},
                     "title_position": [163, 289], "label_position": [163, 300], "hex_position": [163, 310]},
            "decorations": []}


class ExposureIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="echoo-exposure-integration-")
        self.root = Path(self.temporary.name)

    def tearDown(self):
        self.temporary.cleanup()

    def record(self, index, kind="blue", wide=False):
        width, height = (1200, 300) if wide else (600, 800)
        y, x = np.mgrid[:height, :width]
        values = np.stack((15 + (x * 70 // width + y // 5 + index * 3) % 75,
                           80 + (x * 80 // width + y // 9 + index * 2) % 80,
                           210 + (x // 12 + y // 7 + index) % 40), axis=2).astype(np.uint8)
        # Neutral shadow patches provide an observable invariant under the tone
        # operation and the ordinary saturation stage.
        shadows = ((x // 64) % 5 == 0) & ((y // 64) % 4 == 0)
        values[shadows] = (25, 25, 25)
        faces = []
        if kind in {"washout", "plateau", "normal_face", "dark_face"}:
            faces = [FACE]
            l, t, w, h = FACE
            x0, y0, x1, y1 = int(l * width), int(t * height), int((l + w) * width), int((t + h) * height)
            if kind == "washout":
                # A bright but unclipped gradient has genuine tonal separation
                # that survives correction. It must remain eligible.
                gradient = np.linspace(220, 253, x1-x0).round().astype(np.uint8)
                values[y0:y1, x0:x1] = np.broadcast_to(gradient[None, :, None], (y1-y0, x1-x0, 3))
            elif kind == "plateau":
                # Unrecoverable white/gray plateau: about 72% near-white,
                # median about .97. Lower exposure cannot create missing detail.
                face = np.empty((y1-y0, x1-x0, 3), dtype=np.uint8)
                face[:] = (238, 229, 220)
                # A genuinely broad flat region survives resampling; this is
                # lost tonal information, not fine texture or a checkerboard.
                face[:, :round((x1-x0) * .72)] = (248, 248, 247)
                values[y0:y1, x0:x1] = face
            else:
                values[y0:y1, x0:x1] = (183, 144, 121) if kind == "normal_face" else (30, 29, 28)
        elif kind == "clouds":
            # Bright white scenery without a face must stay untouched.
            values[:height * 3 // 4] = (248, 248, 247)
        original = self.root / ("original-%02d.bmp" % index)
        normalized = self.root / ("normalized-%02d.png" % index)
        image = Image.fromarray(values)
        image.save(original)
        image.save(normalized)
        digest = sha(normalized)
        return {"image_id": "exposure_%02d" % index, "source_path": str(original),
                "render_path": str(normalized), "original_sha256": sha(original),
                "render_sha256": digest, "oriented_size": [width, height],
                "admission": "pass", "local_privacy": "passed", "labels": [],
                "quality_scores": {key: None for key in photo.core.QUALITY_KEYS},
                "evidence": {"status": "known", "render_sha256": digest,
                             "coordinate_basis": "exif_oriented_normalized_top_left",
                             "faces": faces, "animals": [], "attention": [[0, 0, 1, 1]]}}

    def run_and_capture_source_plans(self, records, layout, output):
        estimate = photo.core.estimate_exposure
        plans = []

        def capture(*args, **kwargs):
            result = estimate(*args, **kwargs)
            plans.append(copy.deepcopy(result))
            return result

        before = {row[key]: sha(row[key]) for row in records for key in ("source_path", "render_path")}
        with mock.patch.object(photo.core, "estimate_exposure", side_effect=capture) as estimator:
            report = photo.run_engine(records, layout, output, theme="blue", options=FAST)
        self.assertEqual(estimator.call_count, len(records), "one source plan, not one estimate per crop")
        self.assertEqual(report["status"], "rendered", report)
        expected = {row["image_id"]: plan for row, plan in zip(records, plans)}
        for row in report["selected"]:
            self.assertEqual(row["exposure_adjustment"], expected[row["image_id"]])
        for path, digest in before.items():
            self.assertEqual(sha(path), digest, "original and normalized files must stay unchanged")
        return report, expected

    def assert_real_corrected_RGB(self, report, output, record):
        corrected = [row for row in report["selected"] if row["image_id"] == record["image_id"]]
        self.assertTrue(corrected, "washed-out candidate remains eligible and is actually processed")
        bright_count = dark_count = 0
        for row in corrected:
            plan = row["exposure_adjustment"]
            self.assertTrue(plan["applied"])
            self.assertLessEqual(plan["peak_reduction_ev"], .6)
            self.assertFalse(plan["clipped_highlight_detail_restored"])
            self.assertTrue(plan["selection_eligible"], "correctable tonal separation remains eligible")
            with Image.open(record["render_path"]) as image:
                target = row.get("visible_fit_window", [0, 0, *row["processed_size"]])
                l, t, r, b = target
                uncorrected = image.convert("RGB").transform((r-l, b-t), Image.Transform.EXTENT,
                    tuple(row["roi_source_pixels"]), Image.Resampling.BICUBIC)
                # Baseline excludes exposure only; it retains the usual saturation.
                baseline = np.asarray(ImageEnhance.Color(uncorrected).enhance(row["saturation_factor"]))
            with Image.open(output / row["processed_path"]) as image:
                self.assertEqual(image.mode, "RGB")
                self.assertEqual(image.getbands(), ("R", "G", "B"))
                actual = np.asarray(image)[t:b, l:r]
            bright = baseline.min(axis=2) >= 241
            dark = (baseline.max(axis=2) <= 35) & (np.ptp(baseline, axis=2) <= 2)
            if bright.any():
                bright_count += int(bright.sum())
                self.assertLess(float(actual[bright].mean()), float(baseline[bright].mean()) - 8,
                                "the actual final PNG, not just analysis, must lower highlights")
            if dark.any():
                dark_count += int(dark.sum())
                self.assertTrue(np.array_equal(actual[dark], baseline[dark]), "neutral shadows remain exact")
        self.assertGreater(bright_count, 50)
        self.assertGreater(dark_count, 50)

    def assert_color_comes_from_current_final_pixels(self, report):
        color = np.array([int(report["representative_hex"][start:start+2], 16) for start in (1, 3, 5)])
        owner, _ = photo.core.make_visibility(report["layout"]["canvas"], report["layout"]["slots"], report["layout"]["card"])
        with Image.open(report["composition_path"]) as image:
            pixels = np.asarray(image)
        self.assertTrue(np.any(np.all(pixels[owner >= 0] == color, axis=1)))
        block = report["layout"]["card"]["sampleColor"]
        self.assertTrue(np.array_equal(pixels[block["y"] + block["height"]//2,
                                             block["x"] + block["width"]//2], color))

    def test_standard_ten_distinct_corrects_actual_processed_photo(self):
        records = [self.record(0, "washout")] + [self.record(i) for i in range(1, 10)]
        output = self.root / "standard"
        report, plans = self.run_and_capture_source_plans(records, canonical(), output)
        self.assertEqual(report["layout_kind"], "figma_967_6078_ten_rgb_photos")
        self.assertEqual(report["distinct_original_count"], 10)
        self.assertEqual(len(report["selected"]), 10)
        self.assertTrue(plans[records[0]["image_id"]]["applied"])
        self.assert_real_corrected_RGB(report, output, records[0])
        self.assert_color_comes_from_current_final_pixels(report)

    def test_few_path_keeps_one_source_plan_and_corrected_RGB(self):
        record = self.record(0, "washout")
        output = self.root / "few"
        report, plans = self.run_and_capture_source_plans([record], small_ten_slots(), output)
        self.assertEqual(report["distinct_original_count"], 1)
        self.assertTrue(plans[record["image_id"]]["applied"])
        self.assert_real_corrected_RGB(report, output, record)
        self.assert_color_comes_from_current_final_pixels(report)

    def test_local_reuse_applies_identical_source_plan_to_both_crops(self):
        records = [self.record(0, "washout", wide=True)] + [self.record(i, wide=True) for i in range(1, 5)]
        output = self.root / "reuse"
        report, plans = self.run_and_capture_source_plans(records, small_ten_slots(), output)
        self.assertEqual(report["layout_kind"], "figma_ten_slot_bounded_local_reuse", report)
        self.assertFalse(report["reflow_performed"])
        self.assertEqual(report["distinct_original_count"], 5)
        self.assertEqual(len(report["selected"]), 10)
        rows = [row for row in report["selected"] if row["image_id"] == records[0]["image_id"]]
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]["exposure_adjustment"], rows[1]["exposure_adjustment"])
        self.assertEqual(rows[0]["exposure_adjustment"], plans[records[0]["image_id"]])
        self.assert_real_corrected_RGB(report, output, records[0])
        self.assert_color_comes_from_current_final_pixels(report)

    def test_normal_dark_faces_and_cloud_scenery_stay_unchanged_through_prepare(self):
        records = [self.record(0, "normal_face"), self.record(1, "dark_face"), self.record(2, "clouds")]
        cfg = photo._config(FAST)
        photos, pending, excluded, duplicates = photo.core._prepare(records, {key: cfg[key] for key in photo.core.DEFAULTS})
        self.assertEqual((pending, excluded, duplicates), ([], [], []))
        self.assertEqual(len(photos), 3)
        for source, prepared in zip(records, photos):
            self.assertFalse(prepared["exposure_adjustment"]["applied"])
            with Image.open(source["render_path"]) as image:
                image = image.convert("RGB")
                image.thumbnail((cfg["analysis_long_edge"], cfg["analysis_long_edge"]), Image.Resampling.LANCZOS)
                baseline = ImageEnhance.Color(image).enhance(cfg["saturation_factor"])
            self.assertTrue(np.array_equal(np.asarray(prepared["analysis"]), np.asarray(baseline)))
            self.assertEqual(sha(source["source_path"]), source["original_sha256"])
            self.assertEqual(sha(source["render_path"]), source["render_sha256"])

    def assert_bad_plateau_excluded(self, report, bad):
        self.assertNotIn(bad["image_id"], {row["image_id"] for row in report["selected"]})
        self.assertNotIn(bad["image_id"], set(report["all_candidate_ids"]))
        excluded = [row for row in report["excluded"] if row["image_id"] == bad["image_id"]]
        self.assertEqual(len(excluded), 1)
        plan = excluded[0]["exposure_adjustment"]
        self.assertIs(plan["selection_eligible"], False)
        self.assertTrue(plan["exclusion_reason"])
        self.assertTrue(plan["applied"])
        self.assertFalse(plan["clipped_highlight_detail_restored"])
        self.assertEqual(sha(bad["source_path"]), bad["original_sha256"])
        self.assertEqual(sha(bad["render_path"]), bad["render_sha256"])

    def test_bad_plateau_plus_ten_good_sources_still_renders_standard_ten(self):
        bad = self.record(0, "plateau")
        good = [self.record(i) for i in range(1, 11)]
        output = self.root / "exclude-bad-standard"
        report = photo.run_engine([bad] + good, canonical(), output, theme="blue", options=FAST)
        self.assertEqual(report["status"], "rendered", report)
        self.assertEqual(report["layout_kind"], "figma_967_6078_ten_rgb_photos")
        self.assertEqual(report["distinct_original_count"], 10)
        self.assertEqual(len(report["selected"]), 10)
        self.assertEqual({row["image_id"] for row in report["selected"]}, {row["image_id"] for row in good})
        self.assert_bad_plateau_excluded(report, bad)
        self.assert_color_comes_from_current_final_pixels(report)

    def test_only_bad_plateau_is_explicit_quality_empty_not_unknown(self):
        bad = self.record(0, "plateau")
        output = self.root / "only-bad"
        report = photo.run_engine([bad], canonical(), output, theme="blue", options=FAST)
        self.assertEqual(report["status"], "no_photos", report)
        self.assertEqual(report["pending"], [])
        self.assertEqual(report["selected"], [])
        self.assertIsNone(report["representative_hex"])
        self.assertEqual(report["composition"]["consumed"], [])
        self.assertTrue((output / "composition.png").is_file())
        self.assert_bad_plateau_excluded(report, bad)

    def test_quality_exclusion_can_leave_few_but_never_reuses_bad_source(self):
        bad = self.record(0, "plateau")
        good = [self.record(i) for i in range(1, 5)]
        output = self.root / "quality-few"
        report = photo.run_engine([bad] + good, small_ten_slots(), output, theme="blue", options=FAST)
        self.assertEqual(report["status"], "rendered", report)
        self.assertEqual(report["layout_kind"], "independent_experimental_dense_mosaic")
        self.assertTrue(report["reflow_performed"])
        self.assertEqual(report["distinct_original_count"], 4)
        self.assertEqual({row["image_id"] for row in report["selected"]}, {row["image_id"] for row in good})
        self.assertEqual(len(report["composition"]["consumed"]), 4)
        self.assert_bad_plateau_excluded(report, bad)

    def test_unknown_native_evidence_remains_pending_with_bad_quality_source(self):
        bad = self.record(0, "plateau")
        for name, change in (("unknown", lambda row: row["evidence"].update(status="unknown")),
                             ("missing", lambda row: row.pop("evidence"))):
            with self.subTest(case=name):
                unknown = copy.deepcopy(self.record(1))
                change(unknown)
                output = self.root / ("quality-and-" + name)
                report = photo.run_engine([bad, unknown], small_ten_slots(), output, theme="blue", options=FAST)
                self.assertEqual(report["status"], "incomplete", report)
                self.assertEqual(report["selected"], [])
                self.assertTrue(report["pending"])
                self.assertFalse((output / "composition.png").exists())
                self.assertFalse((output / "selection.json").exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
