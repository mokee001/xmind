const {test}=require('node:test'); const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function moduleFrom(path, dependencies={}) { const box={exports:{},require:name=>dependencies[name],Date,FormData,AbortController,setTimeout,clearTimeout,JSON,Error}; vm.runInNewContext(ts.transpileModule(fs.readFileSync(path,'utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,box); return box.exports; }
const schedule=moduleFrom('src/display/schedule.ts');
const dailyTemplateModes=moduleFrom('src/display/dailyTemplateModes.ts');
test('05:00 local boundary, restart dedupe and retry backoff',()=>{
 const before=new Date(2026,9,20,4,59),at=new Date(2026,9,20,5,0),done=schedule.dailySlot(before);
 assert.equal(schedule.isDue(before,done),false); assert.equal(schedule.isDue(at,done),true);
 assert.equal(schedule.isDue(at,schedule.dailySlot(at)),false);
 assert.equal(schedule.isDue(at,done,at.getTime()+1000),false);
 assert.equal(schedule.isDue(new Date(2026,9,23,8),done),true);
});
function harness(shared, overrides = {}){
 let routes=[], files=shared?.files || {}, ledger=shared?.ledger || {records:[]}, sends=0, prepares=0, fail=false, device={device_id:'a',claimed:true,revision:'old'};
 let prepareGate,prepareError,readError,unbindError,pendingUnbind=false,networkState='available',permissionGranted=true,deviceLink; let ids=0; let resolution; const requests=[];
 const binding={deviceId:'a',accountToken:'secret',apiBase:'https://test'};
 const recovery=moduleFrom('src/display/displayRecovery.ts');
 const displayStatus=moduleFrom('src/display/displayStatus.ts',{'./displayRecovery':recovery});
 const automation=moduleFrom('src/display/automation.ts',{
 './dailyTemplateModes':dailyTemplateModes,
 '../device/bleProvisioning':{inspectBoundDevice:async()=>deviceLink},
 '../device/deviceCheck':moduleFrom('src/device/deviceCheck.ts'),
 './displayRecovery':recovery, '../permissions/readAccess':{readAccess:async()=>({network:networkState})},
 'expo-media-library':{getPermissionsAsync:async()=>({granted:permissionGranted,accessPrivileges:permissionGranted?'all':'none'})},
 './displayFeedback':moduleFrom('src/display/displayFeedback.ts',{'./displayRecovery':recovery}),
 './albumMaintenance':{maintainAlbum:async()=>{},pauseAlbumMaintenance:async()=>{},isAlbumMaintenanceRunning:()=>false},
 '../photoReview.cjs':require('../src/photoReview.cjs'),
 './petPreparation':{preparePetPool:async()=>{}},
 './displayTiming':{newTimingId:()=> `test-trace-${++ids}`,timingNow:()=>Date.now(),recordTiming:async()=>{},createDisplayTiming:(_,id)=>({id,mark:async()=>{},measure:async(event,work)=>work()})},
 '../login/loginSession':{restoreLogin:async()=> '1'}, './firstDisplayPreparation':{cancelFirstDisplayPreparation:()=>{},prepareFirstDisplay:async(phone,progress)=>{prepares++;progress('正在挑选照片 1/8');if(prepareGate)await prepareGate;if(prepareError)throw Error(prepareError);return {uri:'/prepared.jpg'};}},
 'expo-asset':{Asset:{fromModule:()=>({localUri:'/opening.jpg',downloadAsync:async()=>{}})}},
 'react-native':{Platform:{OS:'ios'}},'expo-secure-store':{},
 'expo-file-system/legacy':{getInfoAsync:async p=>({exists:p in files}),readAsStringAsync:async p=>files[p],copyAsync:async()=>{},writeAsStringAsync:async(p,v)=>{files[p]=v;}},
 'expo-background-task':{},'expo-task-manager':{isTaskDefined:()=>true},
 './displayStorage':{loadBinding:async()=>binding,ledgerDirectory:async()=>'/d/',loadLedger:async()=>ledger,saveLedger:async(d,l)=>{ledger=l;},cachePreview:async()=>'/saved'},
 './displayApi':{readDevice:async()=>{if(readError)throw (readError instanceof Error ? readError : Error(readError));return device},headers:()=>({}),api:async(base,path,options)=>{routes.push(path);requests.push(options); if(path.includes('/publish-tasks/')) { if(resolution instanceof Error) throw resolution; return resolution; } if(path.endsWith('/publish')) assert.ok(options.body instanceof FormData); sends++;if(fail)throw (fail instanceof Error ? fail : new Error('network lost')); return {device:{device_id:'a'},revision:'new'};}},
 './photoPreferences':{preferenceSources:()=>['all'],preferenceFilters:()=>({filters:[]}),loadPhotoPreferences:async()=>({version:2,selected:[]})}, './unbindDevice':{unbindDevice:async()=>{if(unbindError)throw Error(unbindError)},hasPendingUnbind:async()=>pendingUnbind},
 './displayStatus':displayStatus,
 './displayFlow':moduleFrom('src/display/displayFlow.ts'), './albumPublish':{prepareAlbumWall:async(binding,signal,progress,onPhase,preferences)=>{assert.equal(preferences.version,2);onPhase('syncing');onPhase('generating');prepares++;return{wallId:'wall',uri:'https://test/output/x',title:'test'};}}, './schedule':schedule,
 ...overrides,
 });
 return {automation,files,set resolution(v){resolution=v},set deviceLink(v){deviceLink=v},set network(v){networkState=v},set permission(v){permissionGranted=v},routes,requests,displayStatus,binding,set unbindError(v){unbindError=v},set pendingUnbind(v){pendingUnbind=v},set prepareGate(v){prepareGate=v},set prepareError(v){prepareError=v},set readError(v){readError=v},get sends(){return sends},get prepares(){return prepares},set fail(v){fail=v},get ledger(){return ledger},set ledger(v){ledger=v},set device(v){device=v}};
}
function backgroundHarness(interval, bound = true) {
 const bg = {
   login: '1', account: '1', available: true, task: undefined,
   options: interval ? {minimumInterval: interval} : null, registrations: [], removals: 0,
   pauses: 0, maintenance: [], registrationFailure: null, maintenanceError: false,
 };
 const h = harness(undefined, {
   ...(!bound ? {'./displayStorage': {loadBinding: async () => null}} : {}),
   '../login/loginSession': {restoreLogin: async () => bg.login, clearLogin: async () => {bg.login = null;}},
   '../login/sessionLifecycle': {revokeLoginSession: async () => {}},
   'expo-secure-store': {
     getItemAsync: async () => bg.account,
     setItemAsync: async (_, value) => {await bg.writeGate; bg.account = value;},
     deleteItemAsync: async () => {bg.account = null;},
   },
   'expo-task-manager': {
     isTaskDefined: () => false,
     defineTask: (name, run) => {assert.equal(name, 'echo-daily-album'); bg.task = run;},
     getTaskOptionsAsync: async () => bg.options,
   },
   'expo-background-task': {
     BackgroundTaskStatus: {Available: 1}, getStatusAsync: async () => bg.available ? 1 : 0,
     BackgroundTaskResult: {Success: 'ok', Failed: 'failed'},
     unregisterTaskAsync: async () => {bg.removals++; bg.options = null;},
     registerTaskAsync: async (_, options) => {
       bg.registrations.push(options.minimumInterval);
       const failure = bg.registrationFailure; bg.registrationFailure = null;
       if (failure === 'throw') throw Error('registration failed');
       // Expo silently ignores duplicate task names or unavailable scheduling.
       if (!bg.options && failure !== 'skip') bg.options = options;
     },
   },
   './albumMaintenance': {
     pauseAlbumMaintenance: async () => {bg.pauses++;},
     maintainAlbum: async (...args) => {bg.maintenance.push(args); if (bg.maintenanceError) throw Error('upload failed');},
   },
 });
 return Object.assign(h, {bg});
}

test('fresh registration and migration from 60 minutes produce just one 15-minute task across callers', async () => {
 for (const initial of [undefined, 60, 15]) {
   const {automation, bg} = backgroundHarness(initial);
   const results = await Promise.all([1, 2, 3].map(() => automation.activateAutomation('1')));
   assert.deepEqual(results, [true, true, true]);
   assert.equal(bg.options.minimumInterval, 15);
   assert.equal(bg.removals, initial === 60 ? 1 : 0);
   assert.deepEqual(bg.registrations, initial === 15 ? [] : [15]);
 }
});

test('failed or silently skipped upgrade restores the prior interval and allows a later retry', async () => {
 for (const failure of ['throw', 'skip']) {
   const {automation, bg} = backgroundHarness(60);
   bg.registrationFailure = failure;
   await assert.rejects(automation.activateAutomation('1'), /registration/);
   assert.equal(bg.options.minimumInterval, 60);
   assert.equal(await automation.activateAutomation('1'), true);
   assert.deepEqual(bg.registrations, [15, 60, 15]);
   assert.equal(bg.options.minimumInterval, 15);
 }
});

test('unavailable scheduling leaves the old task intact and stale login cannot activate a worker', async () => {
 const {automation, bg} = backgroundHarness(60);
 bg.available = false;
 assert.equal(await automation.activateAutomation('1'), false);
 bg.available = true;
 assert.equal(await automation.activateAutomation('2'), false);
 assert.equal(bg.account, '1'); assert.equal(bg.removals, 0);
 assert.equal(await automation.activateAutomation('1'), true);
 assert.deepEqual(bg.registrations, [15]);
});

test('inactive polls and backoff do not interrupt album work or contact the device, real jobs and receipts do', async () => {
 const h = backgroundHarness();
 h.ledger = {records: [{title: 'existing'}]};
 h.readError = 'unnecessary device request';
 const now = new Date(2026, 11, 17, 8);
 h.files['/d/automation.json'] = JSON.stringify({completed: schedule.dailySlot(now)});
 await h.automation.syncAlbum('1', 'check');
 await h.automation.syncAlbum('1', 'auto', undefined, now);
 h.files['/d/automation.json'] = JSON.stringify({completed: 0, retryAfter: now.getTime() + 60000});
 await h.automation.syncAlbum('1', 'auto', undefined, now);
 assert.equal(h.bg.pauses, 0);
 h.readError = null;
 await h.automation.syncAlbum('1', 'auto', undefined, new Date(now.getTime() + 60000));
 assert.equal(h.sends, 1); assert.equal(h.bg.pauses, 1);
 await h.automation.syncAlbum('1', 'check');
 assert.equal(h.sends, 1); assert.equal(h.bg.pauses, 2);
});

test('background upload runs without a binding and after daily failure; an upload failure does not stop publication', async () => {
 const unbound = backgroundHarness(undefined, false);
 assert.equal(await unbound.bg.task(), 'ok');
 assert.equal(unbound.bg.pauses, 0);
 assert.deepEqual(unbound.bg.maintenance, [['1', false, true]]);
 const offline = backgroundHarness();
 offline.readError = 'Network request failed';
 assert.equal(await offline.bg.task(), 'failed');
 assert.deepEqual(offline.bg.maintenance, [['1', false, true]]);
 const broken = backgroundHarness();
 broken.bg.maintenanceError = true;
 assert.equal(await broken.bg.task(), 'failed');
 assert.equal(broken.sends, 1);
 assert.deepEqual(broken.bg.maintenance, [['1', false, true]]);
});

test('the background worker never publishes or maintains for a signed-out or switched account', async () => {
 const h = backgroundHarness();
 h.bg.login = null;
 assert.equal(await h.bg.task(), 'ok');
 h.bg.login = '2';
 assert.equal(await h.bg.task(), 'ok');
 assert.equal(h.bg.pauses, 0);
 h.bg.login = '1';
 let release;
 h.prepareGate = new Promise(resolve => {release = resolve;});
 const running = h.bg.task();
 await new Promise(resolve => setImmediate(resolve));
 assert.equal(h.prepares, 1);
 h.bg.login = '2'; release();
 assert.equal(await running, 'ok');
 assert.equal(h.sends, 0); assert.deepEqual(h.bg.maintenance, []);
});

test('logout clears a racing registration and cannot be undone by a delayed secure-store write', async () => {
 const {automation, bg} = backgroundHarness();
 let release;
 bg.writeGate = new Promise(resolve => {release = resolve;});
 const activation = automation.activateAutomation('1');
 await new Promise(resolve => setImmediate(resolve));
 const logout = automation.logoutAccount();
 await new Promise(resolve => setImmediate(resolve));
 release(); await Promise.all([activation, logout]);
 assert.equal(bg.account, null); assert.equal(bg.login, null);
});

test('pending unbind pauses automatic checks silently but manual publishing remains blocked', async () => {
 const h=harness();h.pendingUnbind=true;
 await h.automation.syncAlbum('1','auto');await h.automation.syncAlbum('1','check');
 assert.equal(h.displayStatus.getDisplayStatus('1').phase,'idle');
 await assert.rejects(h.automation.syncAlbum('1','manual'),/解绑尚未确认/);
 assert.equal(h.prepares,0);assert.equal(h.sends,0);
 h.pendingUnbind=false;await h.automation.syncAlbum('1','manual');assert.equal(h.sends,1);
});
test('simulation before five does not upload or send',async()=>{const h=harness();await h.automation.syncAlbum('1','test',()=>{},new Date(2026,9,21,4,59));assert.equal(h.prepares,0);assert.equal(h.sends,0);});
test('simulation at five sends real flow without advancing production date',async()=>{const h=harness();await h.automation.syncAlbum('1','test',()=>{},new Date(2099,9,21,5));assert.equal(h.sends,1);assert.equal(JSON.parse(h.files['/d/automation.json']).completed,schedule.dailySlot(new Date()));});
test('manual and scheduled execution cannot publish concurrently',async()=>{const h=harness();await Promise.all([h.automation.syncAlbum('1','manual'),h.automation.syncAlbum('1','manual')]);assert.equal(h.sends,1);});
test('ambiguous send is persisted and blocks blind duplicate publication',async()=>{const h=harness();h.fail=true;await assert.rejects(h.automation.syncAlbum('1','manual'));h.fail=false;await h.automation.syncAlbum('1','manual');assert.equal(h.sends,1);});

test('scheduled status check writes home history only after the exact device ACK',async()=>{
 const h=harness(); await h.automation.syncAlbum('1','manual');
 assert.equal(h.ledger.records.length,0);
 h.device={device_id:'a',revision:'new',displayed_revision:'old',state:'refreshing'};
 await h.automation.syncAlbum('1','check'); assert.equal(h.ledger.records.length,0);
 h.device={device_id:'a',revision:'new',displayed_revision:'new',state:'displayed'};
 await h.automation.syncAlbum('1','check'); assert.equal(h.ledger.records.length,1);
 await h.automation.syncAlbum('1','check'); assert.equal(h.ledger.records.length,1);
});

for (const mode of ['first', 'manual', 'test']) test(`${mode}: loading spans upload through device ACK and emits persisted success once`,async()=>{
 const h=harness(), phases=[]; h.displayStatus.subscribeDisplayStatus((phone,status)=>phases.push(status));
 await h.automation.syncAlbum('1',mode,()=>{},new Date(2099,9,21,5));
 assert.ok(phases.some(s=>s.phase==='generating'));
 assert.equal(phases[0].source,mode==='manual'?'manual':'automatic');
 assert.equal(h.displayStatus.getDisplayStatus('1').phase,'refreshing');
 assert.equal(h.ledger.successNotification,undefined);
 h.device={device_id:'a',revision:'new',displayed_revision:'new',state:'displayed'};
 await h.automation.syncAlbum('1','check');
 assert.equal(h.displayStatus.getDisplayStatus('1').phase,'idle');
 assert.equal(h.ledger.successNotification,'new');
 h.ledger={...h.ledger,successNotification:undefined};
 await h.automation.syncAlbum('1','check');assert.equal(h.ledger.successNotification,undefined);
});
test('device failure unlocks retry instead of leaving a permanent loading button',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 h.device={device_id:'a',revision:'new',state:'error',error:'hardware failed'};
 await assert.rejects(h.automation.syncAlbum('1','check'),/hardware failed/);
 assert.equal(h.displayStatus.getDisplayStatus('1').phase,'idle');assert.equal(h.ledger.pending,undefined);
});

test('daily automatic job publishes the same loading phases as first sync',async()=>{
 const h=harness();h.files['/d/automation.json']=JSON.stringify({completed:0});
 const phases=[];h.displayStatus.subscribeDisplayStatus((phone,status)=>phases.push(status));
 await h.automation.syncAlbum('1','auto');
 assert.equal(h.sends,1);assert.ok(phases.some(s=>s.phase==='syncing' && s.source==='automatic'));
 assert.equal(h.displayStatus.getDisplayStatus('1').phase,'refreshing');
});
test('failed first preparation retries automatically after backoff even on the same day',async()=>{
 const h=harness();h.files['/d/automation.json']=JSON.stringify({completed:schedule.dailySlot(new Date()),error:'recognition pending',retryAfter:Date.now()-1});
 await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);
});

test('first prepared image reuses upload publish; cloud-generated wall reuses publish-last-wall', async()=>{
 const first=harness(); await first.automation.syncAlbum('1','first');
 assert.deepEqual(first.routes, ['/api/devices/a/publish']);
 assert.equal(first.ledger.records.length,0); assert.equal(first.ledger.pending.title,'我的一天');
 const later=harness();later.ledger={records:[{title:'已有投屏'}]}; await later.automation.syncAlbum('1','manual');
 assert.deepEqual(later.routes,['/api/devices/a/publish-last-wall']);
});

test('opening artwork uploads directly without album generation or a selection round trip', async()=>{
 const h=harness(), phases=[]; h.displayStatus.subscribeDisplayStatus((phone,status)=>phases.push(status.phase));
 await h.automation.syncAlbum('1','default');
 assert.deepEqual(h.routes,['/api/devices/a/publish']); assert.equal(h.prepares,0);
 assert.equal(h.ledger.pending.title,'开屏画面'); assert.equal(h.ledger.records.length,0);
 assert.ok(phases.includes('sending')); assert.ok(!phases.includes('syncing')); assert.ok(!phases.includes('generating'));
 assert.equal(h.displayStatus.getDisplayStatus('1').phase,'refreshing');
});
for (const title of ['默认画面（临时测试）','开屏画面']) test(`${title} history does not prevent first album preparation`, async()=>{
 const h=harness();h.ledger={records:[{title}]};await h.automation.syncAlbum('1','manual');
 assert.equal(h.prepares,1);assert.deepEqual(h.routes,['/api/devices/a/publish']);
 assert.equal(h.ledger.pending.title,'我的一天');
});


test('an immediately claimed task blocks bursts across all display entrances and survives new observers',async()=>{
 const h=harness();let release;h.prepareGate=new Promise(resolve=>release=resolve);
 const first=h.automation.syncAlbum('1','manual');
 // Wait for the first task to reach actual preparation, not just its first await.
 while(!h.prepares) await new Promise(resolve=>setImmediate(resolve));
 const before=h.displayStatus.getDisplayStatus('1');
 assert.equal(before.phase,'generating');assert.equal(before.task.detail,'正在挑选照片 1/8');
 assert.ok(JSON.parse(h.files['/d/automation.json']).task.id);
 await h.automation.restoreDisplayTask('1','/d/');
 assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'active');
 await Promise.all(['manual','pet','default','template','auto','test'].map(mode=>h.automation.syncAlbum('1',mode)));
 assert.equal(h.prepares,1);assert.equal(h.sends,0);
 release();await first;assert.equal(h.sends,1);
 assert.equal(h.requests[0].headers['Idempotency-Key'],before.task.id);
});

test('process restart automatically resumes preparation with the same task and deadline',async()=>{
 const h=harness();h.prepareError='app paused';await assert.rejects(h.automation.syncAlbum('1','manual'));
 const saved=JSON.parse(h.files['/d/automation.json']);saved.task.state='active';h.files['/d/automation.json']=JSON.stringify(saved);
 const restored=harness(h);await restored.automation.restoreDisplayTask('1','/d/');
 assert.equal(restored.displayStatus.getDisplayStatus('1').task.state,'active');
 const restart=JSON.parse(restored.files['/d/automation.json']);restart.task.retryAt=0;restored.files['/d/automation.json']=JSON.stringify(restart);
 await restored.automation.syncAlbum('1','auto');assert.equal(restored.prepares,1);assert.equal(restored.sends,1);
 assert.equal(JSON.parse(restored.files['/d/automation.json']).task.id,saved.task.id);
});

test('lost publication response can be reconciled by exact task receipt without publishing twice',async()=>{
 const h=harness();h.fail=true;await assert.rejects(h.automation.syncAlbum('1','manual'));
 const id=JSON.parse(h.files['/d/automation.json']).task.id;
 h.fail=false;h.device={device_id:'a',revision:'new',displayed_revision:'new',state:'displayed',publish_task:{id,revision:'new'}};
 await h.automation.syncAlbum('1','check');
 assert.equal(h.sends,1);assert.equal(h.ledger.records.length,1);
 assert.equal(JSON.parse(h.files['/d/automation.json']).draft,undefined);
 assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'succeeded');
});

