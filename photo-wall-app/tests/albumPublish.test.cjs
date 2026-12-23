const {test}=require('node:test');const assert=require('node:assert/strict');const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function fixture({petError=false,fivePetResult,timing,selection={},generalReady=true,ready=true,failSync=false,albumIds=[],collectionIds=[],unsuitable=false,matchingVersion='photo-fit-v1',template='template_1',petCounts=[],currentRevisionComplete=true,stage='ready',completeAfter=Infinity,readinessExtra=()=>({}),catalog={templates:[{id:'template_1',qualified:true,width:960,height:1280}]}}={}){
 const calls=[];const contract='unified-recollections-v1';
 let syncs=0,checks=0;
 const deps={
 'expo-media-library':{getPermissionsAsync:async()=>({granted:true})},
 'local-photo-curation':{generatePetTrial:async(base,token,progress,selection)=>{calls.push({path:'pet',selection});if(petError)throw Error('request timed out');if(unsuitable)return{unsuitable:'true'};return{wallId:'pet',imagePath:'/pet.png',title:'宠物'}},generateFivePetTrial:async(base,token,progress,selection)=>{calls.push({path:'five-pet',selection});if(fivePetResult)return fivePetResult();return{wallId:'five-pet',imagePath:'/five-pet.png',title:'五宠拼贴',templateId:'pets.five_pet_collage'}}},
 'react-native':{Platform:{OS:'ios'}},
 './photoPreferences':{defaultPreferences:{version:2,selected:[]},preferredAlbumIds:()=>albumIds,preferredCollectionIds:()=>collectionIds,preferenceSources:()=>albumIds.length||collectionIds.length?[...albumIds.map(id=>'album:'+id),...collectionIds.map(id=>'picked:'+id)]:['all'],preferenceFilters:()=>({filters:['local_people','travel']})},
 './syncRecognizedAlbum':{syncRecognizedAlbum:async(...args)=>{calls.push({path:'sync',limits:args.at(-1)});if(failSync)throw Error('network unavailable');return ++syncs>=completeAfter}},
 './recognizedContent':{selectionContract:contract,},
 './displayApi':{headers:()=>({'X-Account-Token':'test'}),imageUrl:(_,p)=>`https://test${p}`,api:async(base,path,options)=>{calls.push({path,options});if(path==='/api/templates')return catalog;if(path==='/api/selection/readiness' && JSON.parse(options.body).template==='template_1')return{contract,ready:generalReady};if(path==='/api/selection/readiness')return{contract,ready,matchingVersion,currentRevisionComplete,stage,template,renderer:template==='template_1'?'cloud':template==='pets.five_pet_collage'?'native-five-pet':'native-pet',match:{petCount:petCounts[Math.min(checks++,petCounts.length-1)]},reason:'recognition pending',...readinessExtra(options.headers,checks)};return{wall_id:'w',image_url:'/output/w.png'}}},
 };
 const box={exports:{},require:n=>deps[n],Error,AbortController,setTimeout:callback=>setTimeout(callback,0),clearTimeout};vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/albumPublish.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2020}}).outputText,box);
 return {calls,run:()=>box.exports.prepareAlbumWall({apiBase:'https://test',deviceId:'a'},new AbortController().signal,()=>{},undefined,undefined,'',false,timing,selection)};
}
test('real selections use unified routing and contract for readiness and generation',async()=>{const f=fixture();await f.run();const generation=f.calls.at(-1);assert.equal(generation.path,'/api/generate');assert.equal(generation.options.headers['X-Selection-Contract'],'unified-recollections-v1');const body=JSON.parse(generation.options.body);assert.deepEqual(body.filters,['local_people','travel']);assert.equal(body.selection_contract,'unified-recollections-v1');assert.equal(body.device_id,'a');});
for(const options of [{failSync:true,ready:false},{ready:false}])test(`unsafe generation blocked: ${JSON.stringify(options)}`,async()=>{const f=fixture(options);await assert.rejects(f.run());assert.equal(f.calls.some(c=>c.path==='/api/generate'),false)});
test('template one never silently falls back or uploads without a usable template',async()=>{const f=fixture({catalog:{templates:[]}});await assert.rejects(f.run(),/模板一/);assert.equal(f.calls.some(c=>c.path==='sync'),false)});

