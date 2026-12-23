"""Pet Park recovery through the real HTTP and model adapters, with no network."""

import json
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

if __package__:
    from . import test_petpark as fixtures
else:
    import test_petpark as fixtures


routes = fixtures.routes


def reply(data, reason="stop", refusal=None):
    content = data if isinstance(data, str) else json.dumps(data)
    return {"choices": [{"finish_reason": reason, "message": {
        "content": content, "refusal": refusal,
    }}]}


def selection(count, usable):
    return reply(fixtures.PetParkTests.sample(count, usable))


BAD = reply('{"photos":[')
PASS = reply({"status": "pass"})


class PetRecoveryTests(unittest.TestCase):
    # Reuse the synthetic authenticated gateway without inheriting its tests or
    # stubbing _model. The provider boundary is the only mock during a request.
    advance = fixtures.PetParkTests.advance
    review = fixtures.PetParkTests.review

    def setUp(self):
        self.post = Mock()
        provider = SimpleNamespace(api_key="offline", _post=self.post)
        with patch.object(routes, "QwenProvider", return_value=provider):
            fixtures.PetParkTests.setUp(self)

    def request_start(self, count, responses):
        self.pool[:] = [
            dict(sha256=f"{i:064x}", tags=["local_pets"], path=self.path, quality=1)
            for i in range(count)
        ]
        self.post.side_effect = responses
        return self.client.post(routes.ROUTE, json={"device_id": "screen"})

    def start(self, count, responses):
        result = self.request_start(count, responses)
        self.assertEqual(result.status_code, 200, result.text)
        state = result.json()
        self.url = routes.ROUTE + "/" + state["job_id"]
        return state

    def reviewed(self, state):
        result = self.review(state, fixtures.image())
        self.assertEqual(result.status_code, 200, result.text)
        return result.json()

    def publish(self):
        return self.client.post(self.url + "/artwork", content=fixtures.image((1800, 2400)))

    def assert_same_inputs(self, index, count):
        # Skip any retry-specific text instruction. The alias/image pairs
        # must remain in the same order.
        def inputs(call):
            return call.args[0]["messages"][0]["content"][1:]

        first, retry = map(inputs, self.post.call_args_list[index:index + 2])
        self.assertEqual(first, retry)
        self.assertEqual(sum(item["type"] == "image_url" for item in first), count)

    def test_retry_second_batch_once_preserves_first_mask_and_cursor(self):
        state = self.start(12, [selection(8, 1), PASS, BAD, selection(4, 4), *[PASS] * 4])
        first = state["next"]["photo_id"]
        state = self.advance(self.reviewed(state))
        self.assertEqual(state["retained_ids"], [first])
        self.assertEqual(state["scanned_count"], 12)
        self.assert_same_inputs(2, 4)
        self.assertEqual(self.client.post(self.url + "/advance/1").json(), state)
        self.assertEqual(self.post.call_count, 4)
        for _ in range(4):
            self.assertNotEqual(state["next"]["photo_id"], first)
            state = self.reviewed(state)
        self.assertEqual(state["state"], "standard")
        self.assertIn(first, self.publish().json()["photoIDs"])
        self.assertEqual(self.post.call_count, 8)

    def test_missing_alias_rechecked_without_positional_guessing(self):
        state = self.start(2, [selection(1, 1), selection(2, 0)])
        self.assert_same_inputs(0, 2)
        self.assertEqual(self.post.call_count, 2)
        self.assertEqual(state["state"], "no_eligible")
        self.assertNotIn("next", state)

    def test_unambiguous_wrapper_uses_no_additional_call(self):
        raw = json.dumps(fixtures.PetParkTests.sample(1, 1))
        state = self.start(1, [reply("```json\n" + raw + "\n```"), PASS])
        self.assertEqual(self.reviewed(state)["state"], "fallback")
        self.assertEqual(self.post.call_count, 2)

    def test_duplicate_status_never_overrides_negative_decision(self):
        state = self.start(1, [selection(1, 1), reply('{"status":"fail","status":"pass"}'),
                               reply({"status":"fail"})])
        self.assertEqual(self.reviewed(state)["state"], "no_eligible")
        self.assertEqual(self.post.call_count, 3)
        self.assertEqual(self.publish().status_code, 422)

    def test_bad_hard_fields_retry_but_explicit_unknown_remains_unknown(self):
        for change in ({"cut_edges":{"left":False}}, {"face_complete":1},
                       {"target_bbox":"invalid"}, {"admission":"ok"}):
            self.post.reset_mock()
            bad = reply(dict(photos=[fixtures.animal(1, **change)]))
            uncertain = reply(dict(photos=[fixtures.animal(1, face_complete=None)]))
            self.assertEqual(self.start(1, [bad, uncertain])["state"], "pending")
            self.assertEqual(self.post.call_count, 2)

    def test_time_budget_shared_between_attempts(self):
        with patch.object(routes, "time", SimpleNamespace(monotonic=Mock(side_effect=[0, 0, 151]))):
            self.post.side_effect = [BAD, selection(1, 1)]
            with self.assertRaises(routes._MalformedReply):
                routes._model(SimpleNamespace(_post=self.post), routes.ORIGINAL_PROMPT, [("p1", b"")])
        self.assertEqual(self.post.call_count, 1)
        with patch.object(routes, "time", SimpleNamespace(monotonic=Mock(side_effect=[0, 0, 100]))):
            self.post.side_effect = [BAD, selection(1, 1)]
            routes._model(SimpleNamespace(_post=self.post), routes.ORIGINAL_PROMPT, [("p1", b"")])
        self.assertEqual(self.post.call_args.kwargs["timeout"], 60)
        self.assertEqual(self.post.call_args.kwargs["total_timeout"], 60)

    def test_two_bad_selections_leave_gap_and_continue_to_five(self):
        state = self.start(17, [selection(8, 4), *[PASS] * 4, BAD, BAD, selection(1, 1), PASS])
        kept = set()
        for _ in range(4):
            kept.add(state["next"]["photo_id"])
            state = self.reviewed(state)
        state = self.advance(state)
        self.assertEqual((state["state"], state["scanned_count"]), ("more", 16))
        self.assertEqual(set(state["retained_ids"]), kept)
        self.assertEqual(self.post.call_count, 7)
        self.assertEqual(self.publish().status_code, 422)
        state = self.reviewed(self.advance(state))
        self.assertEqual(state["state"], "standard")
        self.assertEqual(self.post.call_count, 9)
        ids = set(self.publish().json()["photoIDs"])
        self.assertTrue(kept < ids)
        self.assertEqual(len(ids), 5)

    def test_bad_final_batch_cannot_turn_one_photo_into_fallback(self):
        state = self.start(9, [selection(8, 1), PASS, BAD, BAD])
        self.assertEqual(self.reviewed(state)["state"], "more")
        self.assertEqual(self.client.post(self.url + "/advance/1").status_code, 503)
        self.assertEqual(self.post.call_count, 4)
        self.assertEqual(self.publish().status_code, 422)
        self.assertFalse(self.saved)

    def test_mixed_content_and_alias_errors_share_one_retry_budget(self):
        # Parsing and validating the same batch must not each spend a retry.
        self.assertEqual(self.request_start(2, [BAD, selection(1, 1)]).status_code, 503)
        self.assertEqual(self.post.call_count, 2)
        self.assertFalse(self.saved)

    def test_bad_earlier_batch_still_blocks_short_layout_after_last_review(self):
        state = self.start(9, [BAD, BAD, selection(1, 1), PASS])
        state = self.advance(state)
        self.assertEqual(self.review(state, fixtures.image()).status_code, 503)
        self.assertEqual(self.publish().status_code, 422)
        self.assertFalse(self.saved)

    def test_bad_review_retries_same_subject_then_uses_spare(self):
        state = self.start(6, [selection(6, 6), BAD, BAD, BAD, PASS, *[PASS] * 4])
        missing = state["next"]["photo_id"]
        state = self.reviewed(state)
        self.assert_same_inputs(1, 1)
        self.assertNotIn(missing, state["retained_ids"])
        for _ in range(5):
            self.assertNotEqual(state["next"]["photo_id"], missing)
            state = self.reviewed(state)
        self.assert_same_inputs(3, 1)
        self.assertEqual(self.post.call_count, 9)
        self.assertEqual(state["state"], "standard")
        self.assertNotIn(missing, self.publish().json()["photoIDs"])

    def test_unresolved_review_cannot_publish_partial_artwork(self):
        state = self.start(2, [selection(2, 2), PASS, BAD, BAD])
        state = self.reviewed(state)
        self.assertEqual(self.review(state, fixtures.image()).status_code, 503)
        self.assertEqual(self.post.call_count, 4)
        self.assertEqual(self.publish().status_code, 422)
        self.assertFalse(self.saved)

    def test_no_replay_of_incomplete_refused_or_provider_requests(self):
        for bad in [reply("bad", refusal="declined"), reply("bad", reason="length"),
                    reply("bad", reason="content_filter"), {"choices": []},
                    routes.ProviderError("qwen_auth"), routes.ProviderError("qwen_timeout")]:
            with self.subTest(error=bad):
                self.post.reset_mock()
                self.assertEqual(self.request_start(1, [bad, selection(1, 1)]).status_code, 503)
                self.assertEqual(self.post.call_count, 1)
