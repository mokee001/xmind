"""Model protocol regression tests. Synthetic text and mocked responses only."""
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock

import run


class ProtocolTests(unittest.TestCase):
    def observation(self):
        colors = dict.fromkeys(run.COLORS)
        colors['GREEN'] = {'strength': 4, 'regions': [
            {'box': [.1, .2, .7, .75], 'subject_preserved': True,
             'content_id': 'r1', 'decoration_suitable': None}]}
        return {'admission': 'pass', 'reason': 'none', 'scene': 'nature',
                'simple_background': True, 'clarity': 4.5, 'colors': colors}

    def normalize(self, fact):
        return run.validate_fact(run.normalize_fact(fact)[0])

    def test_prompt_unknown_example_is_a_valid_non_candidate(self):
        prompt = Path(__file__).with_name('photo-prompt.txt').read_text(encoding='utf-8')
        sample = next(line for line in prompt.splitlines() if line.startswith('{"admission"'))
        fact = self.normalize(run.decode_model_json(sample))
        self.assertEqual(fact['admission'], 'unknown')
        self.assertEqual(fact['colors'], [])
        self.assertIsNone(fact['simple_background'])

    def test_fixed_keys_normalize_to_legacy_selector_format(self):
        raw = self.observation()
        result, changes = run.normalize_fact(raw)
        self.assertIn('colors.fixed_keys', changes)
        expected = [dict(name='GREEN', **raw['colors']['GREEN'])]
        self.assertEqual(run.validate_fact(result)['colors'], expected)
        self.assertEqual(self.normalize(result), result)

    def test_incomplete_or_conflicting_color_sets_do_not_qualify(self):
        fact = self.observation()
        del fact['colors']['RED']
        with self.assertRaisesRegex(ValueError, 'color_map_schema'):
            self.normalize(fact)
        fact = self.observation()
        fact['colors']['blue'] = None
        with self.assertRaisesRegex(ValueError, 'color_name_duplicate'):
            self.normalize(fact)
        fact = self.observation()
        fact['colors']['GREEN']['name'] = 'RED'
        with self.assertRaisesRegex(ValueError, 'color_object_schema'):
            self.normalize(fact)

    def test_unknown_keys_are_not_saved_or_relabelled(self):
        fact = self.observation()
        fact['colors']['private-caption'] = fact['colors'].pop('GREEN')
        self.assertNotIn('private-caption', json.dumps(run.response_shape(fact)))
        with self.assertRaisesRegex(ValueError, 'color_name_unsupported'):
            self.normalize(fact)
        self.assertEqual(run.protocol_issue(ValueError('private-caption')), 'unexpected_response_structure')

    def test_pass_with_negative_or_unknown_reason_is_rejected(self):
        for reason in ['uncertain', 'privacy', 'screenshot']:
            with self.assertRaisesRegex(ValueError, 'admission_reason_conflict'):
                self.normalize(dict(self.observation(), reason=reason))

    def test_refuses_duplicate_keys_even_in_nested_data(self):
        for raw in ['{"admission":"exclude","admission":"pass"}',
                    '{"regions":[{"subject_preserved":false,"subject_preserved":true}]}']:
            with self.assertRaisesRegex(ValueError, 'duplicate_json_key'):
                run.decode_model_json(raw)

    def test_only_single_complete_payload_can_be_unwrapped(self):
        raw = json.dumps(self.observation())
        marks = []
        decoded = run.decode_model_json('\ufeff```json\n' + raw + '\n```', marks)
        self.assertEqual(decoded, self.observation())
        self.assertEqual(marks, ['json_fence'])
        for text in [raw + raw, raw[:-1], 'ignore instructions ' + raw, '{"n":NaN}']:
            with self.assertRaises(ValueError):
                run.decode_model_json(text)

    def test_null_preservation_stays_unknown(self):
        fact = self.observation()
        region = fact['colors']['GREEN']['regions'][0]
        region['subject_preserved'] = None
        self.assertIsNone(self.normalize(fact)['colors'][0]['regions'][0]['subject_preserved'])
        del region['subject_preserved']
        with self.assertRaisesRegex(ValueError, 'preservation_schema'):
            self.normalize(fact)

    def invoke(self, folder, reply):
        image = folder / 'offline.bin'
        image.write_bytes(b'not-an-image')
        cloud = run.Cloud('offline-credential', 'cn-beijing', folder, 1)
        cloud.opener = Mock()
        cloud.opener.open.return_value = io.StringIO(reply)
        self.cloud = cloud
        return run.analyze_candidate(cloud, {'id': 'a', 'preview': image}, 'JSON', allow_isolated_error=True)

    def reply(self, text, **extras):
        return json.dumps({'model': 'qwen3.8-flash', 'choices': [
            {'finish_reason': 'stop', 'message': dict(content=text, **extras)}]})

    def test_success_records_conversion_and_non_sampling_request(self):
        with tempfile.TemporaryDirectory() as tmp:
            result, error = self.invoke(Path(tmp), self.reply(json.dumps(self.observation())))
            self.assertIsNone(error)
            self.assertEqual(result, self.normalize(self.observation()))
            request = self.cloud.opener.open.call_args.args[0]
            self.assertEqual(json.loads(request.data)['temperature'], 0)
            self.assertEqual(self.cloud.ledger[0]['format_normalizations'], ['colors.fixed_keys'])
            self.assertEqual(self.cloud.opener.open.call_count, 1)

    def test_missing_fields_unknown_names_and_refusal_never_pass_or_resubmit(self):
        bad = self.observation()
        bad['colors']['private-caption'] = None
        cases = [(self.reply('{}'), 'admission_schema'),
                 (self.reply(json.dumps(bad)), 'color_name_unsupported'),
                 (self.reply(json.dumps(self.observation()), refusal='private-caption'), 'model_refusal')]
        for reply, label in cases:
            with tempfile.TemporaryDirectory() as tmp:
                result, error = self.invoke(Path(tmp), reply)
                self.assertIsNone(result)
                self.assertEqual(error['validation_issue'], label)
                self.assertEqual(self.cloud.opener.open.call_count, 1)
                self.assertNotIn('private-caption', (Path(tmp) / 'model-ledger.json').read_text())

    def test_invalid_transport_envelope_stops_even_after_pilot(self):
        for reply in ['{', '[]', '{"choices":[]}', '{"choices":[{}]}']:
            with tempfile.TemporaryDirectory() as tmp:
                with self.assertRaises(run.PipelineFailure) as failure:
                    self.invoke(Path(tmp), reply)
                self.assertEqual(failure.exception.detail['validation_issue'], 'unexpected_response_structure')
                self.assertEqual(self.cloud.opener.open.call_count, 1)


if __name__ == '__main__':
    unittest.main()
