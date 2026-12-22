"""Exercise Pet Stare through the production routes, without photos or paid APIs."""
from pathlib import Path
import unittest

from backend import daily_native as native, petshare

if __package__:
    from . import test_daily_native as fixtures
else:
    import test_daily_native as fixtures


def evidence(species="cat"):
    points = {k: dict(x=x, y=y, confidence=.95) for k, x, y in (
        ("leftEarTop", .39, .79), ("rightEarTop", .61, .79), ("leftEye", .425, .7),
        ("rightEye", .575, .7), ("neck", .5, .49), ("nose", .5, .62))}
    return dict(status="decoded", width=800, height=800, textArea=.01, humanFaceCount=0,
                animals=[dict(species=species, confidence=.99, box=dict(x=.12, y=.1, width=.73, height=.8))],
                classification=[dict(label=species, confidence=.97)], poses=[points])


class PetShareTests(unittest.TestCase):
    setUp = fixtures.NativeTests.setUp
    start = fixtures.NativeTests.start
    advance = fixtures.NativeTests.advance
    begin = fixtures.NativeTests.begin
    send = fixtures.NativeTests.send
    submit = fixtures.NativeTests.submit
    composition = fixtures.NativeTests.composition

    def process(self, items):
        job = self.begin(petshare.ID, len(items))
        self.assertEqual(job["version"], "0.3.0")
        for item in items:
            self.assertEqual(job["next"]["action"], "petshare-evidence")
            job = self.send(job, item)
        self.assertEqual(self.advance(job)["state"], "render")
        result = self.composition()
        plan = result["plan"]
        sources = [a["sourceID"] for a in plan["assignments"]]
        self.assertEqual(len(sources), len(set(sources)))
        self.assertEqual(sources, [f["key"] for f in result["files"]])
        self.assertEqual(len(sources), plan["fallback"]["usedCount"])
        done = self.submit()
        self.assertEqual(done["state"], "completed")
        self.assertEqual(done["wall"]["template"], petshare.ID)
        self.assertEqual(done["wall"]["templateVersion"], "0.3.0")
        self.assertEqual(done["wall"]["title"], "宠物盯")
        self.assertEqual(done["wall"]["photoIDs"], sorted(sources))
        self.model.assert_not_called()
        return plan

    def test_full_pool_selected_without_replacement(self):
        plan = self.process([evidence("dog") for _ in range(11)])
        self.assertEqual(len(plan["assignments"]), 9)
        self.assertEqual(plan["mode"], "standard")
        self.assertEqual(plan["badge"], ["DOG", "CLUB"])

    def test_insufficient_preserves_original_thresholds_and_priority(self):
        items = [dict(evidence(), humanFaceCount=1), evidence(), dict(evidence(), textArea=.3),
                 dict(evidence(), poses=[]), dict(evidence(), classification=[]), evidence("dog")]
        plan = self.process(items)
        self.assertEqual(plan["mode"], "insufficient_photos")
        self.assertEqual([a["slotID"] for a in plan["assignments"]], ["p04", "p07"])
        self.assertEqual(plan["theme"], "mixed")

    def test_vision_box_crossing_image_edge_is_preserved(self):
        row = evidence()
        row["animals"][0]["box"]["x"] = -.00178
        plan = self.process([row])
        self.assertAlmostEqual(plan["assignments"][0]["box"]["x"], -.00178)

    def test_one_cat(self):
        plan = self.process([evidence()])
        self.assertEqual(plan["badge"], ["CAT", "CLUB"])
        self.assertEqual(plan["assignments"][0]["slotID"], "p04")

    def test_empty_album_no_model_or_material(self):
        plan = self.process([])
        self.assertEqual((plan["mode"], plan["theme"], plan["assignments"]), ("zero", "mixed", []))

    def test_all_rejected(self):
        plan = self.process([dict(evidence(), animals=[], classification=[], poses=[])])
        self.assertEqual(plan["mode"], "zero")
        self.assertEqual(len(plan["omittedSlots"]), 9)

    def test_failed_or_unbound_analysis_cannot_produce_an_empty_success(self):
        job = self.begin(petshare.ID, 1)
        from hashlib import sha256
        raw = self.client.get(self.url + "/source/0", headers=self.headers).content
        row = dict(evidence(), sha256=sha256(raw).hexdigest())
        for bad in (dict(row, sha256="0" * 64), dict(row, status="analysis_failed"), dict(row, width=125),
                    dict(row, poses=[dict(unknown={})]), dict(row, classification=[{"label": "cat"}])):
            self.assertEqual(self.client.post(self.url + "/result/0", json=bad, headers=self.headers).status_code, 422)
            self.assertEqual(self.advance(job)["completed_count"], 0)
        self.assertFalse(self.saved)
        self.model.assert_not_called()

    def test_native_version_and_action(self):
        _, cfg, _ = native.package(petshare.ID)
        ios = Path(__file__).resolve().parents[1] / "photo-wall-app/modules/local-photo-curation/ios"
        runner = (ios / "DailyTemplateRunner.swift").read_text()
        self.assertIn(f'"{petshare.ID}": "{cfg["version"]}"', runner)
        for label in ("petshare-evidence", "PetShareVision.analyze", "PetShareRenderer.render"):
            self.assertIn(label, runner)
