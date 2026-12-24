"""Native album themes share authorization but keep independent selection contracts."""
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import unittest
from unittest.mock import patch

from PIL import Image
import test_daily_templates as contract
from test_daily_life_solver import fixture
from backend import daily_album as album
from backend.daily_template_routes import ROUTE

IOS = Path(__file__).resolve().parents[1] / "photo-wall-app/modules/local-photo-curation/ios"


class AlbumTests(unittest.TestCase):
    setUp = contract.DailyTemplateTests.setUp
    start = contract.DailyTemplateTests.start
    advance = contract.DailyTemplateTests.advance

    def seed(self, count=1):
        for index in range(count):
            path = self.root / f"input-{index}.jpg"
            Image.new("RGB", (32, 32), (index * 25, 10, 14)).save(path)
            key = sha256(path.read_bytes()).hexdigest()
            self.pool.append(dict(path=str(path), sha256=key, quality=1))
        return [p["sha256"] for p in self.pool]

    def post(self, job, endpoint, code=200, **kwargs):
        result = self.client.post(f"{ROUTE}/{job['job_id']}/{endpoint}", headers=self.headers, **kwargs)
        self.assertEqual(result.status_code, code, result.text[:220])
        return result.json()

    def png(self, alpha=255):
        buffer = BytesIO()
        image = Image.new("RGBA", (1800, 2400), (240, 240, 240, alpha))
        image.paste((180, 0, 0, 255), (0, 0, 1800, 48))
        image.save(buffer, "PNG")
        return buffer.getvalue()

    def test_manifest_matches_ios_resources(self):
        for name in album.IDS:
            self.assertTrue(album.ready(name))
            for filename, expected in album.manifest(name).items():
                if filename.endswith(".png"):
                    filename += ".bin"
                self.assertEqual(sha256((IOS / "Resources" / (name + "--" + filename)).read_bytes()).hexdigest(), expected)
        self.assertIn("DailyAlbumRunner.generate", (IOS / "DailyTemplateRunner.swift").read_text())

    def test_scope_version_integrity_and_ownership(self):
        key, ignored = self.seed(2)
        self.pool[1]["quality"] = 0
        client, ref = "photos-opaque-test-12345", "a"*64
        self.gateway.selection.directory = lambda scope: self.root
        self.gateway.selection.read = lambda *args: dict(scope="owner-all",
            photos={key: {"creationTime": 1}}, source_refs={
                client: {ref: dict(sha256=key, version=12), "b"*64: dict(sha256=ignored, version=13)},
                "another-install": {"c"*64: dict(sha256=key, version=5)}})
        job = self.start(album.TRAVEL, album_source_client=client)
        self.assertEqual(job["album"]["sources"], [{"id": key, "keys": [dict(key=ref, version=12)]}])
        self.assertNotIn(str(self.root), json.dumps(job))
        self.assertEqual(self.advance(job)["state"], "album")
        route = f"{ROUTE}/{job['job_id']}/album-source/"
        self.assertEqual(self.client.get(route+ignored, headers=self.headers).status_code, 404)
        self.assertEqual(self.client.get(route+key, headers={"X-Account-Token": "other"}).status_code, 404)
        self.assertEqual(self.client.get(route+key, headers=self.headers).content, Path(self.pool[0]["path"]).read_bytes())
        Path(self.pool[0]["path"]).write_bytes(b"changed")
        self.assertEqual(self.client.get(route+key, headers=self.headers).status_code, 422)

    def test_travel_order_retry_and_artwork(self):
        keys = self.seed(3)
        job = self.start(album.TRAVEL)
        payload = dict(mapping=dict(zip(keys, keys)), originals=0, ids=keys, report={
            "candidateCount": 3, "eligibleCount": 3, "excludedCount": 0, "processingFailures": 0,
            "selectedCount": 3, "visionRequests": 12, "titleTier": "generic_fallback", "status": "fallback",
            "slots": [1, 2, 8], "hiddenSlots": album.HIDE[:7]})
        self.post(job, "artwork", 409, content=b"too early")
        self.post(job, "album-plan", 422, json=dict(payload, ids=keys[:2]))
        self.post(job, "album-plan", 422, json=dict(payload, ids=["a"*64, *keys[1:]]))
        self.post(job, "album-plan", 422, json=dict(payload, mapping={}))
        plan = self.post(job, "album-plan", json=payload)
        self.assertEqual(plan["slots"], [1, 2, 8])
        self.assertEqual(plan, self.post(job, "album-plan", json=payload))
        self.post(job, "album-plan", 409, json=dict(payload, ids=keys[::-1]))
        self.post(job, "artwork", 422, content=self.png(254))
        final = self.post(job, "artwork", content=self.png())
        self.assertEqual(final, self.start(album.TRAVEL))
        self.assertEqual(final["wall"]["photoIDs"], sorted(keys))

    def test_go_frozen_handoff_matches_native_assets(self):
        reference = IOS.parents[3] / "templates/go_model_1/reference"
        if not reference.is_dir():
            reference = IOS.parents[4] / "templates/go_model_1/reference"
        verification = json.loads((reference / "交付校验.json").read_bytes())
        self.assertEqual(sha256((reference / "交付清单.json").read_bytes()).hexdigest(),
                         verification["inventorySha256"])
        assets = album.manifest(album.GO)
        confirmed = set()
        for row in verification["files"]:
            rel = Path(row["path"])
            if rel.name in assets:
                self.assertEqual(assets[rel.name], row["sha256"])
                confirmed.add(rel.name)
            elif rel.suffix == ".py":
                self.assertEqual(sha256((reference / rel).read_bytes()).hexdigest(), row["sha256"])
        self.assertEqual(confirmed, set(assets))
        self.assertEqual(len(assets), 8)
        actual = {p.name for p in (IOS / "Resources").glob("go_model_1--*")}
        expected = {"go_model_1--" + k + (".bin" if k.endswith(".png") else "") for k in assets}
        self.assertEqual(actual, expected)

    def test_go_standard_and_replacement(self):
        keys = self.seed(2)
        job = self.start(album.GO)
        report = dict(candidateCount=2, qualifiedPhotos=2, qualifiedFaces=3, attempts=2,
                      rejected=1, pending=0, selectedCount=1, slots=[1], status="replacement")
        data = dict(mapping=dict(zip(keys, keys)), originals=2, ids=keys[1:], report=report)
        self.post(job, "album-plan", 422, json=dict(data, ids=keys))
        self.post(job, "album-plan", 422, json=dict(data, ids=["e"*64]))
        for invalid in (dict(pending=1), dict(attempts=4), dict(slots=[True]), dict(status="standard")):
            self.post(job, "album-plan", 422, json=dict(data, report={**report, **invalid}))
        self.assertEqual(self.post(job, "album-plan", json=data), {"version": "1.0.2", "slots": [1]})
        self.post(job, "album-plan", 409, json=dict(data, ids=keys[:1]))
        self.post(job, "artwork", 422, content=self.png(254))
        wall = self.post(job, "artwork", content=self.png())["wall"]
        self.assertEqual((wall["template"], wall["templateVersion"], wall["photoIDs"]),
                         (album.GO, "1.0.2", keys[1:]))
        standard = dict(report, attempts=1, rejected=0, status="standard")
        self.assertEqual(album.validate_report(album.GO, standard, 2, 1), standard)

    def test_go_decorations_require_complete_analysis(self):
        job = self.start(album.GO)
        report = dict(candidateCount=0, qualifiedPhotos=0, qualifiedFaces=0, attempts=0,
                      rejected=0, pending=0, selectedCount=0, slots=[], status="decoration_only")
        data = dict(mapping={}, originals=0, ids=[], report=report)
        self.post(job, "album-plan", 422, json=dict(data, report=dict(report, pending=1)))
        self.post(job, "album-plan", json=data)
        self.assertEqual(self.post(job, "artwork", content=self.png())["wall"]["photoIDs"], [])
        partial = dict(report, candidateCount=1, qualifiedPhotos=1, qualifiedFaces=2, attempts=1, rejected=1)
        with self.assertRaises(ValueError):
            album.validate_report(album.GO, partial, 1, 0)
        complete = dict(partial, attempts=2, rejected=2)
        self.assertEqual(album.validate_report(album.GO, complete, 1, 0), complete)

    def test_petplanet_standard_tracks_only_displayed_originals_without_model(self):
        keys = self.seed(6)
        # Two cloud exports resolve to the same PhotoKit original.
        ids = [sha256(f"original-{i}".encode()).hexdigest() for i in range(5)]
        mapping = dict(zip(keys, [*ids, ids[0]]))
        self.check.side_effect = AssertionError("unexpected provider check")
        with patch.object(contract.routes, "model_call", side_effect=AssertionError("unexpected model call")):
            job = self.start(album.PETPLANET)
            self.assertEqual((job["state"], job["template"], job["version"]),
                             ("album", "petplanet_model_1", "1.2.0"))
            self.assertEqual(set(job["album"]["assets"]), {"layout.json"})
            report = dict(candidateCount=5, selectedCount=5, pending=0, slots=[1, 2, 3, 4, 5], status="C01")
            data = dict(mapping=mapping, originals=len(keys), ids=ids, report=report)
            self.post(job, "album-plan", 422, json=dict(data, ids=ids[:4] + ["0"*64]))
            self.post(job, "album-plan", 422, json=dict(data, ids=ids[:4] + [ids[0]]))
            for invalid in (dict(candidateCount=6), dict(selectedCount=4), dict(pending=1),
                            dict(status="C06"), dict(slots=[True, 2, 3, 4, 5])):
                self.post(job, "album-plan", 422, json=dict(data, report=dict(report, **invalid)))
            plan = self.post(job, "album-plan", json=data)
            self.assertEqual(plan, {"version": "1.2.0", "slots": report["slots"]})
            self.assertEqual(plan, self.post(job, "album-plan", json=data))
            self.post(job, "album-plan", 422, json=dict(data, report=dict(report, status="C06")))
            self.post(job, "artwork", 422, content=self.png(254))
            wall = self.post(job, "artwork", content=self.png())["wall"]
        self.assertEqual((wall["template"], wall["templateVersion"], wall["title"], wall["photoIDs"]),
                         (album.PETPLANET, "1.2.0", "宠物星球", sorted(keys[:5])))

    def test_petplanet_maximalist_replays_exactly_fourteen_unique_sources(self):
        keys = []
        for n in range(15):
            path = self.root / f"planet-{n}.png"
            Image.new("RGB", (32, 32), (n * 11, 3, 12)).save(path)
            key = sha256(path.read_bytes()).hexdigest()
            self.pool.append(dict(path=str(path), sha256=key, quality=1))
            keys.append(key)
        self.assertEqual(len(set(keys)), 15)

        def payload(count):
            report = dict(candidateCount=len(keys), selectedCount=count, status="C01",
                          pending=0, slots=list(range(1, count + 1)))
            return dict(mapping={k: k for k in keys}, originals=len(keys), ids=keys[:count], report=report)

        self.check.side_effect = AssertionError("unexpected provider check")
        with patch.object(contract.routes, "model_call", side_effect=AssertionError("unexpected model call")):
            job = self.start(album.PETPLANET)
            duplicate, broken = payload(14), payload(14)
            duplicate["ids"][-1] = keys[0]
            broken["report"]["slots"][-1] = 15
            for data in (payload(2), payload(15), duplicate, broken):
                self.post(job, "album-plan", 422, json=data)
            plan = self.post(job, "album-plan", json=payload(14))
            self.assertEqual(plan, {"version": "1.2.0", "slots": list(range(1, 15))})
            self.assertEqual(plan, self.post(job, "album-plan", json=payload(14)))
            self.post(job, "album-plan", 422, json=broken)
            self.post(job, "album-plan", 409, json=payload(7))
            wall = self.post(job, "artwork", content=self.png())["wall"]
            self.assertEqual(wall["photoIDs"], sorted(keys[:14]))
            self.assertEqual(wall["templateVersion"], "1.2.0")

    def test_petplanet_fallbacks_require_completed_analysis_and_exact_sources(self):
        for status, size in (("C01", 3), ("C01", 7), ("C01", 8), ("C01", 14),
                             ("C02", 2), ("C03", 2), ("C04", 1), ("C05", 0)):
            report = dict(status=status, candidateCount=15, selectedCount=size, pending=0,
                          slots=list(range(1, size + 1)))
            self.assertEqual(album.validate_report(album.PETPLANET, report, 15, size), report)
        for status, size in (("C01", 2), ("C01", 15), ("C02", 1), ("C03", 3), ("C04", 0), ("C05", 1), ("C06", 0)):
            report = dict(status=status, candidateCount=15, selectedCount=size, pending=0,
                          slots=list(range(1, size + 1)))
            with self.assertRaises(ValueError):
                album.validate_report(album.PETPLANET, report, 15, size)
        keys = self.seed(2)
        job = self.start(album.PETPLANET)
        report = dict(status="C02", candidateCount=2, selectedCount=2, pending=0, slots=[1, 2])
        data = dict(mapping=dict(zip(keys, keys)), originals=2, ids=keys, report=report)
        self.post(job, "album-plan", json=data)
        self.post(job, "album-plan", 409, json=dict(data, report=dict(report, status="C03")))

    def test_petplanet_empty_and_unresolved_are_not_interchangeable(self):
        job = self.start(album.PETPLANET)
        report = dict(status="C05", candidateCount=0, selectedCount=0, pending=0, slots=[])
        data = dict(mapping={}, originals=0, ids=[], report=report)
        for invalid in (dict(status="C06"), dict(pending=1), dict(pending=False)):
            self.post(job, "album-plan", 422, json=dict(data, report=dict(report, **invalid)))
        self.post(job, "artwork", 409, content=self.png())
        self.post(job, "album-plan", json=data)
        self.assertEqual(self.post(job, "artwork", content=self.png())["wall"]["photoIDs"], [])

    def test_calendar_empty_cannot_invent_a_photo(self):
        job = self.start(album.CALENDAR)
        report = dict(status="empty", candidateCount=0, knownDateCount=0, unknownDateCount=0,
                      sameDayPastYearCount=0, admittedCount=0, selectedCount=0, visionRequestCount=0, slots=[])
        data = dict(mapping={}, originals=0, report=report, ids=[])
        self.post(job, "album-plan", 422, json=dict(data, ids=["d"*64]))
        self.post(job, "album-plan", json=data)
        self.assertEqual(self.post(job, "artwork", content=self.png())["wall"]["photoIDs"], [])

    def test_life_rotation_commits_after_valid_artwork_once(self):
        keys = self.seed(4)
        evidence, ids = fixture(4)
        job = self.start(album.LIFE)
        data = dict(mapping=dict(zip(keys, ids)), originals=4, analysis=evidence)
        plan = self.post(job, "album-plan", json=data)
        self.assertEqual(len(plan["slots"]), 4)
        record = self.root / "daily-template-jobs" / job["job_id"] / "job.json"
        self.assertNotIn("gray64", record.read_text())
        path = album.history_root(record.parent, json.loads(record.read_text()))
        self.assertFalse((path / "history.json").exists())
        self.post(job, "artwork", 422, content=self.png(0))
        self.assertEqual(album.history(record.parent, json.loads(record.read_text())), ("", {}))
        final = self.post(job, "artwork", content=self.png())
        self.assertEqual(final, self.post(job, "artwork", content=b"retry"))
        self.assertEqual(final["wall"]["photoIDs"], sorted(keys))
        self.assertEqual(album.history(record.parent, json.loads(record.read_text()))[1]["usage"]["generation_count"], 1)