test('receipt for another task cannot resolve an ambiguous send',async()=>{
 const h=harness();h.fail=true;await assert.rejects(h.automation.syncAlbum('1','manual'));
 h.device={device_id:'a',revision:'other',displayed_revision:'other',publish_task:{id:'someone-else',revision:'other'}};
 await h.automation.syncAlbum('1','check');
 assert.equal(h.sends,1);assert.equal(h.ledger.records.length,0);
 assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'active');
});

test('confirmation timeout stops spinning but retains the pending image and only checks',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');h.ledger.pending.acceptedAt=Date.now()-181000;const expired=JSON.parse(h.files['/d/automation.json']);expired.task.recoveryUntil=Date.now()-1;h.files['/d/automation.json']=JSON.stringify(expired);
 h.device={device_id:'a',revision:'new',state:'refreshing'};await h.automation.syncAlbum('1','check');
 assert.equal(h.displayStatus.getDisplayStatus('1').phase,'idle');
 assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'failed');
 assert.equal(h.displayStatus.displayButtonLabel(h.displayStatus.getDisplayStatus('1')),'重试投屏');
 await h.automation.syncAlbum('1','manual');assert.equal(h.sends,1);assert.ok(h.ledger.pending);
 h.device={device_id:'a',revision:'new',displayed_revision:'new'};await h.automation.syncAlbum('1','check');assert.equal(h.ledger.records.length,1);
});

