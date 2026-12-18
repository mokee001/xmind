const { test } = require('node:test'); const assert = require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function harness({albumTransfers,session=null,removed=[],backgroundWake=false,identity='1',credential=true,permission=true,wait=false,complete=false,fail=false,switchAfterCredential=false}={}) {
 let uploads=0, inventories=0, stopped=false, started;
 const ready=new Promise(r=>started=r);
 const deps={
  './recognizedContent':{selectionContract:'unified-recollections-v1'},
  './localMoments':{maintainMoments:async()=>false,clearMomentCache:async()=>{}},
  'expo-media-library':{getPermissionsAsync:async()=>({granted:permission})},
  '../login/loginSession':{DEVICE_LOCAL:'guest',restoreLogin:async()=>identity,loadLoginSession:async()=>session},
  './albumAccount':{ensureAlbumAccount:async()=>{if(switchAfterCredential)identity='other';return credential?{accountToken:'test',apiBase:'https://test'}:null}},
  './displayApi':{api:async base=>{removed.push(base);return {contract:'unified-recollections-v1',sourceSync:'per-install-v1'}},headers:()=>({})},
  './displayStorage':{loadAccountCredential:async()=>credential?{accountToken:'test',apiBase:'https://test'}:null},
  './albumLibrary':{prepareLibraryInventory:async()=>{inventories++},readAlbumProgress:()=>({inventoryComplete:true}),reconcileLibrarySources:async(_,fn)=>fn("client",["old"])},
  './syncRecognizedAlbum':{albumTransfers,syncRecognizedAlbum:async(...args)=>{
    uploads++; assert.equal(args[6].maxUploads,backgroundWake?24:8);assert.equal(args[6].background,true); started();
    if(fail) throw Error('offline');
    if(wait) await new Promise(resolve=>args[2].addEventListener('abort',()=>{stopped=true;resolve();},{once:true}));
    return complete;
  }}
 };
 const box={exports:{},require:n=>{assert.ok(n in deps,'Unexpected dependency: '+n);return deps[n];},AbortController,setTimeout,clearTimeout,Map,Date};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/albumMaintenance.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,box);
 return {m:box.exports,ready,get uploads(){return uploads},get inventories(){return inventories},get stopped(){return stopped}};
}
test('authorized account inventories and uploads without any binding or display record',async()=>{
 const h=harness(); await h.m.maintainAlbum('1'); assert.equal(h.uploads,1);assert.equal(h.inventories,1);
});
test('guest without cloud identity inventories immediately but never uploads unauthenticated',async()=>{
 const h=harness({identity:null,credential:false});await h.m.maintainAlbum('guest');assert.equal(h.inventories,1);assert.equal(h.uploads,0);
});
test('guest with a private library syncs before pairing hardware',async()=>{
 const h=harness({identity:null});await h.m.maintainAlbum('guest');assert.equal(h.uploads,1);
});
test('login changing while preparing credentials prevents old-owner upload',async()=>{
 const h=harness({identity:null,switchAfterCredential:true});await h.m.maintainAlbum('guest');assert.equal(h.uploads,0);
});
test('permission revocation reconciles inventory before preventing uploads',async()=>{
 const h=harness({permission:false});await h.m.maintainAlbum('1');assert.equal(h.inventories,1);assert.equal(h.uploads,0);
});
test('stale identity never reads or uploads another account library',async()=>{
 const h=harness({identity:'other'});await h.m.maintainAlbum('1');assert.equal(h.inventories,0);assert.equal(h.uploads,0);
});
test('concurrent runs share a job; an incomplete backlog continues on the next idle run',async()=>{
 const h=harness();await Promise.all([h.m.maintainAlbum('1'),h.m.maintainAlbum('1')]);assert.equal(h.uploads,1);await h.m.maintainAlbum('1');assert.equal(h.uploads,2);
});
test('caught-up queue rests until a photo change or foreground reconciliation wakes it',async()=>{
 const h=harness({complete:true});await h.m.maintainAlbum('1');await h.m.maintainAlbum('1');assert.equal(h.uploads,1);
 h.m.wakeAlbumMaintenance('1');await h.m.maintainAlbum('1');assert.equal(h.uploads,2);
 await h.m.maintainAlbum('1',true);assert.equal(h.uploads,3);
});
test('network errors back off instead of hammering each idle interval',async()=>{
 const h=harness({fail:true});await h.m.maintainAlbum('1');await h.m.maintainAlbum('1',true);assert.equal(h.uploads,1);
});
test('display priority cancels maintenance and waits for queue release',async()=>{
 const h=harness({wait:true});const work=h.m.maintainAlbum('1');await h.ready;assert.equal(h.m.isAlbumMaintenanceRunning(),true);await h.m.pauseAlbumMaintenance();await work;assert.equal(h.stopped,true);assert.equal(h.m.isAlbumMaintenanceRunning(),false);
});

test('foreground uses a bounded allowance, background wake fills the 24-file queue without starting another allowance',async()=>{
 const calls=[];
 const albumTransfers={begin:async()=>calls.push('start'),end:async()=>calls.push('end'),prune:async()=>calls.push('prune')};
 const f=harness({albumTransfers,fail:true});await f.m.maintainAlbum('1'); assert.equal(f.uploads,1);
 const b=harness({albumTransfers,backgroundWake:true});await b.m.maintainAlbum('1',false,true);assert.equal(b.uploads,1);
 assert.deepEqual(calls,['start','prune','end','prune']);
});
test('losing library access clears queued uploads before reconciliation',async()=>{
 const calls=[];
 const albumTransfers={begin:async()=>{},end:async()=>{},prune:async()=>calls.push('prune'),cancel:async()=>calls.push('cancel')};
 const h=harness({albumTransfers,permission:false});await h.m.maintainAlbum('1');
 assert.deepEqual(calls,['prune','cancel']);assert.equal(h.uploads,0);
});

test('revocation uses the active login even when the separate pairing credential is missing',async()=>{
 const removed=[];
 const h=harness({permission:false,credential:false,session:{phone:'1',apiBase:'https://current'},removed});
 await h.m.maintainAlbum('1');assert.deepEqual(removed,['https://current']);
});
