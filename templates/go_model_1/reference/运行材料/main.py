"""GO offline entry. An invocation owns one new directory and no prior results."""
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import time

ROOT=Path(__file__).resolve().parent
VERSION='1.0.2'

def digest(file):
    with file.open('rb') as stream:
        return hashlib.file_digest(stream,'sha256').hexdigest()

def save(out,r):
    tmp=out/'.run.tmp'
    tmp.write_text(json.dumps(r,indent=2,ensure_ascii=False,allow_nan=False)+'\n',encoding='utf-8')
    tmp.replace(out/'run.json')

def summary(out,r):
    lines=['# GO 本地运行记录','',f"GO {VERSION} · {r['started']} · {r['elapsed']} 秒", '',
           f"状态 {r['state']}，{r['message']}。", '',
           f"扫描 {r.get('total',0)} 张，初筛 {r.get('candidatePhotos',0)} 张、{r.get('candidateFaces',0)} 个头像。"
           f"符合选片条件 {r.get('qualifiedPhotos',0)} 张、{r.get('qualified',0)} 个头像，待读取或待判断 {r.get('pending',0)} 张。",'']
    if r.get('slots'):
        s=r['slots']['photo_1']
        lines.extend([f"唯一槽 photo_1 采用第 {s['n']} 张原片 `{s['file']}`，人脸索引 {s['index']}（从 0 开始）。",
                     '选片依据为'+'、'.join(s['reasons'])+'。',
                     f"本次加工顺序为 `{s['foreground']}` → `{s['head']}` → `{s['layer']}` → `GO.png`。",
                     f"在画板 {s['origin']} 处放置 {s['size'][0]} × {s['size'][1]} px，印刷网距 {s['print']['pitch']} px。",''])
    elif r.get('state')=='decoration_only':
        lines.append('没有启用 photo_1。只绘制白底与五个固定设计图层。')
    for a in r['attempts']:
        if a.get('reason'):lines.append(f"- 备选顺位 {a['rank']} 未用，原因是{a['reason']}。")
    lines+=['','## Apple Vision 请求次数','']+['- '+key+' × '+str(val) for key,val in r['calls'].items()]
    if not r['calls']:lines.append('未发起 Vision 请求。')
    lines+=['','所有步骤均在本机执行。未调用云端服务。','']
    if r.get('poster'):lines+=['原图为 [GO.png](GO.png)，另有缩略预览。','']
    if r.get('error'):lines.extend(['错误原因','',r['error'],''])
    (out/'运行记录.md').write_text('\n'.join(lines),encoding='utf-8')

def export(canvas,out,r):
    from PIL import Image
    if canvas.size!=(1800,2400):raise RuntimeError('设计画板尺寸错误')
    canvas.save(out/'.poster.tmp',format='PNG')
    canvas.resize((750,1000),Image.Resampling.LANCZOS).save(out/'preview.png')
    with Image.open(out/'.poster.tmp') as im:im.verify()
    (out/'.poster.tmp').replace(out/'GO.png')
    r.update(poster='GO.png',posterSHA256=digest(out/'GO.png'))

