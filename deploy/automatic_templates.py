"""Automatic matching on the existing readiness route; no new publish endpoint."""

VERSION = 'photo-fit-v1'
PET = 'pets.blue-sky-green-field'
FIVE_PET = 'pets.five_pet_collage'
PET_SCAN_VERSION = 'complete-v1'


def match_photos(photos, *, prefer=(), exclude=(), manual_five_pet=False):
    """Conservative coarse admission. Native template checks remain mandatory."""
    people = {tag for tag in prefer if tag.startswith('person_')}
    eligible = {p.get('sha256', p['id']): p for p in photos if p.get('quality', 0) > 0
                and not set(exclude).intersection(p.get('tags', []))
                and (not people or people.intersection(p.get('tags', [])))}
    pet_tags = {'pet', 'cat', 'dog'}
    if manual_five_pet:
        # The upload worker adds local_pets only from validated Apple review metadata.
        pet_tags.add('local_pets')
    pets = [p for p in eligible.values() if pet_tags.intersection(p.get('tags', []))]
    ratio = len(pets) / max(1, len(eligible))
    pet_preferred = bool({'pet', 'cat', 'dog'}.intersection(prefer))
    # Five distinct candidates leave room for pose/identity/cutout rejection.
    suitable = len(pets) >= 5 and (ratio >= .35 or pet_preferred)
    return {'template': PET if suitable else 'template_1',
            'reason': 'pet_candidates' if suitable else 'mixed_album',
            'candidateCount': len(eligible), 'petCount': len(pets)}


def register(gateway):
    original = gateway.readiness
    app, existing, selection = gateway.app, gateway.existing, gateway.selection
    from fastapi import Header

    def readiness(req: gateway.GenerateRequest, x_account_token: str = Header(default=''),
                  x_echo_native_renderer: str = Header(default=''),
                  x_echo_requested_template: str = Header(default=''),
                  x_echo_pet_scan: str = Header(default='')):
        if req.template != 'auto':
            return original(req, x_account_token)
        # Reuse device/account/source authorization and the generation selector.
        account, scope, _ = gateway._selection_request(req, x_account_token)
        try:
            snapshot = selection.candidate_pool(scope)
            decision = match_photos(snapshot['photos'], prefer=req.filters, exclude=req.exclude_filters,
                                    manual_five_pet=x_echo_requested_template == FIVE_PET)
        except selection.SelectionUnavailable:
            result = original(req, x_account_token)
            return {**result, 'matchingVersion': VERSION, 'template': 'template_1', 'renderer': 'cloud'}
        progress = selection.preparation(scope)
        public = {key: progress[key] for key in (
            'stage', 'workerActive', 'currentRevisionComplete', 'resumeRequired')}
        # A requested pet template must expose its own readiness, not the status
        # of the unrelated general template. Generation uses this same pool.
        native_available = (x_echo_native_renderer == getattr(gateway, 'five_pet_renderer', None)
                            and bool(x_echo_native_renderer)
                            and getattr(req, 'device_id', None)
                            and req.device_id == getattr(gateway, 'five_pet_device_id', None))
        if x_echo_requested_template == FIVE_PET:
            enough = decision['petCount'] >= 5
            # Never infer the end of a phone scan from completed cloud indexing.
            # Don't acknowledge a snapshot overtaken during this readiness request.
            exhausted = (x_echo_pet_scan == PET_SCAN_VERSION and 0 < decision['petCount'] < 5
                         and public['currentRevisionComplete'] is True and public['stage'] == 'ready'
                         and bool(progress.get('_revision'))
                         and snapshot.get('input_revision') == progress['_revision'])
            ready = bool(native_available and (enough or exhausted))
            code = ('pet_renderer_unavailable' if not native_available else
                    'pet_candidates_ready' if enough else
                    'pet_candidates_exhausted' if exhausted else
                    'pet_candidates_insufficient' if public['currentRevisionComplete'] else
                    'pet_candidates_pending')
            return {'contract': selection.CONTRACT, 'ready': ready,
                    'matchingVersion': VERSION, 'template': FIVE_PET, 'renderer': 'native-five-pet',
                    'match': {**decision, 'template': FIVE_PET}, **public, 'code': code,
                    **({'petScanVersion': PET_SCAN_VERSION} if ready and exhausted else {}),
                    'action': 'generate' if ready else
                              'review' if not native_available else
                              'upload' if public['currentRevisionComplete'] else 'wait'}
        # Only a registered native pet service counts as available.
        if (x_echo_native_renderer and x_echo_native_renderer == getattr(gateway, 'five_pet_renderer', None)
                and decision['petCount'] > 0
                and (decision['template'] == PET or x_echo_requested_template == FIVE_PET)
                and getattr(req, 'device_id', None)
                and req.device_id == getattr(gateway, 'five_pet_device_id', None)):
            return {'contract': selection.CONTRACT, 'ready': True, 'matchingVersion': VERSION,
                    'template': FIVE_PET, 'renderer': 'native-five-pet',
                    'match': {**decision, 'template': FIVE_PET}, **public}
        available = any(getattr(route, 'path', '') == '/api/selection/pet-trial/artwork' for route in app.routes)
        if decision['template'] == PET and available:
            return {'contract': selection.CONTRACT, 'ready': True, 'matchingVersion': VERSION,
                    'template': PET, 'renderer': 'native-pet', 'match': decision, **public}
        result = original(req, x_account_token)
        return {**result, 'matchingVersion': VERSION, 'template': 'template_1',
                'renderer': 'cloud', 'match': {**decision, 'template': 'template_1'}}

    app.router.routes[:] = [route for route in app.router.routes
                           if not (getattr(route, 'path', '') == '/api/selection/readiness'
                                   and 'POST' in getattr(route, 'methods', set()))]
    app.post('/api/selection/readiness')(readiness)
