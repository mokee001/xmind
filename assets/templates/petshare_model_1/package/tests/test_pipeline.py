import copy
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'src'))
import pipeline


class PipelineChecks(unittest.TestCase):
    def setUp(self):
        self.config=pipeline.load(pipeline.ROOT/'config/template.json')

    def test_selection_considers_later_candidates_and_is_order_independent(self):
        pool=[{'id':name,'compositionScore':score,'head':{'eyeTiltDegrees':0}} for name,score in [('weak',1),('best',100),('next',99)]]
        slots=[{'id':'a','rotation':0},{'id':'b','rotation':10}]
        first=pipeline.assign(pool,slots,42)
        second=pipeline.assign(list(reversed(pool)),slots,42)
        self.assertEqual([(i,c['id']) for i,c in first],[(i,c['id']) for i,c in second])
        self.assertEqual({c['id'] for _,c in first},{'best','next'})

    def test_duplicate_files_cannot_fill_two_slots(self):
        pose={key:{'x':x,'y':y,'confidence':.9} for key,x,y in [('leftEarTop',.25,.8),('rightEarTop',.65,.8),('leftEye',.35,.7),('rightEye',.55,.7),('nose',.45,.65),('neck',.45,.4)]}
        row={'id':'same-file-hash','status':'decoded','relativePath':'first.heic','width':1000,'height':1600,'animals':[{'species':'cat','confidence':.9,'box':{'x':.1,'y':.1,'width':.8,'height':.8}}],'poses':[pose],'classification':[{'label':'cat','confidence':.9}]}
        pool,rejected=pipeline.candidates({'records':[row,{**row,'relativePath':'duplicate.jpg'}]},self.config,'auto')
        self.assertEqual(len(pool),1)
        self.assertEqual(rejected[0]['reason'],'duplicate_file_content')
        person={**row,'classification':row['classification']+[{'label':'people','confidence':.3}]}
        pool,rejected=pipeline.candidates({'records':[person]},self.config,'auto')
        self.assertEqual(pool,[])
        self.assertEqual(rejected[0]['reason'],'people_classification_exceeds_draft_limit')
        self.assertEqual(pipeline.assign([],[],42),[])

    def test_config_rejects_broken_geometry_and_fallback(self):
        for mutation in ['duplicate','nan','fallback','oversized','border']:
            c=copy.deepcopy(self.config)
            if mutation=='duplicate':c['photoSlots'][1]['id']=c['photoSlots'][0]['id']
            elif mutation=='nan':c['photoSlots'][0]['width']=float('nan')
            elif mutation=='fallback':c['rules']['fallbackOrder'].pop()
            elif mutation=='border':c['photoBorder']=100
            else:c['canvas']['exportScale']=100
            with self.assertRaises(ValueError):pipeline.validate_config(c)

    def test_palette_and_config_projection_are_reproducible(self):
        one,meta=pipeline.palette(self.config['colorRules']['ovals'])
        self.assertEqual((one,meta),pipeline.palette(self.config['colorRules']['ovals']))
        self.assertGreater(meta['commonC'],0)
        self.assertLessEqual(meta['commonC'],self.config['colorRules']['ovals']['C'])
        projection=pipeline.slot_projection(self.config)
        ids=[s['id'] for s in projection['slots']]
        self.assertEqual(len(ids),len(set(ids)))
        self.assertEqual(len([s for s in projection['slots'] if s['type']=='image']),9)
        self.assertEqual(pipeline.palette({'L':1,'C':0,'hues':[0]})[0],['#FFFFFF'])
        self.assertEqual(pipeline.palette({'L':0,'C':0,'hues':[0]})[0],['#000000'])


if __name__=='__main__':unittest.main()
