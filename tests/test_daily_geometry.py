"""Offline contract tests for the geometry encodings returned for 6767."""

from copy import deepcopy
import unittest

from PIL import Image

from backend import daily_abstract as abstract


POINTS = [[100, 100], [250, 100], [500, 100], [900, 100], [900, 250], [900, 500],
          [900, 900], [500, 900], [250, 900], [100, 900], [100, 500], [100, 250]]
UNIT = [[x / 1000, y / 1000] for x, y in POINTS]


def refined(points, kind="object"):
    return abstract.validate_refinement(
        {"kind": kind, "usable": True, "box": [100, 100, 900, 900], "polygon": points}, kind)


class DailyGeometryTests(unittest.TestCase):
    def test_box_scales_as_one_unit_without_changing_source(self):
        self.assertEqual(abstract.box([0, 0, 1, 1]), [0, 0, 1, 1])
        self.assertEqual(abstract.box([0, 1, 650, 1000]), [0, .001, .65, 1])
        self.assertEqual(abstract.box([0.0, .12, .55, 1]), [0, .12, .55, 1])
        raw = {"admission": "pass", "regions": [
            {"kind": "scene", "box": [0, 35, 600, 998]},
            {"kind": "food", "box": [.2, .3, .8, .9]},
        ]}
        before = deepcopy(raw)
        result = abstract.validate_analysis(raw)
        self.assertEqual([r["box"] for r in result["regions"]],
                         [[0, .035, .6, .998], [.2, .3, .8, .9]])
        self.assertEqual(raw, before)

    def test_bad_target_does_not_discard_other_regions(self):
        for bad in (None, [], "bad", [0, 1, 2], [1, 0, 1, 1], [.9, 0, .2, 1],
                    [0, 0, 1001, 1000], [0, 0, 1.2, 1], [0, .4, 500, 1000],
                    [False, 0, 1, 1], [0, -1, 500, 700], [0, 0, float("nan"), 1],
                    [0, 0, 1, float("inf")], [0, 0, 1, 10**310]):
            with self.subTest(bad=bad):
                with self.assertRaisesRegex(abstract.InvalidGeometry, "invalid_region"):
                    abstract.box(bad)
                result = abstract.validate_analysis({"admission": "pass", "regions": [
                    {"kind": "plant", "box": bad}, {"kind": "scene", "box": [0, 0, 1, 1]}]})
                self.assertEqual([r["kind"] for r in result["regions"]], ["scene"])
                self.assertEqual(result["invalid_geometry_count"], 1)

    def test_admission_cannot_be_inferred_from_coordinates(self):
        for status in ("unknown", "exclude"):
            result = abstract.validate_analysis({"admission": status, "regions": [
                {"kind": "scene", "box": [0, 0, 900, 900]}, {"kind": "head", "box": None}]})
            self.assertEqual(result["admission"], status)
            self.assertEqual(result["invalid_geometry_count"], 1)
        rejected = abstract.validate_analysis({"admission": "pass", "regions": [{"kind": "head"}]})
        self.assertEqual(rejected["regions"], [])
        self.assertEqual(rejected["invalid_geometry_count"], 1)
        for invalid in (None, {"regions": []}, {"admission": "pass"},
                        {"admission": "pass", "regions": [], "clarity": True},
                        {"admission": "pass", "regions": [{"kind": ["head"]}]},
                        {"admission": "pass", "regions": [{"kind": "head", "box": [0, 0, 1, 1],
                                                           "complete": 1}]}):
            with self.assertRaises(ValueError) as error:
                abstract.validate_analysis(invalid)
            self.assertNotIsInstance(error.exception, abstract.InvalidGeometry)

    def test_equivalent_contour_encodings_produce_the_same_mask(self):
        expected = None
        for polygon in (UNIT, POINTS, [x for pair in UNIT for x in pair],
                        {"points": [x for pair in POINTS for x in pair]},
                        [{"x": x, "y": y} for x, y in POINTS],
                        {"points": [{"x": x, "y": y} for x, y in UNIT]}):
            with self.subTest(polygon=polygon):
                before = deepcopy(polygon)
                result = refined(polygon)
                self.assertEqual(result["box"], [.1, .1, .9, .9])
                self.assertEqual(result["polygon"], UNIT)
                self.assertEqual(before, polygon)
                mask = abstract.refine_mask(Image.new("RGBA", (100, 100), "white"), result, "1")
                self.assertEqual(mask.getchannel("A").getbbox(), (10, 10, 91, 91))
                if expected is None:
                    expected = mask.tobytes()
                self.assertEqual(mask.tobytes(), expected)

    def test_malformed_contours_are_not_repaired_or_trusted(self):
        for invalid in (None, {}, [], POINTS[:-1], POINTS * 3, [100] * 25, [[0, 0]] * 12,
                        [{"x": .2}] + UNIT[1:], [[0, .1]] + POINTS[1:],
                        [[True, 0]] + UNIT[1:], [[1001, 1]] + POINTS[1:],
                        [[0, float("nan")]] + UNIT[1:], [[1, 2, 3]] + POINTS[1:]):
            with self.subTest(invalid=invalid):
                with self.assertRaisesRegex(abstract.InvalidGeometry, "invalid_contour"):
                    refined(invalid)
        for kind in ("cloth", "food", "scene"):
            self.assertEqual(refined([], kind)["polygon"], [])

    def test_missing_or_mismatched_refinement_is_not_a_geometry_error(self):
        for invalid in (None, {}, {"kind": "head", "usable": 1},
                        {"kind": "plant", "usable": True, "box": [0, 0, 1, 1], "polygon": UNIT}):
            with self.assertRaises(ValueError) as error:
                abstract.validate_refinement(invalid, "head")
            self.assertNotIsInstance(error.exception, abstract.InvalidGeometry)
        self.assertFalse(abstract.validate_refinement({"kind": "head", "usable": False}, "head")["usable"])


if __name__ == "__main__":
    unittest.main()
