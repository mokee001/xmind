"""GO has a single photo_1 slot. Compare every eligible (file, face) pair."""
import json
import math
from pathlib import Path
import numpy as np
from clarity import measure
from scan import scan
from native import Reject


def policy():
    cfg = json.loads(Path(__file__).with_name('selection.json').read_text(encoding='utf-8'))
    unit = ('captureQuality','minJaw','minSeparation')
    positive = ('facePixels','minClarity','clarityBand','headroom','sideRoom','maxAbsYawRad','maxRollDeg')
    if (cfg['version'] != '1.0.2' or any(not 0 < cfg[k] <= 1 for k in unit)
            or any(not 0 < cfg[k] < math.inf for k in positive)
            or len(cfg['weights'])!=5 or sum(cfg['weights'])!=100 or min(cfg['weights'])<0):
        raise ValueError('选片配置版本或数值有误')
    return cfg


def evaluate(c, cfg):
    m = c['clarity']
    s = c['separation']
    if m['score'] is None:
        return 'pending', '缺少人脸质量证据'
    if m['facePixels']<cfg['facePixels'] or m['score']<cfg['minClarity'] or c['q']<cfg['captureQuality']:
        return 'exclude', '脸部像素、细节或捕获质量不足'
    if c['headroom']<cfg['headroom'] or c['side']<cfg['sideRoom']:
        return 'exclude', '头顶或两侧安全边距不足'
    if s['jaw']<cfg['minJaw'] or c['ease']<cfg['minSeparation']:
        return 'exclude', '下颌或发丝分离证据不足'
    if c['yaw'] is not None and abs(c['yaw'])>cfg['maxAbsYawRad']:
        return 'exclude', '角度过侧'
    eyes = [np.mean(c['lm'][name],axis=0) for name in ('leftEye','rightEye')]
    diff = (eyes[1]-eyes[0])*m['orientedSize']
    span = float(np.linalg.norm(diff))
    roll = abs(math.degrees(math.atan2(float(diff[1]),float(diff[0]))))
    if span<.23*m['facePixels'] or roll>cfg['maxRollDeg']:
        return 'exclude', '眼间距不足或倾角太大'
    if np.median(m['featureDetail'])<4 or min(m['featureDetail'][:2])<2:
        return 'exclude','局部五官模糊'
    c['rollDeg'] = round(roll,2)
    # Expression proxies only, no attempt to identify a person or infer a mood.
    lips = np.array(c['lm']['outerLips'])*m['orientedSize']
    axis = diff/span
    mouthWidth = float(np.ptp(lips@axis))/span
    mouthHeight = float(np.ptp(lips@[-axis[1],axis[0]]))/span
    expression = min(1,.6*mouthWidth/.96+.4*mouthHeight/.53)
    exposure = max(0,1-abs(146-c['meanLuma'])/145)*min(1,c['contrast']/42)
    color = max(0,1-c['colorClipped']*3)
    values = [m['score']/100,c['ease'],expression,exposure,color]
    points = sum(v*w for v,w in zip(values,cfg['weights']))
    hair = min(s['top'],s['left'],s['right'])>=.4 and c['ease']>=.6
    hits = [mouthWidth>=.78 or mouthHeight>=.39, hair,
            c['yaw'] is not None and abs(c['yaw'])<=.42 and roll<=24,
            s['hairVsClothing']>=.24 and c['side']>=1]
    c['hits'] = [bool(x) for x in hits]
    c['factors'] = [round(float(v),4) for v in values]
    c['score'] = round(float(points),3)
    c['rank'] = [int(m['score']//cfg['clarityBand']),sum(c['hits'][:2]),sum(c['hits'][2:]),int(c['single']),c['score']]
    c['reasons'] = [f"原片脸宽 {m['facePixels']} px",f"清晰度 {m['score']:.2f}/100",
                    f"边缘分离度 {c['ease']:.3f}",f"下颌分离度 {s['jaw']:.3f}",
                    f"眼线倾角 {roll:.1f}°","单人" if c['single'] else "合照中独立候选"]
    return 'eligible','通过原片筛选，待实际抠图复核'


def select(album:Path, out:Path, report:dict):
    cfg = policy()
    data = scan(album,out,report)
    eligible, decisions, pending = [], [], set(data['pendingNames'])
    for c in data['candidates']:
        try:
            c['clarity'] = measure(album,c)
            result, why = evaluate(c,cfg)
        except Reject as exc:
            result, why = 'exclude',str(exc)
        except OSError as exc:
            result, why = 'pending','读取高清原片失败 '+type(exc).__name__
        decisions.append(dict(n=c['n'],file=c['file'],index=c['index'],state=result,reason=why,clarity=c.get('clarity')))
        if result=='eligible':
            eligible.append(c)
        elif result=='pending':
            pending.add(c['file'])
    eligible.sort(key=lambda c:(tuple(-v for v in c['rank']),c['file'],c['index']))
    approved={c['file'] for c in eligible}
    pending.difference_update(approved)
    report.update(qualified=len(eligible),qualifiedPhotos=len(approved),pending=len(pending),
                  excluded=report['total']-len(approved)-len(pending))
    for pos, c in enumerate(eligible,1):
        c['position']=pos
    data=dict(slot='photo_1',policy=cfg,decisions=decisions,ranked=eligible,
              rankOrder=['clarityBand','expression+hairContrast','view+hairClothingContrast','single','score'],
              tieBreak='relative path, face index')
    (out/'ranking.json').write_text(json.dumps(data,ensure_ascii=False,indent=2,allow_nan=False),encoding='utf-8')
    return eligible