test('automatic matching selects pet renderer and carries photo scope without generic generation',async()=>{const f=fixture({template:'pets.blue-sky-green-field'});await f.run();assert.equal(f.calls.some(c=>c.path==='/api/generate'),false);const pet=f.calls.find(c=>c.path==='pet');assert.deepEqual(JSON.parse(JSON.stringify(pet.selection)),{automatic:true,sources:['all'],filters:['local_people','travel'],exclude_filters:[]});});
test('old server auto alias must not masquerade as real matching',async()=>{const f=fixture({matchingVersion:'old'});await assert.rejects(f.run(),/自动模板匹配/);assert.equal(f.calls.some(c=>c.path==='/api/generate'||c.path==='pet'),false);});

test('selected albums reach the automatic matcher and native pet renderer unchanged',async()=>{const f=fixture({template:'pets.blue-sky-green-field',albumIds:['favorites']});await f.run();const readiness=f.calls.find(c=>c.path==='/api/selection/readiness');assert.deepEqual(JSON.parse(readiness.options.body).selection_sources,['album:favorites']);assert.equal(f.calls.find(c=>c.path==='pet').selection.sources[0],'album:favorites');});
test('unsuitable pet composition rechecks general template before generation',async()=>{const f=fixture({template:'pets.blue-sky-green-field',unsuitable:true});await f.run();const requests=f.calls.filter(c=>c.path==='/api/selection/readiness');assert.equal(requests.length,3);assert.equal(JSON.parse(requests[2].options.body).template,'template_1');assert.equal(JSON.parse(f.calls.at(-1).options.body).template,'template_1');});

test('suitable pet and general templates avoid consecutive repetition',async()=>{
 const f=fixture({template:'pets.blue-sky-green-field',selection:{previousTemplate:'pets.blue-sky-green-field'}});
 const wall=await f.run();assert.equal(wall.templateId,'template_1');assert.equal(f.calls.some(c=>c.path==='pet'),false);
 const next=fixture({template:'pets.blue-sky-green-field',selection:{previousTemplate:'template_1'}});
 assert.equal((await next.run()).templateId,'pets.blue-sky-green-field');
});
test('variety never overrides a failed general-template admission',async()=>{
 const f=fixture({template:'pets.blue-sky-green-field',generalReady:false,selection:{previousTemplate:'pets.blue-sky-green-field'}});
 assert.equal((await f.run()).templateId,'pets.blue-sky-green-field');
 assert.equal(f.calls.some(c=>c.path==='/api/generate'),false);
});
test('no pet candidates means no forced pet template even after a general wall',async()=>{
 const f=fixture({selection:{previousTemplate:'template_1'}});assert.equal((await f.run()).templateId,'template_1');assert.equal(f.calls.some(c=>c.path==='pet'),false);
});
test('explicit polaroid Drop checks its template and does not run automatic pet matching',async()=>{
 const f=fixture({selection:{requestedTemplate:'template_1'}});assert.equal((await f.run()).templateId,'template_1');
 assert.equal(JSON.parse(f.calls.find(c=>c.path==='/api/selection/readiness').options.body).template,'template_1');
});

test('picker selection scope is shared by syncing, readiness, generation and pet matching',async()=>{
 for(const template of ['template_1','pets.blue-sky-green-field']){
  const f=fixture({template,collectionIds:['picked-123']});await f.run();
  assert.equal(f.calls.some(c=>c.path==='sync'),false);
  assert.deepEqual(JSON.parse(f.calls.find(c=>c.path==='/api/selection/readiness').options.body).selection_sources,['picked:picked-123']);
  const finish=f.calls.at(-1);
  assert.deepEqual(JSON.parse(JSON.stringify(template==='template_1'?JSON.parse(finish.options.body).selection_sources:finish.selection.sources)),['picked:picked-123']);
 }
});

test('automatic pet timeout recovers only through a ready general template',async()=>{
 const f=fixture({petError:true,template:'pets.blue-sky-green-field'});
 assert.equal((await f.run()).templateId,'template_1');
 const noFallback=fixture({petError:true,generalReady:false,template:'pets.blue-sky-green-field'});
 await assert.rejects(noFallback.run());
 assert.equal(noFallback.calls.some(c=>c.path==='/api/generate'),false);
});
test('expired automatic task never starts fallback generation',async()=>{
 const f=fixture({petError:true,template:'pets.blue-sky-green-field',selection:{deadlineAt:1}});
 await assert.rejects(f.run(),/timed out/);
 assert.equal(f.calls.some(c=>c.path==='/api/generate'),false);
});