def process(album,out,r):
    import layout, ranking, native, compose
    from PIL import Image
    import numpy as np
    r.update(stage='design',designSHA256=layout.validate())
    profile=compose.settings()
    r.update(stage='selection',configuration={name:digest(ROOT/name) for name in ('selection.json','warm-print.json')})
    t=time.monotonic()
    pool=ranking.select(album,out,r)
    r['selectionSeconds']=round(time.monotonic()-t,3)
    save(out,r)
    if r['pending']:
        r.update(state='pending',message='存在尚不能判断的原片，请下载到本机或检查访问权限后再运行')
        return 2
    overlay=np.asarray(layout.front()) if pool else None
    for pos,c in enumerate(pool,1):
        r['stage']='segmentation'
        src=album/c['file']
        if not src.resolve().is_relative_to(album) or src.is_symlink():
            raise ValueError('照片位置已更改，请重新运行')
        d=out/f'candidate-{pos:02d}'
        d.mkdir(mode=0o700)
        t=time.monotonic()
        entry=dict(rank=pos,file=c['file'],n=c['n'],index=c['index'],sourceSHA256=digest(src),
                   score=c['score'],clarity=c['clarity']['score'],reasons=c['reasons'])
        r['attempts'].append(entry)
        save(out,r)
        print(f"正在加工第 {c['n']} 张，候选顺位 {pos}/{len(pool)}")
        try:
            im=native.segment(src,c,d,r)
            entry['foreground']=(d/'foreground.png').relative_to(out).as_posix()
            if digest(src)!=entry['sourceSHA256']:
                raise RuntimeError('处理时原片发生变化')
            r['stage']='head_and_print'
            xy=compose.prepare(im,c,d,overlay,profile,entry)
        except native.Reject as exc:
            entry.update(state='rejected',reason=str(exc),elapsed=round(time.monotonic()-t,3))
            print('本候选未通过抠图复核，'+str(exc))
            save(out,r)
            continue
        entry.update(state='used',head=(d/'head.png').relative_to(out).as_posix(),
                     layer=(d/'photo_1.png').relative_to(out).as_posix(),elapsed=round(time.monotonic()-t,3))
        entry['sha256']={k:digest(out/entry[k]) for k in ('foreground','head','layer')}
        r['stage']='composition'
        with Image.open(out/entry['layer']) as layer:
            if layer.mode!='RGBA' or list(layer.size)!=entry['size']:raise RuntimeError('头像图层无效')
            canvas=layout.render(layer,xy)
        export(canvas,out,r)
        r.update(slots={'photo_1':entry},fallback=pos>1,
                 state='replacement' if pos>1 else 'standard',
                 message='首选未通过抠图复核，已换用下一名合格头像' if pos>1 else '标准版，未触发兜底')
        return 0
    r['stage']='composition'
    reason='图库内没有支持的原片' if not r['total'] else ('候选头像均未通过抠图复核' if pool else '没有符合选片条件的头像')
    export(layout.render(),out,r)
    r.update(state='decoration_only',fallback=True,message=reason+'，输出无头像装饰版')
    return 0

def run(album,base):
    os.umask(0o077)
    started=dt.datetime.now().astimezone()
    t=time.monotonic()
    album=album.expanduser().resolve(strict=True)
    base=base.expanduser().resolve()
    if (not album.is_dir() or album==ROOT.parent or album.is_relative_to(ROOT)
            or album.name.lower().endswith('.photoslibrary')
            or any((p/'.go-output').is_file() for p in [album,*album.parents])):
        raise ValueError('请选择独立的本地原片文件夹')
    if base.is_relative_to(album):
        raise ValueError('请使用图库以外的输出目录，防止混入成品')
    base.mkdir(mode=0o700,parents=True,exist_ok=True)
    out=Path(tempfile.mkdtemp(prefix=started.strftime('GO-%Y%m%d-%H%M%S-'),dir=base))
    (out/'.go-output').write_text('go-85-2047\n',encoding='utf-8')
    print('本次输出目录',out)
    r=dict(template='go-85-2047',version=VERSION,started=started.isoformat(timespec='seconds'),
           runID=out.name,state='running',stage='init',calls={},attempts=[],slots={},fallback=None,
           message='处理中',remoteCalls=0)
    save(out,r)
    try:
        code=process(album,out,r)
        r['stage']='completed' if code==0 else 'pending'
    except (Exception,KeyboardInterrupt) as exc:
        cancel=isinstance(exc,KeyboardInterrupt)
        code=130 if cancel else 1
        reason=(type(exc).__name__+' '+str(exc)).strip()
        r.update(state='cancelled' if cancel else 'error',error=reason,
                 message='已取消' if cancel else '运行失败，未以兜底掩盖错误')
        (out/'error.log').write_text(f"{r['stage']}\n{reason}\n",encoding='utf-8')
        print('GO 失败',r['stage'],reason,file=sys.stderr)
    r['elapsed']=round(time.monotonic()-t,3)
    save(out,r)
    summary(out,r)
    print(r['message'])
    if r.get('poster'):print('海报',out/'GO.png')
    print('记录',out/'运行记录.md')
    return code

if __name__=='__main__':
    try:
        if len(sys.argv) not in (2,3):raise ValueError('需传入图库文件夹，可选第二项为输出父目录')
        raise SystemExit(run(Path(sys.argv[1]),Path(sys.argv[2]) if len(sys.argv)==3 else ROOT.parent/'输出'))
    except (ValueError,OSError) as exc:
        print('无法启动或保存 GO 结果',str(exc),file=sys.stderr)
        raise SystemExit(1)
