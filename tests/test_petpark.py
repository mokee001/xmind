"""Offline Pet Park checks. Exercise the HTTP flow with synthetic pixels only."""

import importlib.util
import os
import sys
import unittest
from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient
from PIL import Image
from pydantic import BaseModel

from backend import five_pet_job as job


def load_routes():
    spec = importlib.util.spec_from_file_location(
        "backend.petpark_offline", Path(job.__file__).with_name("five_pet_routes.py")
    )
    module = importlib.util.module_from_spec(spec)
    with patch.dict(sys.modules, {
        "echoo_gateway.models": SimpleNamespace(QWEN_MODEL="offline"),
        "echoo_gateway.providers": SimpleNamespace(
            ProviderError=RuntimeError, QwenProvider=lambda: SimpleNamespace(api_key="offline")
        ),
    }):
        spec.loader.exec_module(module)
    return module


routes = load_routes()


class GenerateRequest(BaseModel):
    device_id: str
    filters: list[str] = []
    exclude_filters: list[str] = []


def animal(i, **changes):
    return dict(dict(
        image_id=f"p{i}", source_asset_id=f"p{i}", preview_size=[100, 100],
        admission="pass", face_complete=True, face_bbox=[.44, .41, .12, .1],
        target_bbox=[.1, .1, .8, .8], scores={}, pose="unknown",
        cut_edges=dict.fromkeys(["left", "top", "right", "bottom"], False),
    ), **changes)


def image(size=(100, 100), box=(10, 10, 90, 90)):
    buf = BytesIO()
    im = Image.new("RGBA", size)
    im.paste("red", box)
    im.save(buf, format="PNG")
    return buf.getvalue()


