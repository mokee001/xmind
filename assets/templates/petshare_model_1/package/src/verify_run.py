#!/usr/bin/env python3
"""Verify the provenance and completeness of a successful run, without processing photos again."""
import argparse
from pathlib import Path
import pipeline


def verify(run, check_sources=False):
    run=Path(run).resolve()
    state=pipeline.load(run/'run.json');report=pipeline.load(run/'report.json')
    config=pipeline.load(run/'template.snapshot.json');manifest=pipeline.load(run/'artifacts.json')
    if state['status']!='succeeded' or (run/'failure.json').exists():raise ValueError('RUN_DID_NOT_SUCCEED')
    if state['runID']!=report['runID'] or manifest['runID']!=state['runID']:raise ValueError('RUN_ID_MISMATCH')
    for relative,details in manifest['files'].items():
        path=(run/relative).resolve()
        if run not in path.parents or not path.is_file() or pipeline.sha256(path)!=details['sha256']:
            raise ValueError('ARTIFACT_CHANGED: '+relative)
    calls=pipeline.load(run/'model-calls.json')
    if len(calls)!=report['actualModelCalls'] or any(c['status']!='succeeded' for c in calls):raise ValueError('MODEL_CALL_AUDIT_FAILED')
    scan=pipeline.load(run/'scan/scan.private.json')
    if not scan['complete'] or scan['failures']:raise ValueError('INCOMPLETE_SCAN')
    scan_sources={r['id']:r['relativePath'] for r in scan['records'] if r['status']=='decoded'}
    candidate_ids={r['id'] for r in pipeline.load(run/'selection.json')['candidates']}
    selected=set();slots=0
    for label in report['posters']:
        plan=pipeline.load(run/f'{label}.plan.json');pipeline.verify_plan(run,plan)
        if len(plan['assignments'])!=min(report['candidateCount'],len(config['photoSlots'])):raise ValueError('INCORRECT_SLOT_COUNT')
        actual=[a['slotID'] for a in plan['assignments']]
        if sorted(actual)!=sorted(plan['fallback']['activeSlots']) or len(set(actual))!=len(actual):raise ValueError('SLOT_MAPPING_MISMATCH')
        for a in plan['assignments']:
            if a['sourceID'] not in candidate_ids or a['sourceID'] not in scan_sources:raise ValueError('UNSCANNED_SOURCE')
            if check_sources:
                original=(Path(state['gallery'])/a['source']).resolve()
                if Path(state['gallery']) not in original.parents or pipeline.sha256(original)!=a['sourceID']:raise ValueError('ORIGINAL_CHANGED: '+a['source'])
            selected.add(a['sourceID']);slots+=1
    processed={p.parent.name for p in (run/'processed').glob('*/processing.json')}
    cutout_calls={c['sourceID'] for c in calls if c['request']=='VNGenerateForegroundInstanceMaskRequest'}
    if selected!=processed or selected!=cutout_calls or len(selected)!=report['processedImages']:raise ValueError('PROCESSING_SET_MISMATCH')
    return {'status':'passed','runID':state['runID'],'verifiedArtifacts':len(manifest['files']),
            'verifiedAssignments':slots,'uniqueProcessedPhotos':len(selected),'originalHashesChecked':check_sources}


if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('run',type=Path);parser.add_argument('--check-sources',action='store_true')
    args=parser.parse_args()
    result=verify(args.run,args.check_sources);pipeline.save(args.run/'verification.json',result);print(result)