test('an automatic check that observes success cannot also generate a second wall',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 const saved=JSON.parse(h.files['/d/automation.json']);saved.completed=0;h.files['/d/automation.json']=JSON.stringify(saved);
 h.device={device_id:'a',revision:'new',displayed_revision:'new'};
 await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);assert.equal(h.prepares,1);
 await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);
});

test('wait copy distinguishes preparation, device refresh and interrupted work',()=>{
 const h=harness(),task={id:'x',mode:'pet',phase:'generating',source:'manual',state:'active',startedAt:1000,updatedAt:1000,deadlineAt:601000,detail:'正在抠图'};
 let info=h.displayStatus.displayWaitInfo({phase:'generating',source:'manual',task},61000);
 assert.match(info.time,/预计还需约 3–7/);assert.equal(info.hint,'请保持 App 在前台');
 info=h.displayStatus.displayWaitInfo({phase:'refreshing',source:'manual',task:{...task,phase:'refreshing'}},61000);assert.equal(info.hint,'可离开 App');
 info=h.displayStatus.displayWaitInfo({phase:'idle',source:'manual',task:{...task,state:'uncertain'}},61000);assert.equal(info.hint,'暂未收到设备回应');
});


test('a failed device query still has a persisted traceable task',async()=>{
 const h=harness();h.readError='offline';await assert.rejects(h.automation.syncAlbum('1','manual'),/offline/);
 const task=JSON.parse(h.files['/d/automation.json']).task;assert.ok(task.id);assert.equal(task.state,'active');
 h.readError='';await h.automation.syncAlbum('1','manual');
 assert.equal(JSON.parse(h.files['/d/automation.json']).task.id,task.id);assert.equal(h.sends,1);
});


