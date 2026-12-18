import json
import tempfile
import unittest
from pathlib import Path
from PIL import Image
import engine

class TemplateOneTests(unittest.TestCase):
    def test_layout_and_missing_photos(self):
        config = json.loads(Path('templates/template_1.json').read_text())
        with tempfile.TemporaryDirectory() as folder:
            paths=[]
            for i in range(8):
                p=Path(folder)/f'{i}.png'
                Image.new('RGB',(100,100),(20+i*25,60,120)).save(p)
                paths.append(str(p))
            result=engine.render(config,paths,{})
            self.assertEqual(result.size,(2000,2668))
            package=json.loads(Path('assets/templates/template_1/template.json').read_text())
            for i,slot in enumerate(package['slots']):
                f=slot['frame']
                pixel=result.getpixel((int(f['x']+f['width']/2),int(f['y']+f['height']/2)))
                self.assertEqual(pixel,(20+i*25,60,120))
            with self.assertRaises(ValueError): engine.render(config,paths[:7],{})
    def test_legacy_renderer_still_works(self):
        cfg={'id':'legacy','canvas':{'width':320,'height':400,'background':{'type':'color','value':'#000000'}},'slots':[],'decorations':[]}
        self.assertEqual(engine.render(cfg,[],{}).size,(320,400))
if __name__=='__main__': unittest.main()
