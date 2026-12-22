"""Offline Daily Life 0.5.15 replay without personal photos or model calls."""
from copy import deepcopy
from hashlib import sha256
import json
import random
import unittest

from backend.dailylife import select


def fixture(count):
    # Synthetic, non-identifying signatures. Real photo checks run separately.
    ids = [sha256(f"daily-{i}".encode()).hexdigest() for i in range(count)]
    rng = random.Random(3515)
    rows, signatures = [], []
    for source in ids:
        fields = dict(id=source, path=source, sha256=source, oriented_width=1200, oriented_height=1200)
        rows.append(dict(fields, status="analyzed", source_sha256_verified=True, source_unchanged=True,
                         main_subject_requests_complete=True, protection_requests_complete=True,
                         life_photo_admission=dict(decision=True, status="accepted_local_proxy"),
                         person_is_primary=False, primary_frontal_face_detected=False, protected_regions=[],
                         scene_labels=["landscape"], scene_analysis_status="analyzed",
                         subject_focus=dict(status="not_applicable", regions=[], animal_head_required=False,
                                            animal_head_status="not_applicable"),
                         sharpness={"normalized": .8}, portrait_quality={"clear_person": None},
                         subject_composition={"single_person_candidate": None, "group_candidate": None}))
        signature = dict(phash63=f"{rng.getrandbits(63):063b}", dhash64=f"{rng.getrandbits(64):064b}",
                         rgb64_sha256=source, gray64=[rng.randrange(256) for _ in range(4096)])
        signatures.append(dict(fields, source_sha256=source, status="complete", raw_width=1200, raw_height=1200,
                               preview_width=512, preview_height=512, exif_orientation=1, signature=signature))
    native = dict(schema="echoo-native-analysis-v0.5", analyzer_version="0.5.15", photos=rows)
    similarity = dict(schema="echoo-visual-similarity-signatures-v1", status="complete", source_count=count,
                      method="imageio-whole-image-phash63-dhash64-gray64-v1", failed_count=0,
                      model_api_calls=0, vision_requests=0, identity_features=False, photos=signatures)
    return dict(native=native, similarity=similarity), ids


class DailyLifeTests(unittest.TestCase):
    def test_empty_partial_and_full(self):
        for count in range(5):
            with self.subTest(count=count):
                data, ids = fixture(count)
                render, used, history, summary = select(data, ids, 101, {})
                self.assertEqual(render["input_status"], "ready" if count else "empty")
                self.assertEqual(set(used), set(ids))
                self.assertEqual(len(render["slots"]), count)
                self.assertEqual([render["slots"][key]["path"] for key in render["show_slots"]], used)
                for item in render["slots"].values():
                    self.assertEqual(item["source_sha256"], item["path"])
                    self.assertEqual(len(item["crop_rect_source_pixels"]), 4)
                    self.assertEqual(len(item["crop_center"]), 2)
                self.assertEqual(summary["selected_count"], count)
                self.assertTrue(summary["decision_ready"])
                self.assertFalse(any(key in json.dumps(summary) for key in ids))
                self.assertEqual(bool(history), bool(count))

    def test_rotation_only_from_committed_history(self):
        data, ids = fixture(8)
        original = deepcopy(data)
        first = select(data, ids, 255, {})
        self.assertEqual(first, select(data, ids, 255, {}))
        self.assertEqual(data, original)
        saved = deepcopy(first[2])
        second = select(data, ids, 255, saved)
        self.assertFalse(set(first[1]) & set(second[1]))
        self.assertEqual(saved, first[2])
        self.assertEqual(second[2]["usage"]["counts"], dict.fromkeys(ids, 1))
        third = select(data, ids, 255, second[2])
        self.assertEqual(third[2]["rotation"]["cycle_id"], 2)
        self.assertEqual(third[2]["usage"]["generation_count"], 3)

    def test_rejected_or_unknown_never_promoted(self):
        data, ids = fixture(2)
        data["native"]["photos"][0]["life_photo_admission"] = dict(status="unknown", decision=None)
        data["native"]["photos"][0]["status"] = "partial"
        data["native"]["photos"][1]["life_photo_admission"] = dict(status="rejected_nonlife_proxy", decision=False)
        data["native"]["photos"][1]["status"] = "rejected_nonlife_proxy"
        data["similarity"].update(photos=[], source_count=0)
        plan, used, history, summary = select(data, ids, 1, {})
        self.assertEqual((used, history), ([], {}))
        self.assertEqual(plan["input_status"], "provisional")
        self.assertFalse(summary["decision_ready"])
        self.assertEqual((summary["pending_count"], summary["rejected_count"]), (1, 1))

    def test_visual_alias_and_technical_rejection(self):
        data, ids = fixture(3)
        a, b, _ = data["similarity"]["photos"]
        b["signature"] = deepcopy(a["signature"])
        data["native"]["photos"][2]["sharpness"] = {"normalized": .001}
        _, used, _, summary = select(data, ids, 9, {})
        self.assertEqual(len(used), 1)
        self.assertNotIn(ids[2], used)
        self.assertEqual((summary["visual_group_count"], summary["rejected_count"]), (1, 1))

    def test_unknown_person_and_animal_evidence_stays_pending(self):
        data, ids = fixture(2)
        one, two = data["native"]["photos"]
        one.update(person_is_primary=None, primary_frontal_face_detected=None)
        two["subject_focus"].update(animal_head_required=True, animal_head_status="unknown", status="unknown")
        _, used, _, summary = select(data, ids, 78, {})
        self.assertFalse(used)
        self.assertEqual(summary["pending_count"], 2)

    def test_bad_inputs_are_errors_not_backgrounds(self):
        data, ids = fixture(2)
        for mutate in (
            lambda d: d["native"]["photos"].pop(),
            lambda d: d["native"]["photos"][0].update(status="error"),
            lambda d: d["native"]["photos"][0].update(path="/untrusted/path"),
            lambda d: d["native"]["photos"][0].update(source_unchanged=False),
            lambda d: d["native"]["photos"][0].update(scene_presentation_admission={"decision": True}),
            lambda d: d["similarity"]["photos"].pop(),
            lambda d: d["similarity"]["photos"][0]["signature"].update(gray64=[-1] * 4096),
            lambda d: d["similarity"]["photos"][0].update(source_sha256=ids[-1]),
            lambda d: d["similarity"].update(status="error"),
        ):
            bad = deepcopy(data)
            mutate(bad)
            with self.assertRaises(ValueError):
                select(bad, ids, 3, {})
        with self.assertRaises(ValueError):
            select(data, ids, 3, {"usage": {}, "rotation": {}})
        with self.assertRaises(ValueError):
            select(data, [ids[0], ids[0]], 3, {})


if __name__ == "__main__":
    unittest.main()