test('legacy interrupted send migrates to an uncertain task instead of an enabled fresh Drop',async()=>{
 const h=harness();h.files['/d/automation.json']=JSON.stringify({completed:0,draft:{sending:true,uri:'/old.jpg',title:'old'}});
 await h.automation.restoreDisplayTask('1','/d/');
 assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'active');
 await h.automation.syncAlbum('1','manual');assert.equal(h.sends,0);
});


test('confirmed hardware failure retries with a new publication key linked to the old task',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 const first=h.requests[0].headers['Idempotency-Key'];
 h.device={device_id:'a',revision:'new',state:'error',error:'hardware failed'};
 await assert.rejects(h.automation.syncAlbum('1','check'),/hardware failed/);
 await h.automation.syncAlbum('1','manual');
 assert.equal(h.sends,2);assert.notEqual(h.requests[1].headers['Idempotency-Key'],first);
 assert.equal(JSON.parse(h.files['/d/automation.json']).task.retryOf,first);
});


test('cloud uncertain response retains the journal and never blindly sends again',async()=>{
 const h=harness();h.fail=Object.assign(new Error('unknown cloud task'),{status:409,code:'display_task_uncertain'});
 await assert.rejects(h.automation.syncAlbum('1','manual'));
 assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'active');
 assert.equal(JSON.parse(h.files['/d/automation.json']).draft.sending,true);
 h.fail=false;await h.automation.syncAlbum('1','manual');assert.equal(h.sends,1);
});

test('busy cloud device keeps prepared artwork for retry without repeating album preparation',async()=>{
 const h=harness();h.fail=Object.assign(new Error('device busy'),{status:409,code:'display_task_busy'});
 await assert.rejects(h.automation.syncAlbum('1','manual'));
 const id=h.requests[0].headers['Idempotency-Key'];
 assert.equal(JSON.parse(h.files['/d/automation.json']).draft.sending,false);
 h.fail=false;await h.automation.syncAlbum('1','manual');
 assert.equal(h.prepares,1);assert.equal(h.requests[1].headers['Idempotency-Key'],id);
});


test('opening artwork replaces a failed unsent pet task without resuming pet generation', async()=>{
 const h=harness();h.files['/d/automation.json']=JSON.stringify({completed:0,task:{id:'old-pet',mode:'pet',state:'failed',phase:'generating'},error:'no pets'});
 await h.automation.syncAlbum('1','default');
 assert.equal(h.sends,1);assert.equal(h.prepares,0);
 assert.equal(h.ledger.pending.title,'开屏画面');
 assert.ok(h.files['/d/task-old-pet-superseded.json']);
});
test('opening artwork never replaces an uncertain send', async()=>{
 const h=harness();h.files['/d/automation.json']=JSON.stringify({completed:0,task:{id:'old-pet',mode:'pet',state:'uncertain'},draft:{sending:true,uri:'/pet.jpg'}});
 await h.automation.syncAlbum('1','default');
 assert.equal(h.sends,0);
});

test('old revision and unrelated errors preserve pending publication',async()=>{
 for(const state of ['displayed','error','refreshing']) {
  const h=harness();await h.automation.syncAlbum('1','manual');
  h.device={device_id:'a',revision:'old',displayed_revision:'old',state,error:'old failure'};
  await h.automation.syncAlbum('1','manual');
  assert.equal(h.ledger.pending.revision,'new');assert.equal(h.sends,1);
  h.device={device_id:'a',revision:'new',displayed_revision:'new'};
  await h.automation.syncAlbum('1','check');assert.equal(h.ledger.records.length,1);
 }
});
test('restart after ACK journal commit closes task without sending again',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 const task=JSON.parse(h.files['/d/automation.json']).task;
 h.ledger={records:[{id:'a:new',taskId:task.id,revision:'new',title:'我的一天'}],successNotification:'new'};
 h.readError='offline';await h.automation.syncAlbum('1','manual');
 assert.equal(h.sends,1);assert.equal(h.prepares,1);
 assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'succeeded');
 assert.equal(h.ledger.successNotification,'new');
});

test('401 during pending status lookup preserves pending task and cannot resend',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 h.readError=Object.assign(Error('expired'),{status:401});
 await assert.rejects(h.automation.syncAlbum('1','check'));
 assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'active');assert.ok(h.ledger.pending);
 h.readError='';await h.automation.syncAlbum('1','manual');assert.equal(h.sends,1);
});
test('401 lookup after lost send response preserves the sending journal',async()=>{
 const h=harness();h.fail=true;await assert.rejects(h.automation.syncAlbum('1','manual'));
 const task=JSON.parse(h.files['/d/automation.json']).task;
 h.readError=Object.assign(Error('expired'),{status:401});await assert.rejects(h.automation.syncAlbum('1','check'));
 assert.equal(JSON.parse(h.files['/d/automation.json']).draft.sending,true);
 h.readError='';h.fail=false;h.device={device_id:'a',revision:'new',displayed_revision:'new',publish_task:{id:task.id,revision:'new'}};
 await h.automation.syncAlbum('1','manual');assert.equal(h.sends,1);assert.equal(h.ledger.records.length,1);
});

