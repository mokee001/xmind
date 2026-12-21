#!/usr/bin/env python3
"""Local-only automatic photo selection. No identities, APIs or cached selections."""
import argparse,json,hashlib,subprocess,platform,sys,time,math,shutil
from pathlib import Path
EXT={'.jpg','.jpeg','.png','.heic','.heif','.dng','.tif','.tiff'}
def write(p,x):p.write_text(json.dumps(x,ensure_ascii=False,indent=2)+'\n')
def clamp(x,l=0,h=1):return max(l,min(h,x))
def crop(x,y,w,h):
 x1=clamp(x);y1=clamp(y);return [x1,y1,max(.001,min(1,x+w)-x1),max(.001,min(1,y+h)-y1)]
def face(f):return max(f['faces'],key=lambda v:v['box'][2]*v['box'][3])
def labels(f):return {x['label']:x['confidence'] for x in f['classes']}
def score(f,slot,t,cfg):
 fs=f['faces'];n=len(fs);cl=labels(f);brightness=f['brightness'];quality=min(f['edge']*10,1)+1-abs(brightness-.5)
 if not .12<brightness<.9:return None
 if max((cl.get(k,0) for k in ['screenshot','document','text','computer','television']),default=0)>.65:return None
 if t=='pacman' and slot!='photo0':
  food=cl.get('food',0)
  if n or food<cfg['food_confidence']:return None
  return food*4+quality+min(cl.get('plate',0)+cl.get('bowl',0),1)
 if slot=='photo3' and t=='sticker':
  if n<2:return None
  boxes=[x['box'] for x in fs];sp=max(b[1]+b[3] for b in boxes)-min(b[1] for b in boxes)
  return 3+sum(x['quality'] for x in fs)/n+quality-min(sp,1)
 if n!=1:return None
 f0=face(f);x,y,w,h=f0['box'];roll=abs(f0['roll']);yaw=abs(f0['yaw'])
 if h<.045 or yaw>1.0:return None
 base=quality+2*f0['quality']-roll*.8-yaw*.3
 if slot=='photo1' and t=='sticker':
  full=f['full_bodies'];valid=[pose for pose in f.get('poses',[]) if all(pose.get(k,[0,0,0])[2]>.25 for k in ['leftAnkle','rightAnkle','leftHip','rightHip']) and min(pose['leftAnkle'][1],pose['rightAnkle'][1])>max(pose['leftHip'][1],pose['rightHip'][1])+.12]
  return base+(5 if valid else 0)+(1-h)*1.5
 if t=='pacman':
  if y<h*.25 or y+h*1.7>1:return None
  return base+2*(1-abs(x+w/2-.5))
 if slot in ['photo4','photo5']:
  if roll>cfg['max_lower_roll'] or abs(x+w/2-.5)>.28:return None
  # Prefer centered, upright head/shoulders with room below the face.
  return base+2*(1-abs(x+w/2-.5)*2)+2*(1-abs(h-.22))+(1 if y+h*2.2<1 else 0)
 return base+min(h*3,1)
def select(facts,slots,t,cfg,banned):
 # Exact maximum-cardinality, then maximum-score joint assignment over full pool.
 dp={0:(0.0,{})}
 for f in facts:
  eligible={s:score(f,s,t,cfg) for s in slots if (f['id'],s) not in banned}
  nxt=dict(dp)
  for mask,(value,assignment) in dp.items():
   for i,s in enumerate(slots):
    sc=eligible.get(s)
    if mask>>i&1 or sc is None:continue
    m=mask|1<<i;v=value+sc
    if m not in nxt or v>nxt[m][0]+1e-9:nxt[m]=(v,{**assignment,s:f})
  dp=nxt
 m=max(dp,key=lambda m:(bin(m).count("1"),dp[m][0]));return dp[m][1]
