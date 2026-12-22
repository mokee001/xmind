"""Daily Life 0.5.15 run.py native normalization and incidental-scene checks."""
import math

from . import solver as joint_solver


def need(condition, category):
    if not condition:
        raise ValueError(category)


def incidental_scene_source_facts(row):
    """Rebuild completion/count facts from raw records, not the scene decision."""
    requests = row.get('requests')
    if not isinstance(requests,list):requests=[]
    def success(name):
        matches = [r for r in requests if isinstance(r,dict) and r.get('name') == name] if isinstance(requests,list) else []
        return (len(matches) == 1 and matches[0].get('status') == 'succeeded'
                and type(matches[0].get('results_count')) is int and matches[0]['results_count'] >= 0)
    refined = row.get('face_refinement_used')
    edge = 1024 if refined is True else 512
    rectangle_name = 'face_rectangles_revision3_' + str(edge)
    rectangles = [r for r in (requests or []) if isinstance(r,dict) and r.get('name') == rectangle_name]
    landmark_name = 'face_landmarks_' + str(edge)
    landmarks = [r for r in (requests or []) if isinstance(r,dict) and r.get('name') == landmark_name]
    detail_seen = any(isinstance(r,dict) and r.get('name') in
        ('face_rectangles_revision3_1024','face_landmarks_1024') for r in (requests or []))
    refinement_consistent = type(refined) is bool and (refined is True or not detail_seen)
    face_ok = (type(refined) is bool and success(rectangle_name) and
               ((rectangles[0]['results_count'] == 0 and not landmarks) or
                (rectangles[0]['results_count'] > 0 and success(landmark_name))))
    def primary_count(name):
        boxes = row.get(name)
        if not isinstance(boxes,list) or any(not isinstance(r,dict) or type(r.get('is_primary_candidate')) is not bool for r in boxes):
            return None
        return sum(r['is_primary_candidate'] is True for r in boxes)
    humans,faces = row.get('human_boxes'),row.get('face_boxes')
    def valid_boxes(boxes):
        return isinstance(boxes,list) and all(isinstance(b,dict)
            and joint_solver.finite(b.get('confidence'),0,1) and type(b.get('is_primary_candidate')) is bool
            and isinstance(b.get('box'),dict)
            and all(joint_solver.finite(b['box'].get(k),0,1) for k in ('x','y','width','height'))
            and b['box']['width']>0 and b['box']['height']>0
            and b['box']['x']+b['box']['width']<=1+1e-9
            and b['box']['y']+b['box']['height']<=1+1e-9 for b in boxes)
    human_ok = success('human_full_512') and success('human_upper_512')
    human_result_count = sum(r['results_count'] for r in (requests or [])
        if isinstance(r,dict) and r.get('name') in ('human_full_512','human_upper_512')) if human_ok else None
    # Refined observations may retain unmatched coarse faces; bind every raw
    # face to the successful landmark request at its recorded analysis edge.
    face_counts_verified = isinstance(faces,list) and all(isinstance(b,dict)
        and type(b.get('analysis_max_edge')) is int and b['analysis_max_edge'] in (512,1024) for b in faces)
    if face_counts_verified:
        for face_edge in (512,1024):
            count=sum(b['analysis_max_edge']==face_edge for b in faces)
            name='face_landmarks_'+str(face_edge)
            records=[r for r in requests if isinstance(r,dict) and r.get('name')==name]
            if count and (not success(name) or count>records[0]['results_count']):
                face_counts_verified=False
    geometry_ok = (valid_boxes(humans) and valid_boxes(faces) and len(humans)==human_result_count
        and face_counts_verified
        and any(b['confidence']>=threshold for boxes,threshold in ((humans,.45),(faces,.60)) for b in boxes)
        and all(b['confidence']<threshold or b['box']['width']*b['box']['height']<limit
                for boxes,threshold,limit in ((humans,.45,.06),(faces,.60,.006)) for b in boxes))
    admission = row.get('life_photo_admission') or {}
    risk_verified = (success('scene_and_depiction_whitelist_revision2_512')
        and success('ocr_layout_only_512') and admission.get('classification_status')=='succeeded'
        and admission.get('ocr_status')=='succeeded'
        and any(r.get('name')=='scene_and_depiction_whitelist_revision2_512' and r.get('results_count',0)>0
                for r in requests if isinstance(r,dict)))
    return {'schema':'echoo-incidental-scene-source-facts-v1',
            'native_required_fields_present':all(k in row for k in ('person_detected','person_is_primary',
                'person_is_primary_geometry','all_person_requests_complete','face_refinement_used','human_boxes',
                'face_boxes','requests','scene_depiction_risk','capture_metadata_evidence',
                'primary_frontal_face_detected','portrait_quality','subject_composition')),
            'raw_person_detected':row.get('person_detected'),
            'raw_person_is_primary_geometry':row.get('person_is_primary_geometry'),
            'all_person_requests_complete':row.get('all_person_requests_complete'),
            'person_requests_verified':human_ok and face_ok and refinement_consistent,
            'face_refinement_consistent':refinement_consistent,
            'background_geometry_verified':geometry_ok,
            'risk_requests_verified':risk_verified,
            'primary_human_count':primary_count('human_boxes'),
            'primary_face_count':primary_count('face_boxes'),
            'scene_depiction_risk':row.get('scene_depiction_risk')}


