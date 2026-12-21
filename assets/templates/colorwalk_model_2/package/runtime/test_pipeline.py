"""Offline regression checks. Never upload photos or call a model."""
import copy
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch
import urllib.error

import run


class Rules(unittest.TestCase):
    def fact(self):
        return {'admission': 'pass', 'reason': 'none', 'scene': 'object', 'simple_background': False,
                'clarity': 4, 'colors': [{'name': 'BLUE', 'strength': 4, 'regions': [
                    {'box': [.2, .2, .6, .6], 'subject_preserved': True, 'content_id': 'a', 'decoration_suitable': True}]}]}

    def test_strict_model_schema_and_unknown(self):
        fact = self.fact()
        self.assertEqual(run.validate_fact(fact), fact)
        unknown = copy.deepcopy(fact); unknown['colors'][0]['regions'][0]['subject_preserved'] = None
        self.assertIsNone(run.validate_fact(unknown)['colors'][0]['regions'][0]['subject_preserved'])
        bad = copy.deepcopy(fact); del bad['clarity']
        with self.assertRaises(ValueError): run.validate_fact(bad)
        bad = copy.deepcopy(fact); bad['colors'][0]['regions'][0]['box'][2] = float('nan')
        with self.assertRaises(ValueError): run.validate_fact(bad)
        bad = copy.deepcopy(fact); bad['colors'][0]['regions'].append(copy.deepcopy(bad['colors'][0]['regions'][0]))
        with self.assertRaises(ValueError): run.validate_fact(bad)

    def test_square_preserves_region_with_zoom_limit(self):
        box = run.square_crop([.1, .2, .6, .8], 1200, 1600, 1.25)
        self.assertIsNotNone(box)
        self.assertAlmostEqual((box[2] - box[0]) * 1200, (box[3] - box[1]) * 1600)
        self.assertGreaterEqual((box[2] - box[0]) * 1200, 1200 / 1.25)
        self.assertIsNone(run.square_crop([0, 0, 1, 1], 1200, 1600, 1.25))

    def test_faces_are_not_partially_clipped(self):
        self.assertFalse(run.faces_preserved([0, 0, .5, .5], [[.4, .4, .7, .7]]))
        self.assertTrue(run.faces_preserved([0, 0, .8, .8], [[.4, .4, .7, .7]]))
        self.assertTrue(run.faces_preserved([0, 0, .3, .3], [[.4, .4, .7, .7]]))

    def test_joint_allocation_prefers_distinct_originals(self):
        pool = [{'source_id': 's%d' % i, 'box': [0, 0, .4, .4], 'content_id': 'a', 'score': 1} for i in range(10)]
        # A very high-scoring extra area must not displace a distinct source.
        pool.append({'source_id': 's1', 'box': [.6, .6, 1, 1], 'content_id': 'b', 'score': 100})
        value = run.allocate_grid(pool, {'source_id': 's0', 'box': [0, 0, .4, .4]}, .55)
        self.assertEqual(value[0], 9)
        self.assertEqual(len({c['source_id'] for c in value[2]}), 9)
        self.assertNotIn('s0', {c['source_id'] for c in value[2]})

    def test_different_content_regions_fallback(self):
        boxes = [[0, 0, .4, .4], [.6, 0, 1, .4], [.3, .6, .7, 1]]
        pool = [{'source_id': 's%d' % i, 'box': box, 'content_id': content, 'score': 1}
                for i in range(3) for box, content in zip(boxes, ['a', 'b', 'c'])]
        value = run.allocate_grid(pool, {'source_id': 'background', 'box': [0, 0, 1, 1]}, .55)
        self.assertEqual(value[0], 3)
        self.assertEqual(len(value[2]), 9)
        pool[-1]['content_id'] = 'b'
        self.assertIsNone(run.allocate_grid(pool, {'source_id': 'background', 'box': [0, 0, 1, 1]}, .55))

    def test_same_area_cannot_fill_missing_cells(self):
        pool = [{'source_id': 's%d' % i, 'box': [0, 0, 1, 1], 'content_id': 'a', 'score': 1} for i in range(8)]
        pool.append(dict(pool[-1], content_id='b'))
        self.assertIsNone(run.allocate_grid(pool, {'source_id': 'background', 'box': [0, 0, 1, 1]}, .55))

    def test_background_reuse_checks_visible_outer_content(self):
        self.assertEqual(run.background_visible_overlap([0, 0, 1, 1], [.2, .2, .8, .8]), 0)
        self.assertAlmostEqual(run.background_visible_overlap([0, 0, 1, 1], [0, 0, 1, 1]), 1)

    def test_color_measured_in_selected_area(self):
        pixels = bytes([0, 90, 255, 255] * 4096)
        fraction, rgb = run.pixel_evidence(pixels, [0, 0, 1, 1], 'BLUE')
        self.assertEqual(fraction, 1)
        self.assertEqual(rgb, [0, 90, 255])
        self.assertEqual(run.pixel_evidence(pixels, [0, 0, 1, 1], 'RED')[0], 0)
        self.assertEqual(len(run.card_color([{'rgb': [0, 90, 200]}] * 9)), 7)

    def test_http_error_is_explicit_and_never_retried(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary); image = root / 'sample.jpg'; image.write_bytes(b'offline-test-only')
            cloud = run.Cloud('dummy-test-credential', 'cn-beijing', root, 2)
            cloud.opener = Mock()
            cloud.opener.open.side_effect = urllib.error.HTTPError(cloud.url, 401, 'test', {}, io.BytesIO(b'private-do-not-log'))
            with self.assertRaises(run.PipelineFailure) as caught:
                cloud.call('photo1', 'photo', 'JSON', image, run.validate_fact)
            self.assertEqual(caught.exception.code, 'model_http_error')
            self.assertEqual(cloud.opener.open.call_count, 1)
            with self.assertRaises(run.PipelineFailure): cloud.call('photo1', 'photo', 'JSON', image, run.validate_fact)
            self.assertEqual(cloud.opener.open.call_count, 1)
            saved = (root / 'model-ledger.json').read_text()
            self.assertNotIn('dummy-test-credential', saved)
            self.assertNotIn('private-do-not-log', saved)
            self.assertEqual(json.loads(saved)[0]['http_status'], 401)

    def test_network_unknown_stays_unknown(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary); image = root / 'sample.jpg'; image.write_bytes(b'offline-test-only')
            cloud = run.Cloud('dummy-test-credential', 'cn-beijing', root, 2)
            cloud.opener = Mock(); cloud.opener.open.side_effect = TimeoutError()
            with self.assertRaises(run.PipelineFailure): cloud.call('photo1', 'photo', 'JSON', image, run.validate_fact)
            self.assertEqual(cloud.ledger[0]['status'], 'submitted_unknown')
            self.assertEqual(cloud.opener.open.call_count, 1)

    def test_review_unknown_not_passed(self):
        fact = run.validate_review({'theme_coherent': None, 'crop_problem': False, 'background_cluttered': False, 'header_legible': True})
        self.assertIsNone(fact['theme_coherent'])
        with self.assertRaises(ValueError): run.validate_review({'theme_coherent': True})

    def test_native_error_survives_sdk_line_prefix(self):
        result = Mock(returncode=2, stdout='', stderr='SDK warning without newline NATIVE_FAILED: domain=com.apple.Vision code=8\n')
        with patch.object(run.subprocess, 'run', return_value=result):
            with self.assertRaises(run.PipelineFailure) as caught: run.run_native('/unused-native', 'analyze', 'unused')
        self.assertEqual(caught.exception.detail['native_error'], 'NATIVE_FAILED: domain=com.apple.Vision code=8')

    def test_numeric_scores_are_not_artificially_integer_only(self):
        fact = self.fact(); fact['clarity'] = 3.5; fact['colors'][0]['strength'] = 4.0
        self.assertEqual(run.validate_fact(fact)['clarity'], 3.5)
        fact['clarity'] = True
        with self.assertRaises(ValueError): run.validate_fact(fact)

    def test_region_ids_are_labels_and_unknown_decoration_is_optional(self):
        fact = self.fact(); region = fact['colors'][0]['regions'][0]
        region['content_id'] = 'r4'; region['decoration_suitable'] = None
        self.assertEqual(run.validate_fact(fact)['colors'][0]['regions'][0]['content_id'], 'r4')
        del region['decoration_suitable']
        with self.assertRaises(ValueError): run.validate_fact(fact)

    def test_empty_regions_add_no_candidates(self):
        fact = self.fact(); fact['colors'][0]['regions'] = []
        self.assertEqual(run.validate_fact(fact)['colors'][0]['regions'], [])

    def test_format_normalization_never_fills_missing_positive_evidence(self):
        fact = self.fact(); fact['scene'] = 'Pets'; fact['admission'] = ' PASS '
        region = fact['colors'][0]['regions'][0]
        region['subject_preserved'] = 'true'; region['content_id'] = ' R4 '
        normalized, changes = run.normalize_fact(fact)
        self.assertEqual(normalized['scene'], 'pet')
        self.assertTrue(normalized['colors'][0]['regions'][0]['subject_preserved'])
        self.assertIn('admission', changes)
        del fact['admission']
        normalized, _ = run.normalize_fact(fact)
        with self.assertRaises(ValueError): run.validate_fact(normalized)
        self.assertNotIn('admission', normalized)

    def test_schema_failure_has_safe_field_issue_without_reply_body(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary); image = root / 'sample.jpg'; image.write_bytes(b'offline-test-only')
            cloud = run.Cloud('dummy-test-credential', 'cn-beijing', root, 2)
            cloud.opener = Mock()
            fact = self.fact(); fact['admission'] = 'private-free-text-never-log'
            response = {'model': 'qwen3.8-flash', 'choices': [{'finish_reason': 'stop', 'message': {'content': json.dumps(fact)}}]}
            cloud.opener.open.return_value = io.StringIO(json.dumps(response))
            with self.assertRaises(run.PipelineFailure) as caught: cloud.call('photo1', 'photo', 'JSON', image, run.validate_fact)
            self.assertEqual(caught.exception.detail['validation_issue'], 'admission_schema')
            saved = (root / 'model-ledger.json').read_text()
            self.assertNotIn('private-free-text-never-log', saved)
            self.assertEqual(cloud.ledger[0]['response_shape']['fields']['admission'], 'str')
            self.assertEqual(cloud.opener.open.call_count, 1)

    def test_neutral_observation_is_valid_but_not_a_chromatic_candidate(self):
        import base64
        fact = self.fact(); fact['colors'][0]['name'] = 'BLACK'
        self.assertEqual(run.validate_fact(fact)['colors'][0]['name'], 'BLACK')
        row = {'id': 'dog', 'fact': fact, 'native': {'width': 1000, 'height': 1000, 'faces': [],
               'pixels_rgba64': base64.b64encode(bytes([0, 0, 0, 255] * 4096)).decode()}}
        config = {'runtime': {'extra_zoom_max': 1.25, 'minimum_tile_pixels': 470, 'minimum_color_fraction': .16}}
        self.assertTrue(all(not pool for pool in run.build_candidates([row], config).values()))

    def test_duplicate_and_unknown_names_have_distinct_diagnostics(self):
        fact = self.fact(); fact['colors'].append(copy.deepcopy(fact['colors'][0]))
        with self.assertRaisesRegex(ValueError, 'color_name_duplicate'): run.validate_fact(fact)
        fact = self.fact(); fact['colors'][0]['name'] = 'invented-private-caption'
        with self.assertRaisesRegex(ValueError, 'color_name_unsupported'): run.validate_fact(fact)
        self.assertNotIn('invented-private-caption', json.dumps(run.response_shape(fact)))

    def test_negative_aliases_never_create_positive_admission(self):
        fact = self.fact(); fact['admission'] = 'rejected'
        normalized, _ = run.normalize_fact(fact)
        self.assertEqual(run.validate_fact(normalized)['admission'], 'exclude')
        fact['admission'] = 'accepted'
        normalized, _ = run.normalize_fact(fact)
        with self.assertRaises(ValueError): run.validate_fact(normalized)

    def test_isolated_schema_error_has_no_fact_and_no_retry_after_pilot(self):
        cloud = Mock(); cloud.call.side_effect = run.PipelineFailure('model_response_invalid', {'validation_issue': 'admission_schema'})
        fact, error = run.analyze_candidate(cloud, {'id': 'source', 'preview': 'unused'}, 'JSON', allow_isolated_error=True)
        self.assertIsNone(fact); self.assertEqual(error['status'], 'unknown_response_invalid')
        self.assertEqual(cloud.call.call_count, 1)

    def test_pilot_and_network_errors_still_stop(self):
        row = {'id': 'source', 'preview': 'unused'}
        for code, detail, allowed in [('model_response_invalid', {'validation_issue': 'admission_schema'}, False),
                                      ('model_http_error', {'http_status': 401}, True),
                                      ('model_submitted_unknown', {}, True),
                                      ('model_response_invalid', {'validation_issue': 'unexpected_response_structure'}, True)]:
            cloud = Mock(); cloud.call.side_effect = run.PipelineFailure(code, detail)
            with self.assertRaises(run.PipelineFailure): run.analyze_candidate(cloud, row, 'JSON', allow_isolated_error=allowed)
            self.assertEqual(cloud.call.call_count, 1)


if __name__ == '__main__':
    unittest.main()
