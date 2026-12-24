"""Offline daily-template admission, provider cache and durable job regressions."""

from hashlib import sha256
from io import BytesIO
import json
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError

from PIL import Image

from backend import daily_model, daily_template_routes as routes

if __package__:
    from . import test_daily_templates as fixtures
else:
    import test_daily_templates as fixtures


COLOR, ABSTRACT = "colorwalk_model_1", "cool_model_1"


def fact(admission="pass", **extra):
    return {"admission": admission, "regions": [
        {"kind": "object", "box": [.1, .1, .9, .9], "complete": True, "fit": 3}
    ], **extra}


class ReadinessTests(unittest.TestCase):
    # Reuse the local FastAPI harness without inheriting or rediscovering its tests.
    advance = fixtures.DailyTemplateTests.advance

    def setUp(self):
        fixtures.DailyTemplateTests.setUp(self)
        model = patch.object(routes, "model_call", side_effect=AssertionError("unexpected model call"))
        self.model = model.start()
        self.addCleanup(model.stop)
        cache = patch.object(daily_model, "_cache", None)
        cache.start()
        self.addCleanup(cache.stop)

    def start(self, template, task_id="task-1"):
        request = dict(device_id="test-device", selection_contract="contract",
                       daily_template=template, task_id=task_id)
        result = self.client.post(routes.ROUTE, json=request, headers=self.headers)
        self.assertEqual(result.status_code, 200, result.text)
        return result.json()

    def photos(self, count):
        for number in range(count):
            path = self.root / f"test-{number}.png"
            Image.new("RGB", (160, 160), (number, 125, 204)).save(path)
            self.pool.append({"sha256": sha256(path.read_bytes()).hexdigest(), "path": str(path),
                              "quality": .9, "tags": []})

    def saved_job(self, job):
        return json.loads((self.root / "daily-template-jobs" / job["job_id"] / "job.json").read_text())

    def catalog(self):
        response = self.client.get(routes.ROUTE + "/catalog")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["contract"], "daily-template-v1")
        self.assertNotIn("qwen_", response.text)
        return {entry["id"]: entry for entry in response.json()["templates"]}

    def test_catalog_isolates_6767_outage_and_recovers(self):
        for error in ("qwen_http_401", "qwen_http_429", "qwen_unavailable", None):
            self.check.return_value = error
            catalog = self.catalog()
            self.assertEqual(set(catalog), {COLOR, ABSTRACT, "colorwalk_model_2", "sticker_model_1",
                                             "petshare_model_1", "christmas_model_1", "traveljournal_model_1",
                                             "calendar_model_1", "dailylife_model_1", "go_model_1", "petplanet_model_1"})
            for key, ready in ((COLOR, True), (ABSTRACT, error is None),
                               ("colorwalk_model_2", True), ("sticker_model_1", True),
                               ("petshare_model_1", True), ("christmas_model_1", True),
                               ("traveljournal_model_1", True), ("calendar_model_1", True), ("dailylife_model_1", True),
                               ("go_model_1", True), ("petplanet_model_1", True)):
                self.assertIs(catalog[key]["available"], ready)
                self.assertIs(catalog[key]["qualified"], ready)
                self.assertEqual(catalog[key]["readiness"], "ready" if ready else "unavailable")
        self.model.assert_not_called()

    def test_rejected_provider_blocks_only_new_abstract_jobs_before_photo_access(self):
        original = self.start(ABSTRACT)
        self.check.return_value = "qwen_http_401"
        self.gateway.selection.candidate_pool = Mock(return_value={"photos": []})
        payload = dict(device_id="test-device", selection_contract="contract",
                       daily_template=ABSTRACT, task_id="task-2")
        result = self.client.post(routes.ROUTE, json=payload, headers=self.headers)
        self.assertEqual(result.status_code, 503)
        self.assertNotIn("401", result.text)
        self.assertEqual(self.start(ABSTRACT), original)
        self.gateway.selection.candidate_pool.assert_not_called()
        self.assertEqual(len(list(self.root.glob("daily-template-jobs/*/job.json"))), 1)
        self.assertEqual(self.start(COLOR, task_id="color")["template"], COLOR)
        self.check.return_value = None
        self.assertEqual(self.start(ABSTRACT, task_id="task-2")["state"], "processing")
        self.model.assert_not_called()

    def test_failed_analysis_is_sanitized_and_replay_never_bills_again(self):
        self.photos(1)
        for number, (message, code) in enumerate([
            ("qwen_http_401", "qwen_http_401"),
            ("qwen_http_401 PRIVATE_RESPONSE https://example.invalid/", "generation_failed"),
        ]):
            task = f"request-{number}"
            self.model.side_effect = RuntimeError(message)
            job = self.advance(self.start(ABSTRACT, task_id=task))
            self.assertEqual(job["state"], "failed")
            saved = self.saved_job(job)
            self.assertEqual((saved["failed_stage"], saved["error_code"]), ("analysis", code))
            self.assertNotIn("in_flight", saved)
            self.assertNotIn("PRIVATE_RESPONSE", json.dumps(saved))
            for marker in ("failed_stage", "error_code", "qwen_", "PRIVATE_RESPONSE", "example.invalid"):
                self.assertNotIn(marker, json.dumps(job))
            self.assertEqual(self.advance(job), job)
            self.assertEqual(self.start(ABSTRACT, task_id=task), job)
            self.assertEqual(self.model.call_count, number + 1)

    def test_crash_during_paid_analysis_is_not_a_retry_instruction(self):
        self.photos(1)
        job = self.start(ABSTRACT)
        saved = self.saved_job(job)
        saved["in_flight"] = "analysis"
        routes.write_json(self.root / "daily-template-jobs" / job["job_id"] / "job.json", saved)
        failed = self.advance(job)
        self.assertEqual(failed["state"], "failed")
        self.assertEqual(self.advance(failed), failed)
        self.assertNotIn("wall", failed)
        self.model.assert_not_called()

    def test_complete_out_of_order_batch_is_remapped_without_extra_calls(self):
        self.photos(3)
        self.model.side_effect = [{"items": [
            fact("exclude", index=2), fact(index=0, clarity=4), fact("unknown", index=1),
        ]}]
        job = self.advance(self.start(ABSTRACT))
        self.assertEqual(job["completed_count"], 3)
        self.assertEqual(self.model.call_count, 1)
        facts = self.saved_job(job)["facts"]
        self.assertEqual([facts[p["sha256"]]["admission"] for p in self.pool],
                         ["pass", "unknown", "exclude"])
        self.assertEqual(facts[self.pool[0]["sha256"]]["clarity"], 4)

    def test_untrustworthy_batch_discards_every_entry_and_checks_each_photo_once(self):
        self.photos(2)
        invalid = {
            "missing": {"items": [fact(index=0), fact()]},
            "duplicate": {"items": [fact(index=1), fact(index=1)]},
            "too few": {"items": [fact(index=0)]},
            "too many": {"items": [fact(index=i) for i in range(3)]},
            "bool": {"items": [fact(index=False), fact(index=1)]},
            "str": {"items": [fact(index="0"), fact(index=1)]},
            "float": {"items": [fact(index=0.0), fact(index=1)]},
            "out of bounds": {"items": [fact(index=1), fact(index=2)]},
            "negative": {"items": [fact(index=-1), fact(index=1)]},
            "non-object item": {"items": [fact(index=0), None]},
            "non-array": {"items": {}},
            "non-object response": [fact(index=0), fact(index=1)],
            "decoded non-object": ValueError("invalid_model_response"),
        }
        for number, (name, reply) in enumerate(invalid.items()):
            with self.subTest(name=name):
                self.model.reset_mock()
                # Batch says pass for every photo. The first individual answer
                # disagrees, so retaining even one seemingly good row is unsafe.
                self.model.side_effect = [reply, fact("exclude"), fact(clarity=1)]
                task = f"bad-{number}"
                job = self.advance(self.start(ABSTRACT, task_id=task))
                self.assertEqual(job["completed_count"], 2)
                facts = self.saved_job(job)["facts"]
                self.assertEqual(facts[self.pool[0]["sha256"]]["admission"], "exclude")
                self.assertEqual(facts[self.pool[1]["sha256"]]["clarity"], 1)
                self.assertEqual(self.start(ABSTRACT, task_id=task), job)
                self.assertEqual(self.model.call_count, 3)
                calls = self.model.call_args_list
                self.assertIsInstance(calls[0].args[1], list)
                self.assertEqual([c.args[1].getpixel((0, 0))[0] for c in calls[1:]], [0, 1])

    def test_malformed_single_is_unknown_never_ranked_or_rebilled(self):
        self.photos(2)
        for number, malformed in enumerate(({}, None, fact(clarity=99), ValueError("invalid_model_response"))):
            with self.subTest(number=number):
                self.model.reset_mock()
                self.model.side_effect = [{"items": []}, malformed, fact(),
                                          {"usable": False, "kind": "object"}]
                job = self.advance(self.start(ABSTRACT, task_id=f"malformed-{number}"))
                self.assertEqual(job["completed_count"], 2)
                self.assertEqual(self.model.call_count, 3)
                saved = self.saved_job(self.advance(job))
                bad, good = [p["sha256"] for p in self.pool]
                self.assertEqual(saved["facts"][bad]["admission"], "unknown")
                ranked = {item["photo_id"] for group in saved["choices"].values() for item in group}
                self.assertEqual(ranked, {good})
                self.assertEqual(self.model.call_count, 4)

    def test_malformed_singles_do_not_become_empty_success(self):
        self.photos(2)
        self.model.side_effect = [{"items": []}, {}, {"admission": "pass", "regions": "malformed"}]
        job = self.advance(self.start(ABSTRACT))
        self.assertEqual(job["state"], "failed")
        self.assertEqual(self.saved_job(job)["error_code"], "admission_unknown")
        self.assertNotIn("wall", job)
        self.assertEqual(self.advance(job), job)
        self.assertEqual(self.model.call_count, 3)

    def test_parallel_batches_recheck_only_ambiguous_photos_in_their_own_batch(self):
        self.photos(12)

        def analyze(prompt, images, tokens=2600):
            if not isinstance(images, list):
                number = images.getpixel((0, 0))[0]
                return {} if number == 10 else fact(clarity=number % 5)
            start = images[0].getpixel((0, 0))[0]
            if start == 4:
                return {"items": [fact("exclude", index=0) for _ in images]}
            items = [fact(index=i, clarity=(start + i) % 5) for i in range(len(images))]
            if start == 8:
                items[2]["clarity"] = 99
            return {"items": list(reversed(items))}

        self.model.side_effect = analyze
        job = self.advance(self.start(ABSTRACT))
        self.assertEqual(job["completed_count"], 12)
        self.assertEqual(self.model.call_count, 8)
        checked = [c.args[1].getpixel((0, 0))[0] for c in self.model.call_args_list
                   if not isinstance(c.args[1], list)]
        self.assertCountEqual(checked, [4, 5, 6, 7, 10])
        facts = self.saved_job(job)["facts"]
        for number, photo in enumerate(self.pool):
            result = facts[photo["sha256"]]
            self.assertEqual(result["admission"], "unknown" if number == 10 else "pass")
            if number != 10:
                self.assertEqual(result["clarity"], number % 5)

    def test_provider_failure_never_triggers_individual_resubmission_or_replay(self):
        self.photos(2)
        failures = (TimeoutError(), ConnectionError(), RuntimeError("qwen_timeout"),
                    ValueError("model_response_incomplete"),
                    RuntimeError("qwen_http_401"), RuntimeError("qwen_http_403"),
                    RuntimeError("qwen_http_429"), RuntimeError("qwen_http_503"))
        for number, error in enumerate(failures):
            for stage in ("batch", "single"):
                with self.subTest(number=number, stage=stage):
                    self.model.reset_mock()
                    replies = [error] if stage == "batch" else [{"items": []}, error]
                    self.model.side_effect = replies
                    task = f"provider-{stage}-{number}"
                    job = self.advance(self.start(ABSTRACT, task_id=task))
                    self.assertEqual(job["state"], "failed")
                    self.assertEqual(self.saved_job(job)["failed_stage"], "analysis")
                    self.assertNotIn("wall", job)
                    self.assertEqual(self.start(ABSTRACT, task_id=task), job)
                    self.assertEqual(self.advance(job), job)
                    self.assertEqual(self.model.call_count, len(replies))

    def test_mixed_batch_keeps_input_identity_but_never_ranks_unknown_or_excluded(self):
        self.photos(3)
        self.model.side_effect = [
            {"items": [fact("unknown", index=0), fact(index=1), fact("exclude", index=2)]},
            {"usable": False, "kind": "object"},
        ]
        job = self.advance(self.start(ABSTRACT))
        self.assertEqual(job["completed_count"], 3)
        self.assertEqual(self.model.call_count, 1)
        self.assertEqual(self.model.call_args.kwargs["tokens"], 7200)
        saved = self.saved_job(self.advance(job))
        ranked = {item["photo_id"] for group in saved["choices"].values() for item in group}
        self.assertEqual(ranked, {self.pool[1]["sha256"]})
        self.assertEqual(saved["selected"], [])

    def test_unknown_across_batches_and_single_remainder_fails_closed(self):
        self.photos(13)
        def unknown(prompt, images, tokens=2600):
            if isinstance(images, list):
                return {"items": [fact("unknown", index=i) for i in range(len(images))]}
            return fact("unknown")
        self.model.side_effect = unknown
        first = self.advance(self.start(ABSTRACT))
        self.assertEqual((first["completed_count"], self.model.call_count), (12, 3))
        last = self.advance(first)
        self.assertEqual(last["state"], "failed")
        self.assertEqual(self.saved_job(last)["error_code"], "admission_unknown")
        self.assertNotIn("wall", last)
        self.assertEqual(self.model.call_count, 4)

    def test_125_photos_are_examined_once_in_32_calls_and_11_rounds(self):
        self.photos(125)

        def analyze(prompt, images, tokens=2600):
            if not isinstance(images, list):
                return fact(clarity=images.getpixel((0, 0))[0] % 5)
            return {"items": [fact(index=i, clarity=photo.getpixel((0, 0))[0] % 5)
                              for i, photo in enumerate(images)]}

        self.model.side_effect = analyze
        job = self.start(ABSTRACT)
        for target in [*range(12, 125, 12), 125]:
            job = self.advance(job)
            self.assertEqual(job["completed_count"], target)
        self.assertEqual(self.model.call_count, 32)
        facts = self.saved_job(job)["facts"]
        self.assertEqual(len(facts), 125)
        for i, photo in enumerate(self.pool):
            self.assertEqual(facts[photo["sha256"]]["clarity"], i % 5)

    def test_bad_refinement_geometry_disqualifies_only_one_candidate(self):
        self.photos(2)
        self.model.side_effect = [
            {"items": [fact(index=0), fact(index=1)]},
            {"kind": "object", "usable": True, "box": [.9, .1, .1, .9]},
            {"kind": "object", "usable": False},
        ]
        job = self.advance(self.advance(self.start(ABSTRACT)))
        saved = self.saved_job(job)
        self.assertEqual((job["state"], saved["attempt"]), ("processing", 1))
        self.assertEqual(saved["audit"][-1]["reason"], "invalid_region")
        self.assertNotIn("in_flight", saved)
        after = self.saved_job(self.advance(job))
        self.assertNotEqual(after["audit"][0]["photo_id"], after["audit"][1]["photo_id"])
        self.assertEqual(after["selected"], [])

    def start_cloth_refinement(self, task, refine):
        # The first photo has two eligible regions, both preferred over photo 2.
        # Both photos also qualify for slot 10, exercising cross-slot reuse.
        region = {"kind": "cloth", "complete": True, "box": [.1, .1, .9, .9]}
        batch = {"items": [
            fact(index=0, clarity=4, regions=[region, dict(region, box=[.05, .05, .85, .85])]),
            fact(index=1, clarity=1, regions=[region]),
        ]}
        self.model.reset_mock()
        self.model.side_effect = [batch]
        job = self.start(ABSTRACT, task_id=task)
        if job["completed_count"] == 0:
            job = self.advance(job)
            self.model.assert_called_once()
        else:
            # A new task after a failed refinement can reuse the same scoped analysis.
            self.assertEqual(self.saved_job(job)["reused_count"], 2)
            self.model.assert_not_called()
        self.assertEqual(job["completed_count"], 2)
        self.model.reset_mock()
        self.model.side_effect = refine
        for _ in range(6):
            job = self.advance(job)
        self.assertEqual(self.saved_job(job)["slot"], 7)
        self.model.assert_not_called()
        return job

    def finish_refinements(self, job):
        for _ in range(16):
            if job["state"] != "processing":
                break
            self.assertNotIn("next", job)
            job = self.advance(job)
        return job

    def test_truncated_or_refused_photo_never_retried_or_selected_in_other_slots(self):
        self.photos(2)
        bad, good = [photo["sha256"] for photo in self.pool]
        for problem in ("model_response_truncated", "model_refusal"):
            with self.subTest(problem=problem):
                seen = []

                def refine(prompt, image, **kwargs):
                    seen.append(image.getpixel((0, 0))[0])
                    if len(seen) == 1:
                        raise ValueError(problem)
                    # Even a subsequent "usable" response for the rejected photo
                    # must be impossible: it cannot be sent for refinement again.
                    return {"kind": "cloth", "usable": True, "box": [.1, .1, .9, .9], "polygon": []}

                job = self.advance(self.start_cloth_refinement(problem, refine))
                self.assertEqual(job["state"], "processing")
                self.assertNotIn("in_flight", self.saved_job(job))
                self.assertEqual(self.start(ABSTRACT, task_id=problem), job)
                final = self.finish_refinements(job)
                self.assertEqual(final["state"], "render", final)
                self.assertEqual(seen[0], 0)
                self.assertEqual(seen.count(0), 1)
                self.assertIn(1, seen)
                saved = self.saved_job(final)
                self.assertIn("7", saved["processed"])
                self.assertEqual(set(saved["selected"]), {good})
                self.assertNotIn(bad, saved["selected"])
                self.assertEqual(self.advance(final), final)

    def test_later_refusal_removes_photo_already_processed_for_an_earlier_slot(self):
        self.photos(2)
        bad, good = [photo["sha256"] for photo in self.pool]
        seen = []

        def refine(prompt, image, **kwargs):
            seen.append(image.getpixel((0, 0))[0])
            if len(seen) == 2:
                raise ValueError("model_refusal")
            return {"kind": "cloth", "usable": True, "box": [.1, .1, .9, .9], "polygon": []}

        job = self.advance(self.start_cloth_refinement("later-refusal", refine))
        saved = self.saved_job(job)
        self.assertEqual(saved["selected"], [bad])
        self.assertIn("7", saved["processed"])
        final = self.finish_refinements(job)
        self.assertEqual(seen, [0, 0, 1])
        self.assertEqual(final["state"], "render", final)
        saved = self.saved_job(final)
        self.assertEqual(saved["selected"], [good])
        self.assertNotIn("7", saved["processed"])
        self.assertIn("10", saved["processed"])
        svg = (self.root / "daily-template-jobs" / job["job_id"] / "composition.svg").read_text()
        self.assertFalse('id="photo07_' in svg)
        self.assertTrue('id="photo10_' in svg)

    def test_all_refinements_truncated_or_refused_fail_without_empty_composition(self):
        self.photos(2)
        for problem in ("model_response_truncated", "model_refusal"):
            with self.subTest(problem=problem):
                job = self.start_cloth_refinement(problem, ValueError(problem))
                final = self.finish_refinements(job)
                self.assertEqual(final["state"], "failed")
                self.assertEqual(self.saved_job(final)["selected"], [])
                self.assertNotIn("wall", final)
                self.assertNotIn("next", final)
                self.assertFalse((self.root / "daily-template-jobs" / job["job_id"] / "composition.svg").exists())
                self.assertEqual(self.advance(final), final)
                self.assertEqual(self.start(ABSTRACT, task_id=problem), final)
                self.assertEqual([call.args[1].getpixel((0, 0))[0] for call in self.model.call_args_list], [0, 1])

    def test_refinement_auth_and_network_failures_stop_without_trying_another_photo(self):
        self.photos(2)
        errors = (RuntimeError("qwen_http_401"), RuntimeError("qwen_connection_failed"),
                  RuntimeError("qwen_timeout"), TimeoutError(), ConnectionError())
        for number, error in enumerate(errors):
            with self.subTest(error=repr(error)):
                task = f"refinement-{number}"
                job = self.start_cloth_refinement(task, error)
                failed = self.advance(job)
                self.assertEqual(failed["state"], "failed")
                self.assertEqual(self.saved_job(failed)["failed_stage"], "refinement")
                self.assertNotIn("wall", failed)
                self.assertNotIn("qwen_", json.dumps(failed))
                self.assertEqual(self.advance(failed), failed)
                self.assertEqual(self.start(ABSTRACT, task_id=task), failed)
                self.model.assert_called_once()

    def test_cutout_review_failure_receipt_is_safe_to_replay(self):
        self.photos(1)
        polygon = [[x / 10, y / 10] for x, y in (
            (1, 1), (3, 1), (6, 1), (9, 1), (9, 3), (9, 6),
            (9, 9), (6, 9), (3, 9), (1, 9), (1, 6), (1, 3))]
        self.model.side_effect = [fact(), {"kind": "object", "usable": True,
            "box": [.1, .1, .9, .9], "polygon": polygon}, RuntimeError("qwen_http_403")]
        job = self.advance(self.advance(self.start(ABSTRACT)))
        step = job["next"]["id"]
        url = routes.ROUTE + "/" + job["job_id"]
        crop = self.client.get(url + "/source/" + step, headers=self.headers)
        data = BytesIO()
        with Image.open(BytesIO(crop.content)) as original:
            original.convert("RGBA").save(data, format="PNG")
        with patch.object(routes.abstract, "refine_mask", side_effect=lambda image, *_: image):
            responses = [self.client.post(url + "/result/" + step, content=data.getvalue(),
                                          headers=self.headers).json() for _ in range(2)]
        self.assertEqual(responses[0], responses[1])
        self.assertEqual(responses[0]["state"], "failed")
        self.assertNotIn("qwen_", json.dumps(responses[0]))
        saved = self.saved_job(job)
        self.assertEqual((saved["failed_stage"], saved["error_code"]), ("cutout_review", "qwen_http_403"))
        self.assertEqual(saved["receipts"][step], sha256(data.getvalue()).hexdigest())
        self.assertEqual(self.model.call_count, 3)