test('ready unscoped cache survives failed bounded freshness upload',async()=>{const f=fixture({failSync:true});await f.run();assert.equal(f.calls.filter(c=>c.path==='sync').length,1);assert.equal(f.calls.find(c=>c.path==='sync').limits.maxUploads,3);assert.equal(f.calls.at(-1).path,'/api/generate');});
test('unready cache synchronizes before returning not-ready',async()=>{const f=fixture({ready:false});await assert.rejects(f.run());assert.equal(f.calls.filter(c=>c.path==='sync').length,2);assert.equal(f.calls.filter(c=>c.path==='/api/selection/readiness').length,3);});

function petDrop(options) {
 return fixture({template:'pets.five_pet_collage',selection:{requireFivePet:true},...options});
}

test('Pet Drop supplements the selected album in batches before starting with five candidates',async()=>{
 const f=petDrop({petCounts:[1,3,5],albumIds:['pets']});
 assert.equal((await f.run()).templateId,'pets.five_pet_collage');
 assert.deepEqual(f.calls.map(c=>c.path),['/api/templates','/api/selection/readiness','sync','/api/selection/readiness','sync','/api/selection/readiness','five-pet']);
 for(const {limits} of f.calls.filter(c=>c.path==='sync')) {
  assert.equal(limits.albumIds[0],'pets');
  assert.equal(limits.maxPages,1);
  assert.equal(limits.maxUploads,12);
 }
 assert.deepEqual(f.calls.at(-1).selection.selection_sources,['album:pets']);
});

test('Pet Drop keeps sufficient cached candidates when freshness fails',async()=>{
 const f=petDrop({petCounts:[5],failSync:true});
 await f.run();
 assert.equal(f.calls.filter(c=>c.path==='sync').length,1);
 assert.equal(f.calls.at(-1).path,'five-pet');
});

test('Pet Drop waits for indexing after the authorized source is scanned',async()=>{
 const f=petDrop({petCounts:[1,1,5],completeAfter:1});
 await f.run();
 assert.equal(f.calls.filter(c=>c.path==='sync').length,2);
 assert.equal(f.calls.at(-1).path,'five-pet');
});

test('Pet Drop keeps the screen unchanged with one candidate after a bounded scan',async()=>{
 const f=petDrop({petCounts:[1]});
 await assert.rejects(f.run(),/已整理的照片中有 1 张宠物候选.*重试可继续补传/);
 assert.equal(f.calls.filter(c=>c.path==='sync').length,7);
 assert.equal(f.calls.some(c=>c.path==='five-pet'||c.path==='/api/generate'),false);
});

const exhausted = {ready:true,code:'pet_candidates_exhausted',petScanVersion:'complete-v1',action:'generate'};
test('Pet Drop confirms the entire source and the current cloud revision before using 1–4 candidates',async()=>{
 for (const count of [1,2,3,4]) {
  const limits=count%2 ? {albumIds:['pets']} : {};
  const scans=[];
  const deadlineAt=Date.now()+1800000;
  const f=petDrop({...limits,ready:false,petCounts:[count],completeAfter:1,selection:{requireFivePet:true,deadlineAt},
   readinessExtra:headers=>{
    assert.equal(headers['X-Echo-Requested-Template'],'pets.five_pet_collage');
    scans.push(headers['X-Echo-Pet-Scan']);
    if(!scans.at(-1))return {};
    return scans.at(-2) ? exhausted : {stage:'provisional',currentRevisionComplete:false};
   }});
  assert.equal((await f.run()).wallId,'five-pet');
  // Unscoped freshness can return true but does not establish a complete phone scan.
  assert.deepEqual(scans,[undefined,...(limits.albumIds ? [] : [undefined]),'complete-v1','complete-v1']);
  const batches=f.calls.filter(c=>c.path==='sync'&&!c.limits.recentOnly);
  assert.equal(batches.length,1);
  assert.equal(batches[0].limits.requireConfirmedScan,true);
  assert.equal(f.calls.at(-1).selection.deadlineAt,deadlineAt);
 }
});
test('Pet Drop rejects unconfirmed, unavailable, stale or empty small pools',async()=>{
 for(const extra of [{petScanVersion:undefined},{petScanVersion:'complete-v0'},{ready:false},
    {code:'pet_renderer_unavailable'},{action:'wait'},{currentRevisionComplete:false},
    {stage:'provisional'},{match:{petCount:0}},{matchingVersion:'old'}]){
  const f=petDrop({albumIds:['pets'],petCounts:[4],completeAfter:1,readinessExtra:()=>({...exhausted,...extra})});
  await assert.rejects(f.run());
  assert.equal(f.calls.some(c=>c.path==='five-pet'||c.path==='/api/generate'),false);
 }
});
test('Pet Drop never treats the six batch limit as a completed scan even if the service reports exhaustion',async()=>{
 const f=petDrop({collectionIds:['picked'],petCounts:[4],readinessExtra:()=>exhausted});
 await assert.rejects(f.run(),/重试可继续补传/);
 assert.equal(f.calls.filter(c=>c.path==='sync').length,6);
 assert.equal(f.calls.some(c=>c.options?.headers?.['X-Echo-Pet-Scan']||c.path==='five-pet'),false);
});

