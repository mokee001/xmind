import json
import unittest
from pathlib import Path
from unittest.mock import patch
from backend.five_pet_selector import solve

class ConfirmedSubsetTests(unittest.TestCase):
    def setUp(self):
        self.config = json.loads(Path('assets/templates/five_pet/layout.json').read_text())
    def photo(self, name, admission='pass'):
        return dict(image_id=name, source_asset_id=name, admission=admission,
                    face_complete=True, cut_edges=dict.fromkeys(['top','bottom','left','right'],False),
                    face_bbox=[0,0,1,1], target_bbox=[0,0,1,1], scores={}, pose='unknown')
    def test_identity_is_a_preference_in_version_030(self):
        self.assertEqual(self.config['version'], '0.3.0')
        for pairs, expected in [([], 1), ([dict(a='a', b='b', same_individual='same')], 2)]:
            facts = dict(upstream_state='ok', photos=[self.photo('a'), self.photo('b')], identity_pairs=pairs)
            with self.subTest(pairs=pairs), patch('backend.five_pet_selector.placement', return_value=True):
                plan = solve(self.config, facts)
                self.assertEqual(plan['state'], 'fallback')
                self.assertEqual(len(plan['assignments']), 2)
                self.assertEqual({item['photo_id'] for item in plan['assignments'].values()}, {'a', 'b'})
                self.assertEqual(plan['identity_used_as'], 'preference_only')
                self.assertEqual(plan['comparison_metrics']['same_pet_group_size'], expected)

    def test_unknown_photo_is_never_admitted(self):
        facts=dict(upstream_state='ok',photos=[self.photo('a','pending')])
        with patch('backend.five_pet_selector.placement',return_value=True):
            plan=solve(self.config,facts)
            self.assertEqual(plan['state'],'pending')
            self.assertEqual(plan['assignments'],{})
