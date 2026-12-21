"""Behavioral tests for conservative exposure correction, without model calls."""
from __future__ import annotations

import copy
import json
import unittest

import numpy as np
from PIL import Image

from exposure import DEFAULT_OPTIONS, apply_exposure, estimate_exposure, resolve_options


FACE = [.30, .15, .80, .75]


def portrait(washed=True):
    values = np.empty((160, 160, 3), dtype=np.uint8)
    values[:] = (65, 125, 160)
    values[:12, :12] = (25, 20, 15)
    if washed:
        for x in range(48, 128):
            level = 245+(x % 6)
            values[24:120, x] = (min(253, level+2), level, level-2)
        # Existing subtle features remain data, not a generated reconstruction.
        values[55:59, 65:80] = (204, 188, 181)
        values[55:59, 96:111] = (204, 188, 181)
        values[96:100, 75:103] = (222, 196, 190)
    else:
        values[24:120, 48:128] = (213, 170, 147)
    return Image.fromarray(values)


def gradient_portrait():
    """A bright face that still has a genuine, broad highlight gradient."""
    values = np.asarray(portrait(False)).copy()
    for x in range(48, 128):
        level = round(220+(x-48)*33/79)
        values[24:120, x] = (level, level, level)
    return Image.fromarray(values)


def plateau_portrait():
    """Sub-255 white plateau, not merely a bright but detailed face."""
    values = np.asarray(portrait(False)).copy()
    values[24:120, 48:128] = (248, 248, 248)
    values[24:51, 48:128] = (218, 188, 175)
    return Image.fromarray(values)


def linear_rgb(values):
    rgb = np.asarray(values, dtype=np.float64)/255
    return np.where(rgb <= .04045, rgb/12.92, ((rgb+.055)/1.055)**2.4)