test('binding changes cancel a pending publication without accepting a stale ACK or sending again',async()=>{
 const h=harness();h.device={device_id:'a',binding_id:'binding-1'};
 await h.automation.syncAlbum('1','manual');
 const oldId=h.requests[0].headers['Idempotency-Key'];
 assert.equal(h.requests[0].headers['X-Device-Binding'],'binding-1');
 assert.equal(h.ledger.pending.bindingId,'binding-1');
 h.device={device_id:'a',binding_id:'binding-2',revision:'new',displayed_revision:'new'};
 await assert.rejects(h.automation.syncAlbum('1','check'),/绑定已更新/);
 assert.equal(h.ledger.records.length,0);assert.equal(h.ledger.pending,undefined);
 assert.equal(h.displayStatus.displayButtonLabel(h.displayStatus.getDisplayStatus('1')),'更新投屏');
 assert.ok(Object.keys(h.files).some(p=>p.includes('cancelled-display-')));
 await h.automation.syncAlbum('1','auto');await h.automation.syncAlbum('1','check');assert.equal(h.sends,1);
 await h.automation.syncAlbum('1','manual');assert.equal(h.sends,2);
 assert.notEqual(h.requests[1].headers['Idempotency-Key'],oldId);
 assert.equal(h.requests[1].headers['X-Device-Binding'],'binding-2');
});
test('confirmed local unbind ends the durable task and preserves completed history across restart',async()=>{
 const h=harness();h.ledger={records:[{id:'previous',title:'saved'}]};
 await h.automation.syncAlbum('1','manual');
 await h.automation.unbindAlbumDevice('1',h.binding);
 assert.equal(h.ledger.pending,undefined);assert.equal(h.ledger.records[0].id,'previous');
 assert.equal(JSON.parse(h.files['/d/automation.json']).task,undefined);
 const restored=harness(h);await restored.automation.restoreDisplayTask('1','/d/');
 await restored.automation.syncAlbum('1','auto');assert.equal(restored.sends,0);
 assert.equal(restored.displayStatus.getDisplayStatus('1').task,undefined);
});
test('an unconfirmed unbind preserves the outstanding publication',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');h.unbindError='network lost';
 await assert.rejects(h.automation.unbindAlbumDevice('1',h.binding));
 assert.ok(h.ledger.pending);assert.ok(JSON.parse(h.files['/d/automation.json']).task);
});
test('legacy pending task stops when the device was recreated after its acceptance and has no queued frame',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 const acceptedAt=h.ledger.pending.acceptedAt;
 h.device={device_id:'a',binding_id:'rebound',created_at:(acceptedAt+83000)/1000,revision:'',displayed_revision:''};
 await assert.rejects(h.automation.syncAlbum('1','check'),/原投屏已结束/);
 assert.equal(h.ledger.pending,undefined);assert.equal(h.sends,1);
});
test('confirmed remote unbind cancels pending work; authentication errors do not',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 h.readError=Object.assign(Error('unbound'),{code:'binding_not_found'});
 await assert.rejects(h.automation.syncAlbum('1','check'),/设备已解绑/);
 assert.equal(h.ledger.pending,undefined);assert.equal(h.sends,1);
});
test('lost POST followed by rebind cannot revive the old sending journal',async()=>{
 const h=harness();h.device={device_id:'a',binding_id:'binding-1'};h.fail=true;
 await assert.rejects(h.automation.syncAlbum('1','manual'));
 h.device={device_id:'a',binding_id:'binding-2'};h.fail=false;
 await assert.rejects(h.automation.syncAlbum('1','check'),/绑定已更新/);
 const saved=JSON.parse(h.files['/d/automation.json']);
 assert.equal(saved.draft,undefined);assert.equal(saved.task,undefined);assert.equal(h.sends,1);
});
test('legacy unbind removed pending ledger but accepted task still ends on confirmed rebind',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 const acceptedAt=h.ledger.pending.acceptedAt;
 h.ledger={records:[{id:'previous',title:'saved'}]};
 h.device={device_id:'a',binding_id:'rebound',created_at:(acceptedAt+83000)/1000,revision:'',displayed_revision:''};
 await assert.rejects(h.automation.syncAlbum('1','auto'),/原投屏已结束/);
 assert.equal(JSON.parse(h.files['/d/automation.json']).task,undefined);
 assert.equal(h.ledger.records.length,1);assert.equal(h.sends,1);
 await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);
});
test('accepted task without pending image never repins or sends again without binding-change proof',async()=>{
 const h=harness();h.device={device_id:'a',binding_id:'binding-1'};
 await h.automation.syncAlbum('1','manual');h.ledger={records:[]};
 h.device={device_id:'a',binding_id:'binding-1',revision:'new'};
 for(const mode of ['auto','manual','check']) await h.automation.syncAlbum('1',mode);
 const saved=JSON.parse(h.files['/d/automation.json']);
 assert.equal(saved.task.state,'active');assert.equal(saved.task.bindingId,'binding-1');assert.equal(h.sends,1);
});

test('phone offline offers network action and automatically resumes the same task after reconnecting',async()=>{
 const h=harness();h.network='unavailable';await assert.rejects(h.automation.syncAlbum('1','manual'));
 const initial=h.displayStatus.getDisplayStatus('1').task;
 assert.equal(initial.state,'failed');assert.equal(initial.issue,'phone_offline');assert.equal(h.sends,0);
 assert.equal(h.displayStatus.displayButtonLabel(h.displayStatus.getDisplayStatus('1')),'连接网络');
 await h.automation.syncAlbum('1','auto');assert.equal(h.sends,0);
 h.network='available';await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);
 assert.equal(h.requests[0].headers['Idempotency-Key'],initial.id);
});
test('restoring photo access continues original preparation without another tap',async()=>{
 const h=harness();h.permission=false;await assert.rejects(h.automation.syncAlbum('1','manual'));
 const initial=h.displayStatus.getDisplayStatus('1').task;
 assert.equal(initial.issue,'photo_permission');assert.equal(h.prepares,0);
 h.permission=true;await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);
 assert.equal(h.requests[0].headers['Idempotency-Key'],initial.id);
});
test('a temporary request failure recovers automatically while a terminal failure waits for a tap',async()=>{
 const h=harness();h.readError='Network request failed';await assert.rejects(h.automation.syncAlbum('1','manual'));
 const id=h.displayStatus.getDisplayStatus('1').task.id;
 let state=JSON.parse(h.files['/d/automation.json']);state.task.retryAt=0;h.files['/d/automation.json']=JSON.stringify(state);
 h.readError='';await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);assert.equal(h.requests[0].headers['Idempotency-Key'],id);
 const bad=harness();bad.prepareError='bad renderer output';await assert.rejects(bad.automation.syncAlbum('1','manual'));
 assert.equal(bad.displayStatus.getDisplayStatus('1').task.state,'failed');
 bad.prepareError='';await bad.automation.syncAlbum('1','auto');assert.equal(bad.sends,0);
 await bad.automation.syncAlbum('1','manual');assert.equal(bad.sends,1);
});
test('recovery budget survives restart and expired preparation does not restart on automatic ticks',async()=>{
 const h=harness();h.readError='Network request failed';await assert.rejects(h.automation.syncAlbum('1','manual'));
 let state=JSON.parse(h.files['/d/automation.json']);state.task.recoveryUntil=Date.now()-1;state.task.retryAt=0;h.files['/d/automation.json']=JSON.stringify(state);
 await assert.rejects(h.automation.syncAlbum('1','auto'));
 assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'failed');
 const restarted=harness(h);await restarted.automation.restoreDisplayTask('1','/d/');await restarted.automation.syncAlbum('1','auto');assert.equal(restarted.sends,0);
});
test('a receipt timeout never restarts the spinner on automatic checks and can still observe a late ACK',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 const saved=JSON.parse(h.files['/d/automation.json']);saved.task.recoveryUntil=Date.now()-1;h.files['/d/automation.json']=JSON.stringify(saved);
 await h.automation.syncAlbum('1','auto');assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'failed');
 const observed=[];h.displayStatus.subscribeDisplayStatus((_,status)=>observed.push(status));
 await h.automation.syncAlbum('1','auto');await h.automation.syncAlbum('1','auto');
 assert.ok(observed.every(status=>status.phase==='idle'));assert.equal(h.sends,1);
 h.device={device_id:'a',revision:'new',displayed_revision:'new'};await h.automation.syncAlbum('1','auto');
 assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'succeeded');assert.equal(h.sends,1);
});
test('lost send response expires, explicit retry checks the original key, and no second POST occurs',async()=>{
 const h=harness();h.fail=true;await assert.rejects(h.automation.syncAlbum('1','manual'));
 let saved=JSON.parse(h.files['/d/automation.json']);const id=saved.task.id;saved.task.recoveryUntil=Date.now()-1;saved.task.retryAt=0;h.files['/d/automation.json']=JSON.stringify(saved);
 h.fail=false;await h.automation.syncAlbum('1','auto');assert.equal(h.displayStatus.getDisplayStatus('1').task.state,'failed');
 await h.automation.syncAlbum('1','manual');assert.equal(h.sends,1);
 saved=JSON.parse(h.files['/d/automation.json']);assert.equal(saved.task.id,id);assert.equal(saved.draft.sending,true);
});