def normalize_native(raw, photos, owner_presence=None, label_summary=None, profile='legacy_owner'):
    need(raw.get('schema') == 'echoo-native-analysis-v0.5' and isinstance(raw.get('photos'), list), 'native_response_schema_invalid')
    by_id = {p['id']: p for p in photos}
    output, seen = [], set()
    for row in raw['photos']:
        photo_id = row.get('id')
        need(photo_id in by_id and photo_id not in seen, 'native_response_id_mismatch')
        seen.add(photo_id)
        source = by_id[photo_id]
        need(row.get('sha256') == source['sha256'], 'native_response_source_digest_mismatch')
        admission = row.get('life_photo_admission')
        main_mode = profile == 'full_slots_front_balanced'
        complete = (row.get('main_subject_requests_complete', row.get('protection_requests_complete'))
                    if main_mode else row.get('protection_requests_complete'))
        allowed_status = ('analyzed', 'partial') if main_mode else ('analyzed',)
        state = 'complete' if row.get('status') in allowed_status and complete is True else 'pending'
        if row.get('status') == 'error':
            state = 'error'
        elif isinstance(admission, dict) and admission.get('decision') is False:
            state = 'rejected'
        elif not (isinstance(admission, dict) and admission.get('decision') is True
                  and admission.get('status') == 'accepted_local_proxy'):
            state = 'pending'
        width, height = row.get('oriented_width'), row.get('oriented_height')
        sharpness = row.get('sharpness') or {}
        normalized = sharpness.get('normalized')
        if not isinstance(normalized, (int, float)) or not math.isfinite(normalized) or not 0 <= normalized <= 1:
            normalized = None
            if state == 'complete':
                state = 'pending'
        rejection = None
        # Conservative technical guards, not the unconfirmed weighted A3 aesthetic score.
        if state == 'complete' and isinstance(width, (int, float)) and isinstance(height, (int, float)) and min(width, height) < 256:
            state, rejection = 'rejected', 'short_edge_below_256_pixels'
        elif state == 'complete' and normalized is not None and normalized < 0.015:
            state, rejection = 'rejected', 'near_zero_preview_edge_energy_requires_sharp_photo'
        boxes = []
        for region in row.get('protected_regions', []):
            box = region.get('box')
            if isinstance(box, dict):
                boxes.append({'kind': region.get('kind', 'subject'), **box})
        scenes = []
        for label in row.get('scene_labels', []):
            value = label if isinstance(label, str) else label.get('identifier')
            if isinstance(value, str):
                scenes.append(value)
        if row.get('scene_analysis_status') not in ('complete', 'analyzed', 'completed', 'success', 'succeeded_no_whitelisted_match'):
            scenes = None
        labelled_count = (label_summary or {}).get('person_count_lower_bounds', {}).get(source['sha256'])
        composition = row.get('subject_composition')
        label_geometry_conflict = (type(labelled_count) is int and labelled_count >= 2
                                   and isinstance(composition, dict)
                                   and composition.get('single_person_candidate') is True)
        if profile == 'legacy_owner' and label_geometry_conflict and state not in ('error', 'rejected'):
            state = 'pending'
        output.append({'id': photo_id, 'path': source['path'], 'sha256': source['sha256'],
                       'analysis_status': state, 'people': row.get('person_is_primary'),
                       'frontal': row.get('primary_frontal_face_detected'), 'width': width, 'height': height,
                       'protected_boxes': boxes, 'sharpness': normalized, 'scene_labels': scenes,
                       'technical_rejection': rejection, 'native_status': row.get('status'),
                       'life_photo_admission': admission,
                       'person_presentation_admission': row.get('person_presentation_admission'),
                       'scene_presentation_admission': row.get('scene_presentation_admission'),
                       'capture_metadata_evidence': row.get('capture_metadata_evidence'),
                       'scene_source_facts': (incidental_scene_source_facts(row)
                           if isinstance(row.get('scene_presentation_admission'),dict)
                           and row['scene_presentation_admission'].get('decision') is True else None),
                       'subject_focus': row.get('subject_focus'),
                       'protection_requests_complete': row.get('protection_requests_complete'),
                       'portrait_quality': row.get('portrait_quality'),
                       'subject_composition': composition,
                       'external_person_count_lower_bound': labelled_count,
                       'external_label_geometry_conflict': label_geometry_conflict,
                       'owner_present': (owner_presence or {}).get(source['sha256']),
                       'owner_label_source': (label_summary or {}).get('source', 'none'),
                       'depiction_risk': row.get('depiction_risk'),
                       'primary_person_geometry_reason':row.get('primary_person_geometry_reason'),
                       'recognition_scope': 'local_life_photo_admission_and_geometry_proxy_no_identity_matching',
                       'scene_analysis_status': row.get('scene_analysis_status')})
        if state == 'complete':
            _, scene_error = joint_solver.incidental_scene_proxy(output[-1],profile)
            if scene_error:
                output[-1]['analysis_status'] = 'error'
                output[-1]['normalization_error'] = scene_error
    need(seen == set(by_id), 'native_response_missing_photos')
    return {'schema': 'echoo-daily-candidate-evidence-v1', 'candidates': output}