class ProviderCacheTests(unittest.TestCase):
    def test_offline_probe_uses_metadata_only_and_expires_denials(self):
        # Replace both the import and transport. No provider package or key is needed.
        fake = SimpleNamespace(NoRedirect=object)
        client = SimpleNamespace(api_key="mock", base_url=daily_model.CLASSIC)
        error = HTTPError("https://example.invalid", 401, "private", {}, BytesIO(b"private"))
        opener = Mock()
        opener.open.side_effect = error
        with patch.dict(sys.modules, {"echoo_gateway.providers": fake}), \
                patch.object(daily_model, "_cache", None), \
                patch.object(daily_model, "provider", return_value=client), \
                patch.object(daily_model.urllib.request, "build_opener", return_value=opener), \
                patch.object(daily_model.time, "monotonic", return_value=100) as clock:
            self.assertEqual(daily_model.unavailable(), "qwen_http_401")
            request = opener.open.call_args.args[0]
            self.assertEqual(request.get_method(), "GET")
            self.assertIsNone(request.data)
            self.assertTrue(request.full_url.endswith("/api/v1/models"))
            opener.open.side_effect = OSError("private")
            clock.return_value = 114
            self.assertEqual(daily_model.unavailable(), "qwen_http_401")
            clock.return_value = 115
            self.assertEqual(daily_model.unavailable(), "qwen_unavailable")
            self.assertEqual(opener.open.call_count, 2)
            self.assertNotIn("private", repr(daily_model._cache))

    def test_identity_rotation_negative_ttl_and_runtime_rejection(self):
        first = SimpleNamespace(base_url=daily_model.CLASSIC, api_key="mock-A")
        second = SimpleNamespace(base_url=daily_model.CLASSIC, api_key="mock-B")
        third = SimpleNamespace(base_url="https://other.invalid", api_key="mock-B")
        with patch.object(daily_model, "_cache", None), \
                patch.object(daily_model, "provider", return_value=first) as provider, \
                patch.object(daily_model, "_probe", side_effect=["qwen_http_401", None, None, None, None]) as probe, \
                patch.object(daily_model.time, "monotonic", return_value=100) as clock:
            self.assertEqual(daily_model.unavailable(), "qwen_http_401")
            clock.return_value = 114
            self.assertEqual(daily_model.unavailable(), "qwen_http_401")
            self.assertEqual(probe.call_count, 1)
            provider.return_value = second
            self.assertIsNone(daily_model.unavailable())
            self.assertEqual(probe.call_count, 2)
            daily_model.record_rejection("qwen_http_429")
            clock.return_value = 143
            self.assertEqual(daily_model.unavailable(), "qwen_http_429")
            clock.return_value = 144
            self.assertIsNone(daily_model.unavailable())
            self.assertEqual(probe.call_count, 3)
            provider.return_value = third
            self.assertIsNone(daily_model.unavailable())
            self.assertEqual(probe.call_count, 4)
            clock.return_value = 204
            self.assertIsNone(daily_model.unavailable())
            self.assertEqual(probe.call_count, 5)
            self.assertNotIn("mock-", repr(daily_model._cache))


if __name__ == "__main__":
    unittest.main()