test('switching an unsent failed template journals its new intent before an offline check',async()=>{
 const h=harness();h.prepareError='bad renderer output';await assert.rejects(h.automation.syncAlbum('1','manual'));
 const original=h.displayStatus.getDisplayStatus('1').task.id;
 h.network='unavailable';await assert.rejects(h.automation.syncAlbum('1','pet'));
 const task=h.displayStatus.getDisplayStatus('1').task;
 assert.notEqual(task.id,original);assert.equal(task.mode,'pet');assert.equal(task.issue,'phone_offline');assert.equal(h.sends,0);
});
test('a legacy pending publication preserves its identity and action even when the phone is offline',async()=>{
 const h=harness();h.ledger={records:[],pending:{timingId:'legacy',revision:'new',uri:'/saved',title:'old',acceptedAt:Date.now()}};
 h.network='unavailable';await assert.rejects(h.automation.syncAlbum('1','check'));
 const task=h.displayStatus.getDisplayStatus('1').task;
 assert.equal(task.id,'legacy');assert.equal(task.issue,'phone_offline');assert.equal(task.previewUri,'/saved');
 h.network='available';await h.automation.syncAlbum('1','manual');assert.equal(h.sends,0);assert.equal(h.prepares,0);
 h.device={device_id:'a',revision:'new',displayed_revision:'new'};await h.automation.syncAlbum('1','check');assert.equal(h.ledger.records.length,1);
});
test('confirmed cloud connectivity is not blocked by contradictory Wi-Fi telemetry',async()=>{
 const h=harness();h.deviceLink={connected:true,wifiConnected:false,cloudConnected:true};
 await h.automation.syncAlbum('1','manual');assert.equal(h.sends,1);
 const offline=harness();offline.deviceLink={connected:true,wifiConnected:false,cloudConnected:false};
 await assert.rejects(offline.automation.syncAlbum('1','manual'));
 assert.equal(offline.displayStatus.getDisplayStatus('1').task.issue,'device_network');assert.equal(offline.prepares,0);
});

for(const mode of ['manual','auto']) {
 test(mode+' retries a negative Wi-Fi reading on the same device before resuming 6767',async()=>{
  for(const second of [true,false,undefined]) {
   const reads=[],now=Date.now(),prepared=[];
   const h=harness(undefined,{
    '../device/bleProvisioning':{inspectBoundDevice:async id=>{
     reads.push(id);
     const wifi=reads.length===1?false:second;
     return wifi===undefined?undefined:{connected:true,wifiConnected:wifi,cloudConnected:false};
    }},
    './dailyTemplate':{prepareDailyTemplate:async(_binding,_signal,_report,_phone,_prefs,templateId,taskId)=>{
     prepared.push([templateId,taskId]);return {wallId:'wall',uri:'/wall.jpg',title:'selected',templateId};
    }},
   });
   h.files['/d/automation.json']=JSON.stringify({completed:0,task:{id:'blocked',mode:'abstract',source:'manual',
    state:'failed',phase:'syncing',issue:'device_network',autoResume:true,startedAt:now-9000,updatedAt:now-6000,deadlineAt:now+60000}});
   // This heartbeat is newer than the saved failure but predates the first live negative reading.
   h.device={device_id:'a',claimed:true,last_seen:(now-1000)/1000};
   await h.automation.restoreDisplayTask('1','/d/');
   const run=h.automation.syncAlbum('1',mode);
   if(mode==='manual' && !second) await assert.rejects(run,error=>error.code==='device_wifi_disconnected');
   else await run;
   assert.deepEqual(reads,['a','a']);
   assert.deepEqual(prepared,second?[['cool_model_1','blocked']]:[]);
   assert.equal(h.sends,second?1:0);
   if(second) assert.equal(h.ledger.pending.timingId,'blocked');
   else assert.equal(h.displayStatus.getDisplayStatus('1').task.issue,'device_network');
  }
 });
}

async function wifiBlocked(mode='manual') {
 const h=harness();
 h.deviceLink={connected:true,wifiConnected:false,cloudConnected:false};
 await assert.rejects(h.automation.syncAlbum('1',mode), error=>error.code==='device_wifi_disconnected');
 assert.equal(h.displayStatus.displayButtonLabel(h.displayStatus.getDisplayStatus('1')),'设置设备网络');
 return h;
}
test('confirmed Wi-Fi setup resumes the original task immediately through reboot, but needs the actual ACK',async()=>{
 const h=await wifiBlocked('default'), id=h.displayStatus.getDisplayStatus('1').task.id;
 const connected=id=>h.automation.syncAlbum('1','auto',undefined,undefined,id);
 h.permission=false;
 await connected('other');assert.equal(h.sends,0);
 await connected('a');
 assert.equal(h.prepares,0);assert.equal(h.sends,1);assert.equal(h.ledger.pending.timingId,id);
 const waiting=h.displayStatus.getDisplayStatus('1');
 assert.equal(h.displayStatus.displayButtonLabel(waiting),'屏幕刷新中');
 assert.equal(waiting.task.issue,undefined);assert.equal(waiting.task.mode,'default');
 assert.equal(h.ledger.records.length,0);
 const saved=JSON.parse(h.files['/d/automation.json']);
 assert.equal(saved.error,undefined);assert.equal(saved.retryAfter,undefined);
 await connected('a');assert.equal(h.sends,1);
 h.device={device_id:'a',displayed_revision:'new'};
 await h.automation.syncAlbum('1','auto');
 assert.equal(h.ledger.records.length,1);assert.equal(h.sends,1);
 assert.equal(h.displayStatus.displayButtonLabel(h.displayStatus.getDisplayStatus('1')),'更新投屏');
 const idle=harness();await idle.automation.syncAlbum('1','auto',undefined,undefined,'a');assert.equal(idle.sends,0);
});
test('restored task waits for fresh device evidence, rejects stale heartbeats and never trusts phone connectivity alone',async()=>{
 const blocked=await wifiBlocked();
 const saved=JSON.parse(blocked.files['/d/automation.json']);
 saved.task.updatedAt=Date.now()-6000;
 blocked.files['/d/automation.json']=JSON.stringify(saved);
 const h=harness(blocked);
 await h.automation.restoreDisplayTask('1','/d/');
 const now=Date.now()/1000;
 for(const device of [{},{last_seen:now-9},{last_seen:now+60},{last_seen:now-60},{last_seen:now-1,device_id:'other'},{last_seen:now-1,claimed:false}]) {
  h.device={device_id:'a',claimed:true,...device};
  await h.automation.syncAlbum('1','auto');
  assert.equal(h.sends,0);assert.equal(h.prepares,0);
  assert.equal(h.displayStatus.getDisplayStatus('1').task.issue,'device_network');
 }
 h.device={device_id:'a',claimed:true,last_seen:now-1};
 h.deviceLink={connected:true,wifiConnected:false,cloudConnected:false};
 await h.automation.syncAlbum('1','auto');assert.equal(h.sends,0);
 h.deviceLink={connected:false};
 await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);
 assert.equal(h.ledger.pending.timingId,saved.task.id);
});
test('old Wi-Fi failures without autoResume recover, explicit stops and terminal failures stay stopped',async()=>{
 const blocked=await wifiBlocked();
 const snapshot=JSON.parse(blocked.files['/d/automation.json']);
 for(const [patch,expected] of [[{},1],[{autoResume:false},0],[{publicationFailed:true},0]]) {
  const task={...snapshot.task,autoResume:undefined,...patch};
  const h=harness({files:{'/d/automation.json':JSON.stringify({...snapshot,task})}});
  h.deviceLink={connected:true,wifiConnected:true,cloudConnected:true};
  await h.automation.restoreDisplayTask('1','/d/');
  await h.automation.syncAlbum('1','auto');
  assert.equal(h.sends,expected);
  if (expected) assert.equal(h.ledger.pending.timingId,task.id);
 }
});
test('recovered Wi-Fi no longer shows setup when only the cloud is down',async()=>{
 const h=await wifiBlocked();h.deviceLink={connected:true,wifiConnected:true,cloudConnected:false};
 h.readError='Network request failed';
 await assert.rejects(h.automation.syncAlbum('1','auto'));
 assert.equal(h.sends,0);assert.equal(h.prepares,0);
 const status=h.displayStatus.getDisplayStatus('1');
 assert.equal(status.task.issue,'service');assert.notEqual(h.displayStatus.displayButtonLabel(status),'设置设备网络');
 assert.equal(JSON.parse(h.files['/d/automation.json']).task.issue,'service');
});
test('live device recovery resumes without another network change and never bypasses photo permissions',async()=>{
 const h=await wifiBlocked();h.deviceLink={connected:true,wifiConnected:true};h.permission=false;
 await assert.rejects(h.automation.syncAlbum('1','auto'));
 assert.equal(h.sends,0);assert.equal(h.displayStatus.getDisplayStatus('1').task.issue,'photo_permission');
 h.permission=true;await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);
});
test('network recovery can confirm an already sent picture without requiring album permission',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 h.network='unavailable';await assert.rejects(h.automation.syncAlbum('1','check'));
 h.permission=false;h.network='available';h.device={device_id:'a',revision:'new',displayed_revision:'new'};
 await h.automation.syncAlbum('1','auto');assert.equal(h.ledger.records.length,1);assert.equal(h.sends,1);
});
test('network recovery for opening artwork does not request album access',async()=>{
 const h=harness();h.network='unavailable';h.permission=false;await assert.rejects(h.automation.syncAlbum('1','default'));
 h.network='available';await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);assert.equal(h.prepares,0);
});

