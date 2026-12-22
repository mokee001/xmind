"""Christmas native job contract, isolated from paid APIs and private photo data."""
from hashlib import sha256
from pathlib import Path
import unittest

from backend import christmas as x, daily_native as native

if __package__:
    from . import test_daily_native as fixtures
else:
    import test_daily_native as fixtures


def fact(i, family="object", clean=True):
    fits = {}
    for key, role in x.ROLES.items():
        match = "clear_scene" if clean else "relaxed_scene"
        fits[key] = dict(score=(1000000 if clean and key == "image_bg" else 0) + i,
                         match=match if key == "image_bg" else role)
    return dict(status="eligible", family=family, signature=sha256(str(i).encode()).hexdigest(),
                hasSubject=not clean, fits=fits)


class ChristmasTests(unittest.TestCase):
    setUp = fixtures.NativeTests.setUp
    begin = fixtures.NativeTests.begin
    start = fixtures.NativeTests.start
    advance = fixtures.NativeTests.advance
    send = fixtures.NativeTests.send
    submit = fixtures.NativeTests.submit
    composition = fixtures.NativeTests.composition

    def scan(self, items):
        job = self.begin(x.ID, len(items))
        self.assertEqual(job["version"], "1.0.0")
        for row in items:
            self.assertEqual(job["next"]["action"], "christmas-evidence")
            job = self.send(job, row)
        return self.advance(job)

    def finish(self, job, n):
        while job.get("next"):
            step = job["next"]
            self.assertEqual(step["action"], "christmas-process")
            self.assertEqual(step["spec"]["slot"], step["slot"])
            self.assertNotIn("nickname", step["spec"])
            result = dict(status="processed", before=.41, processedSHA256=sha256(step["id"].encode()).hexdigest())
            job = self.advance(self.send(job, result))
        self.assertEqual(job["state"], "render")
        record = self.composition()
        self.assertEqual(len(record["files"]), 4+n)
        self.assertEqual(record["plan"]["status"], "standard" if n==9 else "partial" if n else "empty")
        slots = record["plan"]["slots"]
        self.assertEqual(len(slots), n)
        self.assertEqual("image_bg" in slots, n==9)
        self.assertEqual(len({v["candidate_id"] for v in slots.values()}), n)
        self.assertEqual(len({v["processedSHA256"] for v in slots.values()}), n)
        wall = self.submit()["wall"]
        self.assertEqual((wall["template"], wall["templateVersion"], wall["title"]), (x.ID, "1.0.0", "圣诞限定"))
        self.assertEqual(wall["photoIDs"], sorted(v["candidate_id"] for v in slots.values()))
        self.model.assert_not_called()
        return slots

    def test_full_pool(self):
        self.finish(self.scan([fact(i) for i in range(11)]), 9)

    def test_empty(self):
        self.finish(self.scan([]), 0)

    def test_quality_privacy_and_pixel_duplicates(self):
        job = self.scan([dict(status="insufficient_resolution"), dict(status="risk_or_text", signature="a"*64),
                         dict(fact(3), signature="a"*64), fact(4), fact(4), fact(5), fact(6)])
        self.assertEqual(set(self.finish(job, 3)), {"image_03", "image_05", "image_02"})

    def test_failed_processing_drops_background_when_only_eight_remain(self):
        job = self.scan([fact(i) for i in range(9)])
        self.assertEqual(job["next"]["slot"], "image_bg")
        self.finish(self.advance(self.send(job, dict(status="processing_review_failed"))), 8)

    def test_background_subject_triggers_new_assignment(self):
        job = self.scan([fact(i) for i in range(10)])
        previous = job["next"]["photo_id"]
        job = self.advance(self.send(job, dict(status="reassign", fits=fact(1, clean=False)["fits"])))
        self.assertNotEqual(previous, job["next"]["photo_id"])
        self.finish(job, 9)

    def test_malformed_evidence_cannot_become_empty_success(self):
        job = self.begin(x.ID, 1)
        raw = self.client.get(self.url+"/source/0", headers=self.headers).content
        for data in (dict(status="failure"), dict(fact(1), fits={}), dict(fact(1), hasSubject=1)):
            data["sha256"] = sha256(raw).hexdigest()
            self.assertEqual(self.client.post(self.url+"/result/0", json=data, headers=self.headers).status_code, 422)

    def test_priority_determinism_and_diversity(self):
        pool = [dict(fact(i), id=str(i)) for i in range(10)]
        pool[0]["family"] = "people"
        result = x.assign(pool)
        self.assertIn("0", result.values())
        self.assertEqual(x.assign(pool[::-1]), result)
        for n in range(9):
            self.assertEqual(set(x.assign(pool[:n])), set(sorted(x.PRIORITY, key=x.PRIORITY.get, reverse=True)[:n]))

    def test_local_profile_and_approved_layout(self):
        self.assertEqual(native.package(x.ID)[1]["version"], x.VERSION)
        root = Path(__file__).resolve().parents[1]
        runner = (root / "photo-wall-app/modules/local-photo-curation/ios/DailyTemplateRunner.swift").read_text()
        for part in ('"christmas_model_1": "1.0.0"', 'removeValue(forKey: "christmasNickname")',
                     'removeValue(forKey: "png")', "ChristmasTemplate.process", "ChristmasTemplate.render"):
            self.assertIn(part, runner)