test('unknown pet count is never reported as zero or a preference problem',async()=>{
 const f=petDrop({petCounts:[],completeAfter:1});
 await assert.rejects(f.run(),error=>/尚未识别完成/.test(error.message)&& !/0 张|照片偏好/.test(error.message));
 assert.equal(f.calls.some(c=>c.path==='five-pet'),false);
});
test('finished upload with active cloud recognition is not insufficient pets',async()=>{
 const f=petDrop({petCounts:[0],completeAfter:1,currentRevisionComplete:false,stage:'provisional'});
 await assert.rejects(f.run(),/尚未识别完成/);
});
test('cloud analysis failure is not a zero-pet result',async()=>{
 const f=petDrop({petCounts:[0],completeAfter:1,currentRevisionComplete:false,stage:'failed'});
 await assert.rejects(f.run(),/识别本次未完成/);
});
test('completed all-library result does not tell user to change nonexistent source preference',async()=>{
 const f=petDrop({petCounts:[0],completeAfter:1});
 await assert.rejects(f.run(),error=>/0 张/.test(error.message)&&/添加更多/.test(error.message)&& !/照片偏好/.test(error.message));
});


test('five-pet analysis stops on every terminal selection failure and records only allowlisted codes',async()=>{
 for(const [failure,reason] of [
  ['no_eligible','no_eligible'],['pending','pending'],['analysis_failed','analysis_failed'],
  ['invalid_plan','invalid_plan'],['private model detail','invalid_plan'],[undefined,'invalid_plan']
 ]) {
  const events=[];
  const timing={mark:(event,details)=>events.push({event,...details}),measure:(_event,work)=>work()};
  const f=petDrop({albumIds:['pets'],petCounts:[6],timing,fivePetResult:async()=>({petFailure:failure})});
  await assert.rejects(f.run(),{code:reason==='no_eligible'?'pet_no_eligible':'pet_analysis'});
  assert.equal(f.calls.filter(c=>c.path==='five-pet').length,1);
  assert.equal(f.calls.some(c=>c.path==='/api/generate'),false);
  assert.equal(events.find(e=>e.event==='template_matched').petCandidateCount,6);
  assert.deepEqual(events.at(-1),{event:'pet_selection_failed',templateId:'pets.five_pet_collage',petReason:reason});
 }
});
test('five-pet valid fallback and full plans preserve selection counts while rejecting empty renders',async()=>{
 for(const count of [0,1,4,5]) {
  const events=[];
  const timing={mark:(event,details)=>events.push({event,...details}),measure:(_event,work)=>work()};
  const f=petDrop({albumIds:['pets'],petCounts:[6],timing,fivePetResult:async()=>({
   wallId:'wall',imagePath:'/wall.jpg',templateId:'pets.five_pet_collage',selectedCount:String(count)
  })});
  if(count===0) await assert.rejects(f.run(),{code:'pet_analysis'});
  else {
   assert.equal((await f.run()).wallId,'wall');
   assert.deepEqual(events.at(-1),{event:'pet_selection_confirmed',templateId:'pets.five_pet_collage',selectedCount:count});
  }
 }
});
test('five-pet native transport failures retain their codes',async()=>{
 for(const code of [-1001,-1009]) {
  const f=petDrop({petCounts:[5],fivePetResult:async()=>{throw Object.assign(new Error('network'),{code})}});
  await assert.rejects(f.run(),{code});
 }
});