def specification(f,s,t,path):
 mode='person';c=[0,0,1,1];target=[.5,.5]
 if t=='pacman' and s!='photo0':mode='food'
 elif t=='sticker' and s=='photo3':mode='group'
 else:
  x,y,w,h=face(f)['box'];target=[x+w/2,y+h/2]
  if t=='pacman':c=crop(x-w*.55,y-h*.65,w*2.1,h*2.45)
  elif s=='photo2':
   mode='photo';c=crop(x-w*.6,y-h*.6,w*2.2,h*2.3)
  elif s in ['photo4','photo5']:c=crop(x-w,y-h,w*3,h*3.8)
 return {'source':str(path),'mode':mode,'crop':c,'target':target}
def main():
 ap=argparse.ArgumentParser(description='自动扫描图库→选片分配→Vision加工→海报');ap.add_argument('gallery',type=Path);ap.add_argument('--output',type=Path);a=ap.parse_args()
 root=Path(__file__).resolve().parent;cfg=json.loads((root/'config.json').read_text());t=cfg['template'];gallery=a.gallery.expanduser().resolve();out=(a.output or Path.cwd()/('echoo-'+t+'-'+time.strftime('%Y%m%d-%H%M%S'))).resolve()
 if not gallery.is_dir():raise ValueError('图库目录不存在')
 if platform.system()!='Darwin' or int(platform.mac_ver()[0].split('.')[0])<14:raise ValueError('需要macOS 14或以上及Xcode Command Line Tools')
 if out==gallery or gallery in out.parents:raise ValueError('输出目录必须在图库之外')
 out.mkdir(parents=True,exist_ok=False);start=time.monotonic()
 try:
  write(out/'status.json',{'status':'running'})
  for rel,digest in json.loads((root/'assets.sha256.json').read_text()).items():
   if hashlib.sha256((root/rel).read_bytes()).hexdigest()!=digest:raise ValueError('包内素材/源码完整性校验失败: '+rel)
  build=out/'build';build.mkdir();cache=build/'module-cache';cache.mkdir()
  for name in ['worker','renderer']:
   subprocess.run(['swiftc','-O','-module-cache-path',str(cache),str(root/(name+'.swift')),'-o',str(build/name)],check=True)
  paths=sorted(p for p in gallery.rglob('*') if p.is_file() and not p.is_symlink() and p.suffix.lower() in EXT)
  items=[];seen=set();duplicates=[]
  for p in paths:
   h=hashlib.sha256(p.read_bytes()).hexdigest()
   if h in seen:duplicates.append(str(p.relative_to(gallery)));continue
   seen.add(h);items.append({'id':str(len(items)),'path':str(p),'relative':str(p.relative_to(gallery)),'sha256':h})
  write(out/'scan-input.json',items);print('候选文件',len(paths),'去除相同内容后',len(items),flush=True)
  subprocess.run([str(build/'worker'),'scan',str(out/'scan-input.json'),str(out/'facts.json')],check=True)
  facts=json.loads((out/'facts.json').read_text());byid={x['id']:x for x in items};slots=list(cfg['slots']);banned=set();processed={};rejections=[];process_calls=0
  work=out/'processed';work.mkdir();specdir=out/'requests';specdir.mkdir()
  for iteration in range(len(items)*len(slots)+1):
   assigned=select(facts,slots,t,cfg,banned);bad=False
   for s,f in assigned.items():
    key=(s,f['id'])
    if key in processed:continue
    target=work/(s+'-'+f['id']+'.png');spec=specification(f,s,t,Path(byid[f['id']]['path']));req=specdir/(s+'-'+f['id']+'.json');write(req,spec)
    # Any Vision/model execution failure aborts, never becomes a missing-photo fallback.
    subprocess.run([str(build/'worker'),'process',str(req),str(target)],check=True);process_calls+=1
    meta=json.loads(Path(str(target)+'.json').read_text());reason=None
    if spec['mode'] not in ['photo','food']:
     n=len(meta.get('faces',[]));expected=len(f['faces']) if spec['mode']=='group' else 1
     if n<expected:reason='加工后人脸数量不足'
    if spec['mode']=='food' and any(meta.get('touches_crop_edges',[])):reason='单个菜品轮廓碰到原片边缘，无法证明完整'
    if t=='pacman' and s=='photo0' and meta.get('touches_crop_edges',[False,False])[1]:reason='头像上缘截断'
    if s in ['photo4','photo5'] and t=='sticker' and meta.get('touches_crop_edges',[False,False])[1]:reason='头顶裁切不足'
    if s in ['photo4','photo5'] and t=='sticker' and abs(meta.get('alpha_centroid',[.5])[0]-.5)>.18:reason='加工后主体重心偏离'
    if reason:
     banned.add((f['id'],s))
     if spec['mode']=='food':banned.update((f['id'],x) for x in slots if x!='photo0')
     print('自动复核拒用',s,f['relative'],reason,flush=True)
     rejections.append({'slot':s,'id':f['id'],'reason':reason,'file':str(target.relative_to(out))});bad=True;break
    processed[key]=(target,meta)
   if not bad:break
  plan={'slots':{},'template':t,'border_px':cfg.get('border_px',{}),'layout_margin_px':cfg.get('layout_margin_px',{})}
  for s in slots:
   if s in assigned:
    f=assigned[s];target,meta=processed[(s,f['id'])]
    plan['slots'][s]={'status':'generated','path':str(target),'relative_file':str(target.relative_to(out)),'source':f['relative'],'source_sha256':f['sha256'],'candidate_id':f['id'],'score':score(f,s,t,cfg),'meta':meta}
   else:
    target=work/(s+'-fallback.png');shutil.copy2(root/'assets/fallback'/(s+'.png'),target)
    plan['slots'][s]={'status':'fallback','path':str(target),'asset_source':'assets/fallback/'+s+'.png','reason':'没有满足资格或加工复核的候选','relative_file':str(target.relative_to(out))}
  write(out/'plan.json',plan)
  subprocess.run([str(build/'renderer'),str(root),str(out)],check=True)
  report={'status':'success','template':t,'candidate_files':len(paths),'unique_candidates':len(items),'duplicates_skipped':duplicates,'selected':plan['slots'],'rejections':rejections,'actual_models':['Apple Vision VNClassifyImageRequest','Apple Vision VNDetectFaceRectanglesRequest','Apple Vision VNDetectFaceCaptureQualityRequest','Apple Vision VNDetectHumanRectanglesRequest','Apple Vision VNDetectHumanBodyPoseRequest','Apple Vision VNGenerateForegroundInstanceMaskRequest'],'image_process_calls':process_calls,'paid_model_calls':0,'selection_cache_reused':False,'external_paths_required':['用户提供的图库'],'elapsed_seconds':round(time.monotonic()-start,2),'os':platform.mac_ver()[0],'machine':platform.machine(),'validation_scope':'本次自动运行成功；设备实测范围见交付记录'}
  write(out/'report.json',report);write(out/'status.json',{'status':'success','poster':'poster.png'})
  lines=['# 本次自动生成记录',f'候选 {len(paths)} 张；按内容去重后 {len(items)} 张。',f'实际加工 {process_calls} 次；模型为Apple Vision原生请求，付费调用0。','不使用旧选片清单、预抠图或旧成品。','自动运行成功；本机解压验证范围见交付记录。','']
  for s,v in plan['slots'].items():lines.append(f"- {s}: {v.get('source','指定兜底')} → {v['relative_file']} ({v['status']})")
  (out/'本次记录.md').write_text('\n'.join(lines)+'\n');print('SUCCESS',out/'poster.png',flush=True)
 except Exception as e:
  write(out/'status.json',{'status':'error','error_type':type(e).__name__,'message':str(e),'fallback_not_used_to_hide_error':True});raise
if __name__=='__main__':
 try:main()
 except Exception as e:print('ERROR:',e,file=sys.stderr);sys.exit(2)
