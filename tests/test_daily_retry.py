"""Check explicit fresh-task retries with synthetic photos, never a live provider."""

from datetime import datetime, timedelta, timezone
import json
import sys
from types import SimpleNamespace
from unittest.mock import Mock, patch
import unittest

from PIL import Image

if __package__:
    from . import test_daily_readiness as r
else:
    import test_daily_readiness as r

from backend import daily_template_routes as routes


class ResponseClassificationTests(unittest.TestCase):
    def test_refusal_truncation_and_incomplete_have_distinct_safe_codes(self):
        client = Mock()
        models = SimpleNamespace(QWEN_MODEL="offline")
        image = Image.new("RGB", (32, 32), "red")
        cases = [("length", None, "model_response_truncated"),
                 ("content_filter", None, "model_refusal"),
                 ("stop", "private response", "model_refusal"),
                 ("unknown", None, "model_response_incomplete")]
        with patch.dict(sys.modules, {"echoo_gateway.models": models}), \
                patch.object(routes.daily_model, "provider", return_value=client):
            for finish, refusal, expected in cases:
                with self.subTest(reason=finish):
                    client._post.return_value = {"choices": [{"finish_reason": finish,
                        "message": {"refusal": refusal, "content": '{"usable":true}'}}]}
                    with self.assertRaises(ValueError) as error:
                        routes.model_call("offline test", image)
                    self.assertEqual(routes.daily_model.reason(error.exception), expected)
            self.assertEqual(client._post.call_count, len(cases))


class RetryTests(unittest.TestCase):
    setUp = r.ReadinessTests.setUp
    photos = r.ReadinessTests.photos
    advance = r.ReadinessTests.advance
    start = r.ReadinessTests.start
    saved_job = r.ReadinessTests.saved_job

    def fail_after_analysis(self):
        self.photos(3)
        self.model.side_effect = [
            {"items": [r.fact(index=i) for i in range(3)]}, RuntimeError("qwen_http_503")]
        job = self.advance(self.advance(self.start(r.ABSTRACT)))
        self.assertEqual(job["state"], "failed")
        self.assertEqual(self.saved_job(job)["failed_stage"], "refinement")
        return job

    def test_retry_uses_current_scope_and_only_analyzes_new_photos(self):
        old = self.fail_after_analysis()
        self.photos(4)
        self.pool = self.pool[4:]
        self.pool.reverse()
        job = self.start(r.ABSTRACT, "new")
        self.assertEqual(job["completed_count"], 2)
        self.assertNotEqual(job["job_id"], old["job_id"])
        self.model.side_effect = [r.fact()]
        saved = self.saved_job(self.advance(job))
        self.assertEqual(saved["index"], 3)
        self.assertEqual(self.model.call_count, 3)
        self.assertEqual(set(saved["facts"]), {row["sha256"] for row in self.pool})
        self.assertEqual(saved["selected"], [])
        self.assertEqual(self.start(r.ABSTRACT), old)

    def test_failed_job_cannot_supply_other_accounts_requests_expired_or_changed_packages(self):
        old = self.fail_after_analysis()
        before = self.saved_job(old)
        for variant in ("account", "source", "expired", "version", "success"):
            doc = json.loads(json.dumps(before))
            if variant == "account":
                doc["account"] = "other"
            if variant == "source":
                doc["request"]["selection_sources"] = ["album:limited"]
            if variant == "expired":
                doc["created_at"] = (datetime.now(timezone.utc)-timedelta(hours=2)).isoformat()
            if variant == "version":
                doc["version"] = "old"
            if variant == "success":
                doc["state"] = "completed"
            routes.write_json(self.root/"daily-template-jobs"/old["job_id"]/"job.json", doc)
            self.assertEqual(self.start(r.ABSTRACT, variant)["completed_count"], 0, variant)

    def test_legacy_missing_response_not_ranked_again(self):
        old = self.fail_after_analysis()
        doc = self.saved_job(old)
        doc["error_code"] = "model_response_incomplete"
        missing = doc["choices"]["1"][doc["attempt"]]["photo_id"]
        routes.write_json(self.root/"daily-template-jobs"/old["job_id"]/"job.json", doc)
        job = self.start(r.ABSTRACT, "new")
        self.assertEqual(job["completed_count"], 3)
        self.assertEqual(self.saved_job(job)["facts"][missing]["admission"], "unknown")
        self.model.side_effect = [{"kind":"object", "usable":False}]
        self.assertFalse(any(c["photo_id"] == missing for group in
                             self.saved_job(self.advance(job))["choices"].values() for c in group))

    def test_changed_source_bytes_cannot_inherit_analysis(self):
        self.fail_after_analysis()
        (self.root/"test-0.png").write_bytes((self.root/"test-1.png").read_bytes())
        request = dict(device_id="test-device", selection_contract="contract",
                       daily_template=r.ABSTRACT, task_id="new")
        self.assertEqual(self.client.post(routes.ROUTE, json=request, headers=self.headers).status_code, 422)
        self.assertEqual(self.model.call_count, 2)