function staleOpeningBlock(h) {
 h.files['/d/automation.json']=JSON.stringify({completed:0,task:{id:'stuck-task',mode:'auto',state:'failed',phase:'sending',issue:'response_timeout',bindingId:'binding-1',startedAt:Date.now()-86400000},draft:{localFile:true,sending:true,uri:'/old.jpg',title:'我的一天'}});
 h.device={device_id:'a',binding_id:'binding-1',claimed:true,revision:'old',displayed_revision:'old',state:'displayed'};
}
const dailyIds={
 color:'colorwalk_model_1', abstract:'cool_model_1', colorwalk_model_2:'colorwalk_model_2',
 sticker_model_1:'sticker_model_1', go_model_1:'go_model_1', petshare_model_1:'petshare_model_1',
 petplanet_model_1:'petplanet_model_1', christmas_model_1:'christmas_model_1',
 traveljournal_model_1:'traveljournal_model_1', calendar_model_1:'calendar_model_1', dailylife_model_1:'dailylife_model_1',
};
const themeIds={...dailyIds,template:'template_1',pet:'pets.five_pet_collage'};
test('only manual Pet Park gets the extended album generation deadline',async()=>{
 for (const mode of ['auto','manual','template','abstract','color']) {
  assert.equal(dailyTemplateModes.generationBudgetMs(mode),600000);
 }
 const h=harness(undefined,{'./albumPublish':{prepareAlbumWall:async(_binding,_signal,_progress,onPhase,_prefs,_phone,_first,_timing,choice)=>{
  const task=JSON.parse(h.files['/d/automation.json']).task;
  assert.equal(choice.requireFivePet,true);
  assert.equal(choice.deadlineAt,task.deadlineAt);
  assert.equal(task.deadlineAt-task.startedAt,1800000);
  onPhase('generating');
  return {wallId:'pet',uri:'/pet.jpg',title:'pet',templateId:themeIds.pet};
 }}});
 await h.automation.syncAlbum('1','pet');
 assert.equal(h.sends,1);
});
for (const [mode, id] of Object.entries(dailyIds)) {
 test(mode+' preserves the generation budget, pending template and exact device ACK across restart',async()=>{
  let preparation;
  const events=[];
  const timings={newTimingId:()=>'daily-test',timingNow:()=>Date.now(),
   recordTiming:async(_dir,key,event,detail)=>events.push([key,event,detail.templateId]),
   createDisplayTiming:(_dir,key)=>({id:key,mark:async(event,detail)=>events.push([key,event,detail.templateId]),
    measure:async(_event,work)=>work()})};
  const h=harness(undefined,{'./displayTiming':timings,'./dailyTemplate':{prepareDailyTemplate:async(_binding,_signal,_report,_phone,_prefs,templateId,key,deadline,generated)=>{
   generated();
   const state=h.displayStatus.getDisplayStatus('1');
   preparation={templateId,key,deadline,phase:state.phase,source:state.source};
   return {wallId:'wall-'+templateId,uri:'/wall.jpg',title:id,templateId};
  }}});
  const start=Date.now();
  await h.automation.syncAlbum('1',mode);
  const budget=mode===id ? 1800000 : 600000;
  assert.equal(preparation.phase,'generating');
  assert.equal(preparation.source,'manual');
  assert.equal(preparation.templateId,id);
  assert.ok(preparation.deadline>=start+budget && preparation.deadline<=Date.now()+budget);
  assert.equal(h.ledger.pending.templateId,id);
  assert.equal(h.ledger.pending.timingId,preparation.key);
  assert.equal(h.ledger.records.length,0);
  assert.equal(h.sends,1);
  // Simulate recovery when the ledger survived but the task journal did not.
  h.files['/d/automation.json']=JSON.stringify({completed:0});
  const restarted=harness(h,{'./displayTiming':timings});
  await restarted.automation.restoreDisplayTask('1','/d/');
  const recovered=restarted.displayStatus.getDisplayStatus('1').task;
  assert.equal(recovered.mode,mode);
  assert.equal(recovered.templateId,id);
  restarted.device={device_id:'a',revision:'new',displayed_revision:'other'};
  await restarted.automation.syncAlbum('1','check');
  assert.equal(restarted.ledger.records.length,0);
  restarted.device={device_id:'a',revision:'new',displayed_revision:'new'};
  await restarted.automation.syncAlbum('1','check');
  assert.equal(restarted.ledger.records.length,1);
  assert.equal(restarted.ledger.records[0].templateId,id);
  assert.equal(restarted.ledger.records[0].taskId,preparation.key);
  assert.deepEqual(events,['invoked','artwork_preparation','publish_started','publish_accepted','display_ack_observed']
    .map(stage=>[preparation.key,stage,id]));
  assert.equal(restarted.sends,0);
 });
}
for (const [first,second] of [
 ['color','colorwalk_model_2'],['abstract','sticker_model_1'],['pet','petshare_model_1'],['petshare_model_1','pet'],
 ['pet','petplanet_model_1'],['petplanet_model_1','pet'],
 ['petshare_model_1','petplanet_model_1'],['petplanet_model_1','petshare_model_1'],
 ['abstract','go_model_1'],['go_model_1','abstract'],['sticker_model_1','go_model_1'],['go_model_1','sticker_model_1'],
 ['christmas_model_1','traveljournal_model_1'],['traveljournal_model_1','calendar_model_1'],
 ['calendar_model_1','dailylife_model_1'],['dailylife_model_1','christmas_model_1'],
]) {
 test(first+' switches to '+second+' without reusing its failed request',async()=>{
  const h=themeHarness();
  h.network='unavailable';
  await assert.rejects(h.automation.syncAlbum('1',first));
  const failed=h.displayStatus.getDisplayStatus('1').task;
  h.network='available';
  await h.automation.syncAlbum('1',second);
  assert.notEqual(h.ledger.pending.timingId,failed.id);
  assert.equal(h.ledger.pending.templateId,themeIds[second]);
  assert.equal(h.displayStatus.getDisplayStatus('1').task.mode,second);
  assert.equal(h.sends,1);
 });
}
for (const [code,hint] of [
 ['pet_no_eligible','没有适合拼贴的宠物照片，请补充清晰的宠物照'],
 ['pet_analysis','宠物照片分析未完成，请重试'],
]) test('five-pet '+code+' stops before publication and waits for an explicit retry',async()=>{
 let attempts=0;
 const h=harness(undefined,{'./albumPublish':{prepareAlbumWall:async(_binding,_signal,_progress,onPhase,_prefs,_phone,_first,_timing,choice)=>{
  assert.equal(choice.requireFivePet,true);
  onPhase('generating');
  if(++attempts===1) throw Object.assign(new Error('model timeout detail'),{code});
  return {wallId:'pet',uri:'/pet.jpg',title:'pet',templateId:themeIds.pet};
 }}});
 await assert.rejects(h.automation.syncAlbum('1','pet'),{code});
 const task=JSON.parse(h.files['/d/automation.json']).task;
 assert.equal(task.state,'failed'); assert.equal(task.issue,code);
 assert.equal(task.autoResume,false); assert.equal(task.retryAt,undefined);
 assert.equal(task.detail,hint); assert.equal(h.displayStatus.displayWaitInfo({task}).hint,hint);
 assert.equal(h.displayStatus.displayButtonLabel({task}),'重试投屏');
 await h.automation.syncAlbum('1','auto');
 assert.equal(attempts,1); assert.equal(h.sends,0);
 await h.automation.syncAlbum('1','pet');
 assert.equal(attempts,2); assert.equal(h.sends,1);
});
function themeHarness() {
 const wall=templateId=>({wallId:'wall-'+templateId,uri:'/wall.jpg',title:'selected',templateId});
 return harness(undefined,{
  './dailyTemplate':{prepareDailyTemplate:async(_binding,_signal,_report,_phone,_prefs,id)=>wall(id)},
  './albumPublish':{prepareAlbumWall:async(_binding,_signal,_report,_phase,_prefs,_phone,_first,_timing,choice)=>
   wall(choice.requireFivePet?themeIds.pet:choice.requestedTemplate||'auto')},
 });
}
function uncertainTheme(mode) {
 const h=themeHarness();staleOpeningBlock(h);
 const saved=JSON.parse(h.files['/d/automation.json']);
 Object.assign(saved.task,{mode,templateId:themeIds[mode],source:'manual'});
 Object.assign(saved.draft,{localFile:false,wallId:'original',templateId:themeIds[mode]});
 h.files['/d/automation.json']=JSON.stringify(saved);
 return h;
}
const fencedTask={task_id:'stuck-task',device_id:'a',binding_id:'binding-1'};
function replacedReceipt(id) {
 return {...fencedTask,state:'accepted',revision:'accepted',device:{device_id:'a',binding_id:'binding-1',
  revision:'replacement',publish_task:{id,revision:'replacement'}}};
}
for(const [mode,id] of Object.entries(themeIds)) {
 test(mode+' generic retry preserves the chosen theme after a terminal server resolution',async()=>{
  for(const resolution of [{...fencedTask,state:'cancelled'},replacedReceipt('another-task')]) {
   const h=uncertainTheme(mode);h.resolution=resolution;
   await h.automation.syncAlbum('1','manual');
   assert.equal(h.sends,1);assert.equal(h.ledger.pending.templateId,id);
   assert.equal(h.displayStatus.getDisplayStatus('1').task.mode,mode);
   assert.notEqual(h.ledger.pending.timingId,'stuck-task');
   assert.equal(h.routes.at(-1),'/api/devices/a/publish-last-wall');
   assert.equal(JSON.parse(h.requests.at(-1).body).wall_id,'wall-'+id);
   await h.automation.syncAlbum('1','auto');assert.equal(h.sends,1);
  }
 });
}
test('a replacement revision without a different task ID never authorizes another send',async()=>{
 for(const id of [undefined,'','stuck-task']) {
  const h=uncertainTheme('color');h.resolution=replacedReceipt(id);
  await h.automation.syncAlbum('1','manual');
  assert.equal(h.sends,0);assert.equal(h.ledger.pending.timingId,'stuck-task');
  assert.equal(h.ledger.pending.templateId,themeIds.color);
 }
});
test('a confirmed network change resumes the same daily theme with the original task key',async()=>{
 for(const mode of Object.keys(dailyIds)) {
  const h=themeHarness();h.deviceLink={connected:true,wifiConnected:false};
  await assert.rejects(h.automation.syncAlbum('1',mode),error=>error.code==='device_wifi_disconnected');
  const original=h.displayStatus.getDisplayStatus('1').task.id;
  await h.automation.syncAlbum('1','auto',undefined,undefined,'a');
  assert.equal(h.ledger.pending.timingId,original);assert.equal(h.ledger.pending.templateId,themeIds[mode]);
  assert.equal(h.sends,1);
 }
});
test('server-fenced stale upload releases the journal and sends the requested opening artwork',async()=>{
 const h=harness();staleOpeningBlock(h);
 h.resolution={task_id:'stuck-task',device_id:'a',binding_id:'binding-1',state:'cancelled'};
 await h.automation.syncAlbum('1','default');
 assert.equal(h.sends,1);assert.equal(h.prepares,0);assert.equal(h.ledger.pending.title,'开屏画面');
 assert.ok(h.files['/d/task-stuck-task-resolved.json']);
 assert.deepEqual(h.routes,['/api/devices/a/publish-tasks/stuck-task/resolve','/api/devices/a/publish']);
});
test('accepted stale upload is reconciled by its exact ACK without another publish',async()=>{
 const h=harness();staleOpeningBlock(h);
 h.resolution={task_id:'stuck-task',device_id:'a',binding_id:'binding-1',state:'accepted',revision:'accepted',device:{device_id:'a',binding_id:'binding-1',revision:'accepted',displayed_revision:'accepted',state:'displayed'}};
 await h.automation.syncAlbum('1','default');
 assert.equal(h.sends,0);assert.equal(h.ledger.records.length,1);assert.equal(h.ledger.records[0].title,'我的一天');
});
test('unavailable resolver never deletes an ambiguous upload or blindly sends another frame',async()=>{
 const h=harness();staleOpeningBlock(h);h.resolution=Object.assign(new Error('unavailable'),{status:503});
 await assert.rejects(h.automation.syncAlbum('1','default'));assert.equal(h.sends,0);
 assert.equal(JSON.parse(h.files['/d/automation.json']).draft.sending,true);
});
test('wrong-task resolution cannot authorize a new publication',async()=>{
 const h=harness();staleOpeningBlock(h);h.resolution={task_id:'other-task',device_id:'a',binding_id:'binding-1',state:'cancelled'};
 await assert.rejects(h.automation.syncAlbum('1','default'));assert.equal(h.sends,0);
});
test('automatic checks cannot cancel a stale upload on behalf of the user',async()=>{
 const h=harness();staleOpeningBlock(h);await h.automation.syncAlbum('1','check');assert.equal(h.sends,0);assert.equal(h.routes.length,0);
});