class ExposureBehaviorTests(unittest.TestCase):
    def test_normal_portrait_is_byte_identical(self):
        image = portrait(False)
        plan = estimate_exposure(image, [FACE], [{"identifier": "people", "confidence": .99}])
        self.assertFalse(plan["applied"])
        self.assertTrue(plan["selection_eligible"])
        self.assertIsNone(plan["exclusion_reason"])
        self.assertEqual(plan["quality_penalty"], 0)
        self.assertEqual(apply_exposure(image, plan).tobytes(), image.tobytes())
        self.assertEqual(apply_exposure(image, None).tobytes(), image.tobytes())

    def test_white_scenery_without_face_is_not_darkened(self):
        values = np.empty((120, 160, 3), dtype=np.uint8)
        values[:] = (250, 250, 250)
        values[-12:] = (70, 100, 150)
        image = Image.fromarray(values)
        for category in ("snow", "cloud", "white_wall"):
            with self.subTest(category=category):
                plan = estimate_exposure(image, [], [{"identifier": category, "confidence": .99}])
                self.assertFalse(plan["applied"])
                self.assertTrue(plan["selection_eligible"])
                self.assertEqual(apply_exposure(image, plan).tobytes(), image.tobytes())

    def test_dark_subject_with_bright_background_is_not_darkened(self):
        values = np.full((160, 160, 3), 250, dtype=np.uint8)
        values[24:120, 48:128] = (100, 65, 45)
        image = Image.fromarray(values)
        plan = estimate_exposure(image, [FACE], [])
        self.assertFalse(plan["applied"])
        self.assertTrue(plan["selection_eligible"])
        self.assertEqual(apply_exposure(image, plan).tobytes(), image.tobytes())

    def test_washed_face_improves_while_shadows_and_blue_hue_remain(self):
        image = portrait(True)
        plan = estimate_exposure(image, [FACE], [])
        corrected = apply_exposure(image, plan)
        self.assertTrue(plan["applied"])
        self.assertEqual(corrected.mode, "RGB")
        self.assertEqual(corrected.size, image.size)
        face = plan["face_assessments"][0]
        self.assertLess(face["after"]["luma_q50"], face["luma_q50"]-.06)
        self.assertTrue(np.array_equal(np.asarray(corrected)[:12, :12], np.asarray(image)[:12, :12]))
        before_hue = np.asarray(image.convert("HSV"))[130, 140, 0]
        after_hue = np.asarray(corrected.convert("HSV"))[130, 140, 0]
        circular = min(abs(int(before_hue)-int(after_hue)), 255-abs(int(before_hue)-int(after_hue)))
        self.assertLessEqual(circular*360/255, 3)
        self.assertTrue(plan["possible_existing_highlight_detail_loss"])
        # This synthetic face has retained variation; brightness is not a ban.
        self.assertTrue(plan["selection_eligible"])
        self.assertGreater(plan["quality_penalty"], 0)
        self.assertLessEqual(plan["quality_penalty"], .12)
        json.dumps(plan, allow_nan=False)

    def test_pixel_exposure_cap_including_8bit_rounding(self):
        plan = estimate_exposure(portrait(True), [FACE])
        ramp = np.arange(256, dtype=np.uint8)
        image = Image.fromarray(np.repeat(ramp[None, :, None], 3, axis=2))
        corrected = apply_exposure(image, plan)
        before, after = linear_rgb(image), linear_rgb(corrected)
        nonzero = before > 0
        reductions = -np.log2(after[nonzero]/before[nonzero])
        self.assertLessEqual(float(reductions.max()), .60001)
        self.assertGreaterEqual(float(reductions.min()), -1e-6)
        self.assertTrue(np.array_equal(np.asarray(corrected)[0, :46], np.asarray(image)[0, :46]))
        # Existing highlight differences remain ordered; no reversals/solarizing.
        self.assertTrue(np.all(np.diff(np.asarray(corrected, dtype=int)[0, :, 0]) >= 0))

    def test_clipped_flat_face_does_not_gain_fabricated_detail(self):
        values = np.full((160, 160, 3), 80, dtype=np.uint8)
        values[24:120, 48:128] = 255
        image = Image.fromarray(values)
        plan = estimate_exposure(image, [FACE])
        corrected = apply_exposure(image, plan)
        self.assertTrue(plan["applied"])
        self.assertTrue(plan["possible_existing_highlight_detail_loss"])
        self.assertFalse(plan["selection_eligible"])
        self.assertEqual(plan["exclusion_reason"], "unrecoverable_face_highlights")
        self.assertFalse(plan["clipped_highlight_detail_restored"])
        self.assertEqual(len(np.unique(np.asarray(corrected)[30:110, 55:120].reshape(-1, 3), axis=0)), 1)

    def test_same_source_plan_has_identical_result_for_reused_crops(self):
        image = gradient_portrait()
        plan = estimate_exposure(image, [FACE])
        self.assertTrue(plan["selection_eligible"])
        corrected = apply_exposure(image, plan)
        # No per-crop re-estimation: a source pixel keeps its tone across slots.
        for box in [(0, 0, 90, 110), (50, 50, 160, 160), (40, 10, 130, 130)]:
            self.assertEqual(apply_exposure(image.crop(box), plan).tobytes(), corrected.crop(box).tobytes())

    def test_controls_and_plan_validation(self):
        image = portrait(True)
        options = copy.deepcopy(DEFAULT_OPTIONS)
        options["enabled"] = False
        original_options = copy.deepcopy(options)
        plan = estimate_exposure(image, [FACE], options=options)
        self.assertFalse(plan["applied"])
        self.assertEqual(options, original_options)
        self.assertEqual(apply_exposure(image, plan).tobytes(), image.tobytes())
        zero = estimate_exposure(image, [FACE], options={"max_reduction_ev": 0})
        self.assertFalse(zero["applied"])
        self.assertEqual(zero["reason"], "exposure_reduction_limit_zero")
        self.assertEqual(apply_exposure(image, zero).tobytes(), image.tobytes())
        with self.assertRaises(ValueError): resolve_options({"max_reduction_ev": .61})
        with self.assertRaises(ValueError): resolve_options({"arbitrary_option": 1})
        with self.assertRaises(ValueError): estimate_exposure(image, [[.8, .2, .1, .9]])
        with self.assertRaises(ValueError): apply_exposure(image.convert("RGBA"), None)
        with self.assertRaises(ValueError): apply_exposure(image, {"algorithm": "unknown"})

    def test_retained_highlight_gradient_remains_eligible_and_is_adjusted(self):
        image = gradient_portrait()
        plan = estimate_exposure(image, [FACE])
        self.assertTrue(plan["applied"])
        self.assertTrue(plan["selection_eligible"])
        self.assertIsNone(plan["exclusion_reason"])
        face = plan["face_assessments"][0]
        self.assertGreater(face["luma_q90"]-face["luma_q50"], .025)
        self.assertLess(face["after"]["luma_q50"], face["luma_q50"]-.04)
        self.assertFalse(face["highlight_detail_review"]["selection_excluded"])
        self.assertNotEqual(apply_exposure(image, plan).tobytes(), image.tobytes())

    def test_low_detail_sub255_plateau_is_excluded_with_or_without_tone(self):
        image = plateau_portrait()
        for options in (None, {"enabled": False}, {"max_reduction_ev": 0}):
            with self.subTest(options=options):
                plan = estimate_exposure(image, [FACE], options=options)
                self.assertFalse(plan["selection_eligible"])
                self.assertEqual(plan["exclusion_reason"], "unrecoverable_face_highlights")
                face = plan["face_assessments"][0]
                self.assertEqual(face["two_channel_hard_clip_fraction"], 0)
                review = face["highlight_detail_review"]
                self.assertTrue(review["preexisting_highlight_loss_evidence"])
                self.assertGreaterEqual(review["residual_low_detail_highlight_plateau_fraction"], .40)
                self.assertLessEqual(review["upper_half_luma_span_q90_minus_q50"], .025)
                self.assertTrue(plan["selection_quality_review"]["independent_of_tone_enabled"])
                json.dumps(plan, allow_nan=False)

    def test_quality_gate_is_fixed_and_cannot_be_disabled_by_tone_options(self):
        with self.assertRaises(ValueError):
            resolve_options({"reject_unrecoverable_faces": False})
        plan = estimate_exposure(plateau_portrait(), [FACE], options={"enabled": False})
        self.assertFalse(plan["applied"])
        self.assertFalse(plan["selection_eligible"])
        self.assertEqual(apply_exposure(plateau_portrait(), plan).tobytes(), plateau_portrait().tobytes())

    def test_small_bright_background_face_does_not_reject_whole_photo(self):
        values = np.empty((512, 512, 3), dtype=np.uint8)
        values[:] = (65, 125, 160)
        box = [.05, .05, .09, .13]  # 0.32% of the photograph, but enough sampled pixels.
        values[25:67, 25:47] = (248, 248, 248)
        plan = estimate_exposure(Image.fromarray(values), [box])
        self.assertTrue(plan["selection_eligible"])
        self.assertIsNone(plan["exclusion_reason"])
        review = plan["face_assessments"][0]["highlight_detail_review"]
        self.assertTrue(review["preexisting_highlight_loss_evidence"])
        self.assertFalse(review["significant_face_for_selection_gate"])
        self.assertFalse(review["selection_excluded"])


if __name__ == "__main__":
    unittest.main()
