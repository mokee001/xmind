"""Pixel, allocation and fallback regressions. No network, credentials or old plans."""
import base64
import copy
import json
import unittest
from unittest.mock import patch

import run

YELLOW = (255, 211, 15)
BLUE = (0, 87, 225)
GREEN = (31, 158, 43)
WHITE = (242, 242, 242)
CONFIG = json.loads((run.ROOT / 'config.json').read_text())


def fixture(key, color='YELLOW', pixels=lambda x, y: YELLOW, simple=False):
    data = b''.join(bytes((*pixels(x, y), 255)) for y in range(64) for x in range(64))
    region = dict(box=[.2, .2, .8, .8], subject_preserved=True, content_id='r1', decoration_suitable=False)
    fact = dict(admission='pass', reason='none', scene='nature', simple_background=simple, clarity=4,
                colors=[dict(name=color, strength=5, regions=[region])])
    return dict(id=key, fact=fact, native=dict(width=1600, height=1600, faces=[],
                text_bounds=[], pixels_rgba64=base64.b64encode(data).decode()))


def select(rows, config=CONFIG):
    return run.allocate(rows, run.build_candidates(rows, config), config)[0]


class ColorRegression(unittest.TestCase):
    def test_shaded_grass_cannot_vote_as_yellow_but_gold_can(self):
        grass = fixture('grass', simple=True, pixels=lambda x, y: (109, 107, 63))
        self.assertIsNone(select([grass]))
        self.assertFalse(run.background_options(grass, 'YELLOW', CONFIG))
        gold = fixture('gold', pixels=lambda x, y: (134, 110, 5))
        self.assertEqual(select([gold])['color'], 'YELLOW')

    def test_subordinate_yellow_is_not_a_yellow_subject(self):
        # Deliberately wrong high model score, with 31% yellow and dominant blue.
        bird = fixture('bird', pixels=lambda x, y: YELLOW if x < 20 else BLUE)
        bird['fact']['scene'] = 'pet'
        self.assertIsNone(select([bird]))
        # With only a small yellow accent the same dominant blue is valid.
        bird = fixture('bird', 'BLUE', lambda x,y: YELLOW if x < 9 else BLUE)
        bird['fact']['scene'] = 'pet'
        self.assertEqual(select([bird])['color'], 'BLUE')

    def test_strong_competing_color_even_below_target_area(self):
        mixed = fixture('mixed', pixels=lambda x, y: BLUE if 20 < x < 43 else YELLOW)
        self.assertIsNone(select([mixed]))
        good = fixture('accent', pixels=lambda x, y: BLUE if x < 6 else YELLOW)
        self.assertEqual(select([good])['color'], 'YELLOW')

    def test_neutral_background_does_not_cancel_a_clear_subject(self):
        row = fixture('lamp', pixels=lambda x, y: YELLOW if 22 < x < 42 else WHITE)
        self.assertEqual(select([row])['color'], 'YELLOW')
        strict = copy.deepcopy(CONFIG)
        strict['runtime']['minimum_color_fraction'] = .8
        self.assertIsNone(select([row], strict))
        row['fact']['colors'][0]['strength'] = 2
        self.assertIsNone(select([row]))

    def test_visible_edges_overrule_covered_middle(self):
        center = fixture('wrong-edges', simple=True, pixels=lambda x, y:
                         YELLOW if 16 <= x < 48 and 16 <= y < 48 else GREEN)
        self.assertEqual(run.background_options(center, 'YELLOW', CONFIG), [])

    def test_green_forest_cannot_be_a_yellow_background(self):
        trees = fixture('trees', simple=True, pixels=lambda x, y: YELLOW if (x + y) % 5 == 0 else GREEN)
        self.assertEqual(run.background_options(trees, 'YELLOW', CONFIG), [])

    def test_busy_matching_edges_are_rejected_even_after_model_approval(self):
        busy = fixture('busy', simple=True, pixels=lambda x, y: YELLOW if (x+y)%2 else (117,96,4))
        self.assertEqual(run.background_options(busy, 'YELLOW', CONFIG), [])

    def test_cannot_use_unclear_or_unapproved_landscape(self):
        for value in [None, False]:
            self.assertFalse(run.background_options(fixture('a', simple=value), 'YELLOW', CONFIG))
        row = fixture('b', simple=True)
        row['fact']['clarity'] = 3
        self.assertFalse(run.background_options(row, 'YELLOW', CONFIG))

    def test_background_is_checked_even_without_a_square_crop(self):
        city = fixture('city', simple=True)
        nature = fixture('horizon', simple=True)
        city['fact']['scene'] = 'urban'
        for row in [nature, city]: row['fact']['colors'][0]['regions'] = []
        rows = [fixture(str(i)) for i in range(9)]
        plan = select(rows+[city,nature])
        self.assertEqual(plan['background']['source_id'], 'horizon')
        self.assertEqual(len(plan['photos']), 9)
        self.assertEqual(select(rows+[city])['background']['source_id'], 'city')

    def test_reserve_a_different_source_if_ten_are_available(self):
        rows = [fixture(str(i), simple=i == 0) for i in range(10)]
        plan = select(rows)
        self.assertEqual(plan['background']['source_id'], '0')
        self.assertNotIn('0', [p['source_id'] for p in plan['photos']])

    def test_no_background_keeps_all_nine_valid_tiles(self):
        plan = select([fixture(str(i)) for i in range(9)])
        self.assertIsNone(plan['background'])
        style = run.fallback_style(plan, CONFIG)
        self.assertEqual(style['mode'], 'standard')
        self.assertEqual(len(style['background_gradient']), 3)
        self.assertFalse(style['tile_fills'])

    def test_each_shortage_level(self):
        for n in range(1, 9):
            plan = select([fixture(str(i)) for i in range(n)])
            style = run.fallback_style(plan, CONFIG)
            self.assertEqual(style['mode'], 'partial')
            self.assertEqual(len(plan['photos']), n)
            self.assertEqual(list(style['tile_fills']), [s['name'] for s in CONFIG['slots'][n:]])
            self.assertTrue(all(len(v)==7 for v in style['tile_fills'].values()))

    def test_abundant_family_wins_and_invalid_never_selected(self):
        rows = [fixture('y%d'%i) for i in range(8)]
        rows += [fixture('b%d'%i, 'BLUE', lambda x,y: BLUE) for i in range(9)]
        bad = fixture('unresolved')
        bad['fact']['admission'] = 'unknown'
        plan = select(rows+[bad])
        self.assertEqual(plan['color'], 'BLUE')
        self.assertEqual(len({p['source_id'] for p in plan['photos']}), 9)

    def test_no_duplicate_flat_scenery_even_with_different_ids(self):
        row = fixture('flat', simple=True)
        row['native']['width'] = 4000
        row['fact']['colors'][0]['regions'] = [
            dict(box=box, content_id=key, decoration_suitable=False, subject_preserved=True)
            for box, key in [([0,.2,.25,.8],'r1'),([.75,.2,1,.8],'r2')]]
        self.assertEqual(len(select([row])['photos']), 1)

    def test_zero_photos_and_failure_are_distinct(self):
        self.assertIsNone(select([]))
        self.assertFalse(run.has_unresolved([]))
        self.assertTrue(run.has_unresolved([{'id':'bad'}]))
        self.assertTrue(run.has_unresolved([{'fact':{'admission':'unknown'}}]))
        style = run.fallback_style(None, CONFIG)
        self.assertEqual(style['mode'],'empty')
        self.assertEqual(len(style['background_gradient']),3)
        self.assertIsNone(style['color_name'])
        self.assertFalse(style['tile_fills'])

    def test_gallery_scan_failure_cannot_return_empty(self):
        def fail(_, onerror, **kw): onerror(PermissionError(13, 'denied'))
        with patch.object(run.os, 'walk', fail):
            with self.assertRaisesRegex(run.PipelineFailure, 'gallery_scan_failed'):
                list(run.gallery_images(run.ROOT))

    def test_invalid_native_sample_does_not_become_an_empty_result(self):
        bad = fixture('bad')
        bad['native']['pixels_rgba64'] = ''
        with self.assertRaisesRegex(run.PipelineFailure, 'native_pixel_evidence_invalid'):
            select([bad])


if __name__ == '__main__':
    unittest.main()
