import copy
import hashlib
import io
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
import zipfile

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'src'))
import pipeline
import release


class PortableChecks(unittest.TestCase):
    def setUp(self):
        self.config=pipeline.load(pipeline.ROOT/'config/template.json')

    def test_all_shortage_boundaries_preserve_unique_sources_and_correct_slot_count(self):
        for count in range(13):
            policy=pipeline.fallback_policy(self.config,count)
            by_id={s['id']:s for s in self.config['photoSlots']}
            pool=[{'id':str(i),'compositionScore':i,'head':{'eyeTiltDegrees':0}} for i in range(count)]
            assigned=pipeline.assign(pool,[by_id[i] for i in policy['activeSlots']],42)
            self.assertEqual(len(assigned),min(count,9))
            self.assertEqual(len({c['id'] for _,c in assigned}),len(assigned))
            self.assertEqual(len(policy['omittedSlots']),9-len(assigned))
            self.assertEqual(policy['triggered'],count<9)
            self.assertEqual(policy['mode'],'zero' if count==0 else 'insufficient_photos' if count<9 else 'standard')
            self.assertEqual(policy['activeSlots'],self.config['rules']['fallbackOrder'][:min(count,9)])

    def test_rejects_cached_run_and_modified_processed_asset(self):
        with tempfile.TemporaryDirectory() as tmp:
            run=Path(tmp);folder=run/'processed/source';folder.mkdir(parents=True)
            pipeline.save(run/'run.json',{'runID':'current'})
            pipeline.save(folder/'processing.json',{'runID':'current','sourceID':'source'})
            pipeline.save(folder/'model-call.json',{'runID':'current','status':'succeeded'})
            for name in ['cutout','mask']:(folder/(name+'.png')).write_bytes(b'current-generated-file')
            a={'slotID':'p04','sourceID':'source','cutout':'processed/source/cutout.png','mask':'processed/source/mask.png',
               'cutoutSHA256':pipeline.sha256(folder/'cutout.png'),'maskSHA256':pipeline.sha256(folder/'mask.png')}
            plan={'runID':'current','assignments':[a]};pipeline.verify_plan(run,plan)
            pipeline.save(folder/'processing.json',{'runID':'previous','sourceID':'source'})
            with self.assertRaisesRegex(ValueError,'PROVENANCE'):pipeline.verify_plan(run,plan)
            pipeline.save(folder/'processing.json',{'runID':'current','sourceID':'source'})
            (folder/'cutout.png').write_bytes(b'old-or-tampered-file')
            with self.assertRaisesRegex(ValueError,'MISSING_OR_CHANGED'):pipeline.verify_plan(run,plan)

    def test_failure_retains_native_reason_and_log(self):
        with tempfile.TemporaryDirectory() as tmp:
            log=Path(tmp)/'failure.log'
            with self.assertRaises(pipeline.CommandFailure) as caught:
                pipeline.execute([sys.executable,'-c',"import sys; print('Vision request rejected: invalid revision'); sys.exit(7)"],log)
            self.assertEqual(caught.exception.details['exitCode'],7)
            self.assertIn('invalid revision',str(caught.exception))
            self.assertIn('invalid revision',log.read_text())

    def test_missing_gallery_produces_failure_record_and_no_posters(self):
        with tempfile.TemporaryDirectory() as tmp:
            run=Path(tmp)/'new output'
            result=subprocess.run([sys.executable,str(pipeline.ROOT/'src/pipeline.py'),str(Path(tmp)/'missing'),'--output',str(run)],capture_output=True,text=True)
            self.assertNotEqual(result.returncode,0)
            self.assertIn('GALLERY_NOT_FOUND',pipeline.load(run/'failure.json')['message'])
            self.assertFalse((run/'lemon.png').exists())
            self.assertFalse(pipeline.load(run/'failure.json')['fallbackTriggered'])

    def test_bad_policy_and_palette_fail_before_running_models(self):
        for change in ['policy','hues','chroma','confidence']:
            config=copy.deepcopy(self.config)
            if change=='policy':config['rules']['fallbackPolicy'].pop('zero')
            if change=='hues':config['colorRules']['paper']['hues']=[]
            if change=='chroma':config['colorRules']['ovals']['C']=-.1
            if change=='confidence':config['rules']['minAnimalConfidence']=float('nan')
            with self.assertRaises(ValueError):pipeline.validate_config(config)

    def test_archive_has_only_allowlisted_portable_sources_and_valid_hashes(self):
        with zipfile.ZipFile(io.BytesIO(release.build_bundle(pipeline.ROOT))) as z:
            self.assertEqual(set(z.namelist()),{'pet-stare/'+p for p in release.FILES+['manifest.json']})
            manifest=json.loads(z.read('pet-stare/manifest.json'))
            for name,digest in manifest['files'].items():
                data=z.read('pet-stare/'+name)
                self.assertEqual(hashlib.sha256(data).hexdigest(),digest)
                self.assertNotIn(b'/'+b'Users/',data)
            self.assertTrue((z.getinfo('pet-stare/run.command').external_attr>>16)&0o111)
            self.assertEqual(manifest['version'],self.config['version'])


if __name__=='__main__':unittest.main()