test('retrying an accepted display never flashes preparation while reading its receipt',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');const phases=[];
 h.displayStatus.subscribeDisplayStatus((_,s)=>phases.push(s.phase));
 await h.automation.syncAlbum('1','manual');
 assert.ok(!phases.includes('syncing'));assert.ok(!phases.includes('generating'));
 assert.equal(h.displayStatus.getDisplayStatus('1').phase,'refreshing');assert.equal(h.sends,1);
});
test('cold restore keeps accepted task progress instead of idle controls',async()=>{
 const h=harness();await h.automation.syncAlbum('1','manual');
 const restored=harness(h);await restored.automation.restoreDisplayTask('1','/d/');
 assert.equal(restored.displayStatus.getDisplayStatus('1').phase,'refreshing');
 assert.equal(restored.displayStatus.getDisplayStatus('1').task.id,h.displayStatus.getDisplayStatus('1').task.id);
});

for (const [mode, id] of Object.entries(dailyIds)) {
test(mode+' confirmed generation failure waits for explicit retry and uses a new generation key', async () => {
 const keys=[]; let failed=true;
 const h=harness(undefined, {'./dailyTemplate': {prepareDailyTemplate:async (_binding,_signal,_progress,_phone,_preferences,template,key,deadline)=>{
   assert.equal(template,id);
   assert.ok(deadline-Date.now() > (mode===id ? 1790000 : 590000));
   keys.push(key);
   if(failed) throw Object.assign(new Error('template model timeout'),{code:'daily_template_terminal'});
   return {wallId:'daily-wall',uri:'https://test/output/daily.png',title:id,templateId:id};
 }}});
 await assert.rejects(h.automation.syncAlbum('1',mode));
 const task=JSON.parse(h.files['/d/automation.json']).task;
 assert.equal(task.state,'failed');assert.equal(task.autoResume,false);
 assert.equal(task.generationFailed,true); assert.equal(h.sends,0);
 await h.automation.syncAlbum('1','auto'); assert.equal(keys.length,1);
 failed=false;
 await h.automation.syncAlbum('1','manual');
 assert.equal(keys.length,2); assert.notEqual(keys[0],keys[1]);
 assert.equal(JSON.parse(h.files['/d/automation.json']).task.retryOf,keys[0]);
 assert.equal(h.sends,1);
});
}