class PetParkTests(unittest.TestCase):
    def test_mask_checks_original_edges_and_ignores_thin_or_scattered_noise(self):
        for box, edges in [
            ((10, 10, 90, 90), ()), ((0, 10, 91, 90), ("left",)),
            ((10, 0, 90, 90), ("top",)), ((10, 10, 100, 100), ("right", "bottom")),
            ((0, 8, 100, 100), ("right", "bottom", "left")),
        ]:
            alpha = Image.open(BytesIO(image(box=box))).getchannel("A")
            self.assertEqual(job.mask_cut_edges(alpha), edges)
        alpha = Image.new("L", (1600, 1200))
        alpha.paste(255, (100, 100, 1500, 1100))
        alpha.paste(255, (0, 0, 1600, 1))  # thin rim
        alpha.paste(255, (200, 1090, 222, 1200))  # short contact
        alpha.paste(20, (1590, 100, 1600, 1100))  # alpha haze
        for y in range(100, 1100, 3):
            alpha.paste(255, (0, y, 110, y + 1))
        self.assertEqual(job.mask_cut_edges(alpha), ())
        alpha.paste(255, (99, 950, 180, 1200))
        alpha.paste(84, (99, 1199, 180, 1200))
        self.assertEqual(job.mask_cut_edges(alpha), ("bottom",))

    def test_existing_cuts_are_never_erased_and_actual_bounds_are_preserved(self):
        row = animal(1)
        row["cut_edges"]["right"] = True
        trial = job.FivePetJob(dict(photos=[row], upstream_state="ok"))
        trial.accept_cutout("p1", image(box=(10, 10, 90, 100)), "pass")
        photo = trial.facts["photos"][0]
        self.assertTrue(photo["cut_edges"]["right"])
        self.assertTrue(photo["cut_edges"]["bottom"])
        self.assertEqual(photo["media"]["alpha_bbox"], [10, 10, 90, 100])
        self.assertFalse(row["cut_edges"]["bottom"])

    def test_mask_forces_reassignment_to_permitted_outer_edge(self):
        state = self.start([animal(i) for i in range(1, 6)], *[{"status":"pass"}] * 5)
        clipped = state["next"]["photo_id"]
        state = self.review(state, image(box=(10, 10, 100, 100))).json()
        for _ in range(4):
            self.assertNotEqual(state["next"]["photo_id"], clipped)
            state = self.review(state, image()).json()
        self.assertEqual(state["state"], "standard")
        self.assertEqual(state["assignments"]["photo_5"]["photo_id"], clipped)

    def test_internal_cut_even_after_model_pass_replaced_with_spare(self):
        state = self.start([animal(i) for i in range(1, 7)], *[{"status":"pass"}] * 6)
        first = state["next"]["photo_id"]
        with self.assertLogs(routes.logger, level="INFO") as logs:
            state = self.review(state, image(box=(0, 8, 100, 100))).json()
            for _ in range(5):
                self.assertNotEqual(state["next"]["photo_id"], first)
                state = self.review(state, image()).json()
            self.assertEqual(state["state"], "standard")
            wall = self.client.post(self.url + "/artwork", content=image((1800, 2400))).json()
        self.assertNotIn(first, wall["photoIDs"])
        self.assertEqual(len(set(wall["photoIDs"])), 5)
        self.assertIn("review=pass mask_edges=right,bottom,left", str(logs.output))
        self.assertNotIn(first, str(logs.output))

    def test_mask_rejection_continues_next_batch_without_rereview_or_early_publish(self):
        ok = {"status":"pass"}
        state = self.batches(9, [self.sample(8, 5), *[ok]*5, self.sample(1, 1), ok])
        first = state["next"]["photo_id"]
        state = self.review(state, image(box=(0, 10, 90, 90))).json()
        keep = set()
        for _ in range(4):
            keep.add(state["next"]["photo_id"])
            state = self.review(state, image()).json()
        self.assertEqual(len(keep), 4)
        self.assertEqual(state["state"], "more")
        self.assertEqual(self.client.post(self.url + "/artwork", content=image((1800, 2400))).status_code, 422)
        state = self.advance(state)
        self.assertEqual(set(state["retained_ids"]), keep)
        self.assertNotIn(state["next"]["photo_id"], keep | {first})
        state = self.review(state, image()).json()
        self.assertEqual((state["state"], state["scanned_count"]), ("standard", 9))
        wall = self.client.post(self.url + "/artwork", content=image((1800, 2400))).json()
        self.assertNotIn(first, wall["photoIDs"])
        self.assertTrue(keep <= set(wall["photoIDs"]))
        self.assertEqual(self.model.call_count, 8)

    def test_unplaceable_after_last_mask_cannot_publish(self):
        state = self.start([animal(1)], {"status":"pass"})
        # A wide subject's bottom edge would still lie inside the lower-right slot.
        state = self.review(state, image(box=(5, 47, 95, 100))).json()
        self.assertEqual(state["state"], "no_eligible")
        self.assertEqual(self.client.post(self.url + "/artwork", content=image((1800, 2400))).status_code, 422)

    def test_confirmed_only_without_relaxing_any_admission_check(self):
        for issue in (dict(admission="pending"), dict(face_complete=None), dict(face_complete=1),
                      dict(cut_edges=None), dict(cut_edges={}), dict(target_bbox=[0, 0, 0, 0]),
                      dict(face_bbox=None), dict(target_bbox=[0, .1, 1, float("nan")])):
            for count in range(1, 6):
                with self.subTest(issue=issue, count=count):
                    photos = [animal(i) for i in range(count)] + [animal(9, **issue)]
                    trial = job.FivePetJob(dict(upstream_state="ok", photos=photos, allow_confirmed_subset=True))
                    self.assertEqual(trial.plan()["state"], "standard" if count == 5 else "fallback")
                    self.assertEqual({x["photo_id"] for x in trial.next_photos()}, {f"p{i}" for i in range(count)})
                    with self.assertRaises(ValueError):
                        trial.finalized_plan()

    def test_strict_default_and_upstream_failures_remain_blocked(self):
        facts = dict(photos=[animal(1), animal(2, admission="pending")], upstream_state="ok")
        self.assertEqual(job.FivePetJob(facts).plan()["state"], "pending")
        for state in ("failed", "cancelled", "pending"):
            trial = job.FivePetJob(dict(facts, upstream_state=state, allow_confirmed_subset=True))
            self.assertEqual(trial.plan()["state"], state)
            self.assertEqual(trial.next_photos(), [])
        with self.assertRaises(ValueError):
            job.FivePetJob(dict(photos=[], upstream_state="ok")).finalized_plan()

    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.pool = []
        self.saved = {}
        self.root = Path(temp.name)
        self.path = self.root / "synthetic.png"
        self.path.write_bytes(image())
        existing = SimpleNamespace(
            OUTPUT_DIR=self.root, _devices=lambda: {"screen": True},
            _account_auth=lambda device, token: token == "owner", _account_scope=lambda token: token,
            _scoped_store_name=lambda name, account: name,
            store=SimpleNamespace(load=self.saved.get, save=self.saved.__setitem__),
        )
        gateway = SimpleNamespace(
            app=FastAPI(), existing=existing, GenerateRequest=GenerateRequest,
            _selection_request=lambda req, token: (None, "scope", None),
            selection=SimpleNamespace(candidate_pool=lambda scope: {"photos": self.pool}),
        )
        with patch.dict(os.environ, ECHOO_FIVE_PET_DEVICE_ID="screen"):
            routes.register(gateway)
        self.client = TestClient(gateway.app, headers={
            "x-account-token": "owner", "x-echo-native-renderer": job.RENDERER_CAPABILITY,
        })

    def start(self, photos, *reviews):
        self.pool[:] = [
            dict(sha256=f"{i:064x}", tags=["pet"], path=self.path, quality=1)
            for i in range(len(photos))
        ]
        model = patch.object(routes, "_model", side_effect=[dict(photos=photos), *reviews])
        model.start()
        self.addCleanup(model.stop)
        res = self.client.post(routes.ROUTE, json={"device_id": "screen"})
        self.assertEqual(res.status_code, 200, res.text)
        state = res.json()
        self.url = routes.ROUTE + "/" + state["job_id"]
        return state

    def review(self, state, data):
        self.assertEqual(state["state"], "processing")
        photo = state["next"]["photo_id"]
        self.assertEqual(self.client.get(self.url + "/photo/" + photo).status_code, 200)
        return self.client.post(self.url + "/review/" + photo, content=data)

    def test_no_background_for_empty_excluded_or_unresolved(self):
        for photos, expected in [([], "no_eligible"), ([animal(1, admission="exclude")], "no_eligible"),
                                 ([animal(1, face_complete=None)], "pending")]:
            state = self.start(photos)
            self.assertEqual(state["state"], expected)
            self.assertNotIn("next", state)
            self.assertNotIn("assignments", state)
            self.assertEqual(self.client.post(self.url + "/artwork", content=image()).status_code, 422)
            self.assertFalse(self.saved)

    def test_complete_http_roundtrip_with_unresolved_candidate(self):
        for count in range(1, 6):
            with self.subTest(count=count):
                photos = [animal(i) for i in range(1, count + 1)]
                photos.append(animal(count + 1, cut_edges=None))
                state = self.start(photos, *[{"status": "pass"} for _ in range(count)])
                reviewed = set()
                for _ in range(count):
                    self.assertNotIn("assignments", state)
                    self.assertEqual(state["next"]["target_bbox"], [.1, .1, .8, .8])
                    reviewed.add(state["next"]["photo_id"])
                    state = self.review(state, image()).json()
                self.assertEqual(state["state"], "standard" if count == 5 else "fallback")
                self.assertNotIn("next", state)
                self.assertNotIn("pending_ids", state)
                self.assertEqual(len(reviewed), count)
                output = self.client.post(self.url + "/artwork", content=image((1800, 2400)))
                self.assertEqual(output.status_code, 200, output.text)
                self.assertEqual(set(output.json()["photoIDs"]), reviewed)
                self.assertEqual(output.json()["templateVersion"], "0.3.0")

    def test_replan_uses_viable_spare_before_reducing_count(self):
        state = self.start([animal(i) for i in range(1, 7)], *[{"status": "pass"} for _ in range(5)])
        discarded = state["next"]["photo_id"]
        state = self.review(state, b"").json()
        for _ in range(5):
            self.assertNotEqual(state["next"]["photo_id"], discarded)
            state = self.review(state, image()).json()
        self.assertEqual(state["state"], "standard")
        self.assertEqual(len(state["assignments"]), 5)

    def test_discard_unconfirmed_cutouts_and_publish_only_reviewed(self):
        with self.assertLogs(routes.logger, level="INFO") as logs:
            state = self.start([animal(i) for i in range(1, 6)] + [animal(6, face_complete=None)],
                               {"status": "pass"}, {"status": "unknown"}, {}, {"status": "fail"})
            first = state["next"]["photo_id"]
            for data in (image(), image(), image(), b"", image()):
                state = self.review(state, data).json()
            self.assertEqual(state["state"], "fallback")
            self.assertEqual([v["photo_id"] for v in state["assignments"].values()], [first])
            result = self.client.post(self.url + "/artwork", content=image((1800, 2400)))
            self.assertEqual(result.json()["photoIDs"], [first])
            self.assertEqual(list(self.saved["pet_usage"]), [first])
            self.assertNotIn(first, str(logs.output))

    def test_no_valid_mask_or_model_error_cannot_publish(self):
        for reviews, data, expected in [
            ([], b"", "no_eligible"), ([{"status": "unknown"}], image(), "pending"),
            ([HTTPException(503, "offline")], image(), None),
        ]:
            result = self.review(self.start([animal(1)], *reviews), data)
            if expected:
                self.assertEqual(result.json()["state"], expected)
            else:
                self.assertEqual(result.status_code, 503)
            self.assertEqual(self.client.post(self.url + "/artwork", content=image()).status_code, 422)
            self.assertFalse(self.saved)

    def batches(self, count, results):
        self.pool[:] = [
            dict(sha256=f"{i:064x}", tags=["local_pets"] if i % 2 else ["pet"],
                 path=self.path, quality=1)
            for i in range(count)
        ]
        model = patch.object(routes, "_model", side_effect=results)
        self.model = model.start()
        self.addCleanup(model.stop)
        res = self.client.post(routes.ROUTE, json={"device_id": "screen"})
        self.assertEqual(res.status_code, 200, res.text)
        state = res.json()
        self.url = routes.ROUTE + "/" + state["job_id"]
        self.assertEqual(state["total_candidates"], count)
        return state

    def advance(self, state):
        self.assertEqual(state["state"], "more")
        self.assertNotIn("next", state)
        self.assertNotIn("assignments", state)
        response = self.client.post(self.url + "/advance/" + str(state["batch"]), json={})
        self.assertEqual(response.status_code, 200, response.text)
        new = response.json()
        self.assertEqual(new["batch"], state["batch"] + 1)
        self.assertGreater(new["scanned_count"], state["scanned_count"])
        return new

    @staticmethod
    def sample(total, passed, unknown=False):
        rows = [animal(i + 1, admission="pass" if i < passed else "exclude") for i in range(total)]
        if unknown:
            rows[-1] = animal(total, face_complete=None)
        return dict(photos=rows)

    def test_vision_first_second_batch_fills_five_no_third_call(self):
        ok = {"status": "pass"}
        state = self.batches(36, [self.sample(8, 2), ok, ok, self.sample(8, 3), ok, ok, ok])
        self.assertEqual(state["batch"], 1)
        self.assertEqual(state["scanned_count"], 8)
        self.assertEqual(self.client.post(self.url + "/advance/1", json={}).status_code, 409)
        first = set()
        for _ in range(2):
            key = state["next"]["photo_id"]
            self.assertTrue(int(key, 16) % 2)  # only Vision tagged photos
            first.add(key)
            state = self.review(state, image()).json()
        self.assertEqual(first, set(state["retained_ids"]))
        self.assertEqual(self.client.post(self.url + "/artwork", content=image((1800, 2400))).status_code, 422)
        self.assertFalse(self.saved)
        self.assertEqual(self.client.post(self.url + "/advance/1", headers={"x-account-token": "other"}).status_code, 403)
        state = self.advance(state)
        self.assertEqual(state, self.client.post(self.url + "/advance/1", json={}).json())
        self.assertEqual(first, set(state["retained_ids"]))
        for _ in range(3):
            key = state["next"]["photo_id"]
            self.assertTrue(int(key, 16) % 2)
            self.assertNotIn(key, first)
            state = self.review(state, image()).json()
        self.assertEqual(state["state"], "standard")
        self.assertEqual(state["scanned_count"], 16)
        self.assertEqual(self.model.call_count, 7)
        self.assertEqual(self.client.post(self.url + "/advance/2").status_code, 409)
        wall = self.client.post(self.url + "/artwork", content=image((1800, 2400))).json()
        self.assertTrue(first <= set(wall["photoIDs"]))
        self.assertEqual(len(set(wall["photoIDs"])), 5)
        self.assertEqual(set(wall["photoIDs"]), set(self.saved["pet_usage"]))

    def test_full_scan_36_candidates_preserves_one_even_after_pending_batches(self):
        results = [self.sample(8, 1), {"status":"pass"}, self.sample(8, 0, True),
                   self.sample(8, 1), {"status":"fail"}, self.sample(8, 0), self.sample(4, 1)]
        with self.assertLogs(routes.logger, level="INFO") as captured:
            state = self.batches(36, results)
            first = state["next"]["photo_id"]
            state = self.review(state, image()).json()
            for n in [16,24,32,36]:
                state = self.advance(state)
                self.assertEqual(state["scanned_count"], n)
                self.assertEqual(state["retained_ids"], [first])
                if state["state"] == "processing":
                    state = self.review(state, image() if n == 24 else b"").json()
        self.assertEqual(state["state"], "fallback")
        self.assertEqual([a["photo_id"] for a in state["assignments"].values()], [first])
        logs = [line for line in captured.output if "five_pet candidate " in line]
        self.assertEqual(len(logs), 36)
        self.assertEqual(len({line.split("ref=")[1].split()[0] for line in logs}), 36)
        self.assertTrue(all("tier=vision" in line for line in logs[:18]))
        self.assertTrue(all("tier=generic" in line for line in logs[18:]))
        self.assertIn("mask=missing review=not_requested", str(captured.output))
        self.assertIn("mask=present review=fail", str(captured.output))
        self.assertNotIn(first, str(captured.output))

    def test_continue_past_twelve_failed_cutouts(self):
        state = self.batches(17, [self.sample(8, 8), self.sample(8, 8),
                                  self.sample(1, 1), {"status":"pass"}])
        seen = set()
        for _ in range(16):
            if state["state"] == "more":
                state = self.advance(state)
            seen.add(state["next"]["photo_id"])
            state = self.review(state, b"").json()
        self.assertEqual(len(seen), 16)
        state = self.advance(state)
        self.assertNotIn(state["next"]["photo_id"], seen)
        state = self.review(state, image()).json()
        self.assertEqual((state["state"], state["scanned_count"]), ("fallback", 17))

    def test_pending_safety_and_model_errors_across_batches(self):
        state = self.batches(9,[self.sample(8, 0, True),self.sample(1, 0)])
        self.assertEqual(self.advance(state)["state"], "pending")
        state = self.batches(10,[self.sample(8, 0), self.sample(2, 0)])
        self.assertEqual(self.advance(state)["state"], "no_eligible")
        state = self.batches(10,[self.sample(8, 1), {"status":"pass"},self.sample(1, 1)])
        state = self.review(state, image()).json()
        self.assertEqual(state["state"], "more")
        self.assertEqual(self.client.post(self.url + "/advance/1").status_code, 503)
        self.assertEqual(self.client.post(self.url + "/artwork", content=image((1800, 2400))).status_code, 422)
        self.assertFalse(self.saved)
