import unittest
from automatic_templates import match_photos, PET

def photo(i, tags, quality=1):
    return {'id':str(i), 'tags':tags, 'quality':quality}

class MatchingTests(unittest.TestCase):
    def test_mixed_album(self):
        self.assertEqual(match_photos([photo(i, ['landscape']) for i in range(12)])['template'], 'template_1')
    def test_pet_pool(self):
        self.assertEqual(match_photos([photo(i, ['cat']) for i in range(8)])['template'], PET)
    def test_does_not_fill_with_duplicate_or_rejected_photos(self):
        photos=[photo(1,['cat'])]*20+[photo(i,['cat'],0) for i in range(20)]
        self.assertEqual(match_photos(photos)['template'], 'template_1')
    def test_vision_pet_is_only_extra_evidence_for_a_manual_five_pet_drop(self):
        rows = [photo(1, ['local_pets', 'person_1'])] * 2 + [
            photo(2, ['local_pets', 'cat', 'person_1']),
            photo(3, ['local_pets'], 0), photo(4, ['local_pets', 'person_2']),
            photo(5, ['local_pets', 'person_1', 'skip']), photo(6, ['local_people', 'person_1'])]
        filters = dict(prefer=['person_1'], exclude=['skip'])
        self.assertEqual(match_photos(rows, **filters)['petCount'], 1)
        self.assertEqual(match_photos(rows, manual_five_pet=True, **filters)['petCount'], 2)

    def test_small_pet_minority_not_forced(self):
        photos=[photo(i,['cat'] if i<5 else ['landscape']) for i in range(40)]
        self.assertEqual(match_photos(photos)['template'], 'template_1')
        self.assertEqual(match_photos(photos,prefer=['cat'])['template'], PET)
    def test_people_and_exclusions_respected(self):
        photos=[photo(i,['cat','person_2']) for i in range(12)]
        for kwargs in ({'prefer':['person_1']},{'exclude':['cat']}):
            self.assertEqual(match_photos(photos,**kwargs)['petCount'],0)

class RouteTests(unittest.TestCase):
    def test_match_keeps_auth_and_scope_and_preserves_explicit_template(self):
        import sys, types
        from unittest.mock import patch
        from automatic_templates import register
        routes=[types.SimpleNamespace(path='/api/selection/readiness',methods={'POST'}),types.SimpleNamespace(path='/api/selection/pet-trial/artwork',methods={'POST'})]
        callbacks={}; calls=[]
        app=types.SimpleNamespace(routes=routes,router=types.SimpleNamespace(routes=routes),post=lambda path: lambda fn: callbacks.setdefault(path,fn))
        class Request: pass
        class Unavailable(Exception): pass
        selection=types.SimpleNamespace(CONTRACT='v1',SelectionUnavailable=Unavailable,preparation=lambda scope:dict(stage='ready',workerActive=False,currentRevisionComplete=True,resumeRequired=False), candidate_pool=lambda scope: (calls.append(scope) or {'photos':[photo(i,['cat']) for i in range(8)]}))
        gateway=types.SimpleNamespace(app=app,existing=object(),selection=selection,GenerateRequest=Request,
            readiness=lambda req,token:{'ready':True,'explicit':req.template},
            _selection_request=lambda req,token:(calls.append(('auth',token)) or ('account','selected-album-scope','template_1')))
        with patch.dict(sys.modules,{'fastapi':types.SimpleNamespace(Header=lambda **kw:'')}):register(gateway)
        req=Request();req.template='auto';req.filters=[];req.exclude_filters=[]
        result=callbacks['/api/selection/readiness'](req,'token')
        self.assertEqual(result['template'],PET)
        self.assertEqual(calls,[('auth','token'),'selected-album-scope'])
        req.template='template_1';calls.clear()
        self.assertEqual(callbacks['/api/selection/readiness'](req,'token')['explicit'],'template_1')
        self.assertEqual(calls,[])

