import unittest
from backend.pet_candidate_pool import select_pet_candidates, record_pet_usage

class PoolTests(unittest.TestCase):
    def rows(self, n=30):
        return [{'sha256': f'{i:064x}', 'quality': 1+i/30, 'creationTime': i} for i in range(n)]
    def test_full_pool_not_first_eight(self):
        rows=self.rows(); picked=select_pet_candidates(rows, seed='a')
        self.assertEqual(len(picked),8)
        self.assertTrue(any(row not in rows[:8] for row in picked))
        self.assertEqual(len({r['sha256'] for r in picked}),8)
    def test_successful_usage_rotates(self):
        rows=self.rows(); first=select_pet_candidates(rows,seed='a')
        history=record_pet_usage({},[r['sha256'] for r in first],1)
        second=select_pet_candidates(rows,history,seed='a')
        self.assertFalse({r['sha256'] for r in first}&{r['sha256'] for r in second})
    def test_small_pool_and_determinism(self):
        rows=self.rows(3)
        self.assertEqual(select_pet_candidates(rows,seed='x'),select_pet_candidates(rows,seed='x'))
        self.assertEqual(len(select_pet_candidates(rows+rows)),3)
    def test_duplicate_assignment_counts_once(self):
        self.assertEqual(record_pet_usage({},['x','x'],1)['x']['count'],1)

if __name__=='__main__': unittest.main()