class NativeRouteTests(unittest.TestCase):
    def test_mixed_library_only_uses_pet_when_explicitly_requested(self):
        import sys, types
        from unittest.mock import patch
        from automatic_templates import register, FIVE_PET
        callbacks = {}
        routes = []
        app = types.SimpleNamespace(routes=routes, router=types.SimpleNamespace(routes=routes), post=lambda path: lambda fn: callbacks.setdefault(path, fn))
        class Request: pass
        class Unavailable(Exception): pass
        selection = types.SimpleNamespace(CONTRACT='v1', SelectionUnavailable=Unavailable,
            preparation=lambda scope:dict(stage='ready',workerActive=False,currentRevisionComplete=True,resumeRequired=False), candidate_pool=lambda scope: {'photos': [photo(i, ['cat'] if i == 0 else ['landscape']) for i in range(12)]})
        gateway = types.SimpleNamespace(app=app, existing=None, selection=selection, GenerateRequest=Request,
            five_pet_device_id='device', five_pet_renderer='five-pet-0.3.0', readiness=lambda req, token: {'ready': True},
            _selection_request=lambda req, token: ('account', 'scope', 'template_1'))
        with patch.dict(sys.modules, {'fastapi': types.SimpleNamespace(Header=lambda **kw: '')}): register(gateway)
        req=Request(); req.template='auto'; req.filters=[]; req.exclude_filters=[]; req.device_id='device'
        route=callbacks['/api/selection/readiness']
        self.assertEqual(route(req, 'token', 'five-pet-0.3.0')['template'], 'template_1')
        self.assertEqual(route(req, 'token', 'five-pet-0.2.0', FIVE_PET)['code'], 'pet_renderer_unavailable')
        result=route(req, 'token', 'five-pet-0.3.0', FIVE_PET)
        self.assertEqual(result['template'], FIVE_PET)
        self.assertFalse(result['ready'])
        self.assertEqual(result['match']['petCount'], 1)
        # Exhaustion requires independent confirmation from the phone and current cloud revision.
        scope_revision = 'a' * 64
        selection.preparation = lambda scope: dict(stage='ready', workerActive=False,
            currentRevisionComplete=True, resumeRequired=False, _revision=scope_revision)
        for count in range(6):
            selection.candidate_pool = lambda scope: dict(input_revision=scope_revision,
                photos=[photo(i, ['local_pets']) for i in range(count)])
            manual = route(req, 'token', 'five-pet-0.3.0', FIVE_PET)
            self.assertEqual(manual['match']['petCount'], count)
            self.assertEqual(manual['ready'], count >= 5)
            self.assertNotIn('petScanVersion', manual)
            self.assertEqual(route(req, 'token', 'five-pet-0.3.0', '', 'complete-v1')['match']['petCount'], 0)
            result = route(req, 'token', 'five-pet-0.3.0', FIVE_PET, 'complete-v1')
            self.assertEqual(result['ready'], count > 0)
            self.assertEqual(result['action'], 'generate' if count else 'upload')
            if 0 < count < 5:
                self.assertEqual(result['code'], 'pet_candidates_exhausted')
                self.assertEqual(result['petScanVersion'], 'complete-v1')
            else:
                self.assertNotIn('petScanVersion', result)
        selection.candidate_pool = lambda scope: dict(input_revision=scope_revision, photos=[photo(1, ['cat'])])
        self.assertFalse(route(req, 'token', 'five-pet-0.3.0', FIVE_PET, 'complete-v0')['ready'])
        unsupported = route(req, 'token', 'five-pet-0.2.0', FIVE_PET, 'complete-v1')
        self.assertFalse(unsupported['ready'])
        self.assertNotIn('petScanVersion', unsupported)
        for stage, complete, revision in [('provisional', False, scope_revision),
                                           ('failed', False, scope_revision), ('ready', True, None),
                                           ('ready', True, 'b' * 64)]:
            selection.preparation = lambda scope: dict(stage=stage, workerActive=False,
                currentRevisionComplete=complete, resumeRequired=False, _revision=revision)
            self.assertFalse(route(req, 'token', 'five-pet-0.3.0', FIVE_PET, 'complete-v1')['ready'])
        # Current general feed contains no pets, while the eligible full pool
        # contains five. The preflight must use the pool that generation uses.
        selection.candidates=lambda scope: {'photos':[photo(99,['landscape'])]}
        selection.candidate_pool=lambda scope: {'photos':[photo(i,['cat']) for i in range(5)]}
        result=route(req, 'token', 'five-pet-0.3.0', FIVE_PET)
        self.assertTrue(result['ready'])
        self.assertEqual(result['match']['petCount'],5)
        selection.candidate_pool=lambda scope: {'photos':[]}
        selection.preparation=lambda scope:dict(stage='provisional',workerActive=True,currentRevisionComplete=False,resumeRequired=False)
        result=route(req, 'token', 'five-pet-0.3.0', FIVE_PET)
        self.assertFalse(result['ready'])
        self.assertEqual(result['code'],'pet_candidates_pending')
        self.assertEqual(result['action'],'wait')
        def unavailable(scope): raise Unavailable()
        selection.candidate_pool=unavailable
        result=route(req, 'token', 'five-pet-0.3.0', FIVE_PET)
        self.assertNotIn('match',result)

if __name__ == '__main__':
    unittest.main()
