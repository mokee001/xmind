const {test}=require('node:test'), assert=require('node:assert/strict');
const {createLibrary,applyChanges,inventoryBatch,uploadBatch,libraryCounts,upsert,pendingAssets}=require('../src/albumLibrary.cjs');
const asset=(id,t=1)=>({id,modificationTime:t,mediaType:'photo',filename:id+'.jpg'});
const save=async()=>{},active=()=>true;
test('manifest resumes exact membership and restarts after exclusions or new head assets',()=>{
 const {nextSourceInventory}=require('../src/albumLibrary.cjs');
 const s=createLibrary();for(let i=0;i<600;i++)upsert(s,asset(String(i)));s.lastFullScan=1;
 const first=nextSourceInventory(s);assert.equal(first.assets.length,500);
 s.manifest.offset=500;assert.equal(nextSourceInventory(s).id,first.id);
 s.assets['0'].excluded=true;
 const changed=nextSourceInventory(s);assert.notEqual(changed.id,first.id);assert.equal(changed.offset,0);assert.equal(changed.total,599);
 s.manifest.complete=true;assert.equal(nextSourceInventory(s),undefined);
 upsert(s,asset('new'));assert.equal(nextSourceInventory(s).offset,0);
 s.scan={after:'partial'};assert.equal(nextSourceInventory(s),undefined);
});
test('partial or interrupted inventory never removes unvisited photos; full inventory reconciles deletions',async()=>{
 const s=createLibrary(); upsert(s,asset('old')); upsert(s,asset('deleted'));
 await inventoryBatch(s,{active,save,maxPages:1,readPage:async()=>({assets:[asset('new')],endCursor:'next',hasNextPage:true})});
 assert.ok(s.assets.deleted); assert.equal(s.scan.after,'next');
 await inventoryBatch(s,{active,save,readPage:async after=>{assert.equal(after,'next');return{assets:[asset('old')],hasNextPage:false}}});
 assert.equal(s.assets.deleted,undefined);assert.equal(s.removed.deleted,true); assert.equal(libraryCounts(s).inventoryComplete,true);
});
test('insert, edit and permission changes invalidate stale cursors and only edited versions upload again',async()=>{
 const s=createLibrary();upsert(s,asset('a'));let calls=[];
 await uploadBatch(s,{save,active,upload:async a=>{calls.push(a.id);return true}});
 await uploadBatch(s,{save,active,upload:async a=>{calls.push(a.id);return true}});
 assert.deepEqual(calls,['a']);
 s.scan={after:'stale'};applyChanges(s,{updatedAssets:[asset('a',2)],insertedAssets:[asset('b',3)]});
 assert.equal(s.scan,null);assert.deepEqual(pendingAssets(s).map(r=>r.asset.id),['b','a']);
 applyChanges(s,{deletedAssets:[asset('a')]});assert.equal(s.assets.a,undefined);
});
test('batches stay newest first without inserting the oldest photo',async()=>{
 const s=createLibrary();for(let i=0;i<20;i++)upsert(s,asset(String(i),i+1));let calls=[];
 await uploadBatch(s,{save,active,maxUploads:3,upload:async a=>{calls.push(a.id);return true}});
 assert.deepEqual(calls,['19','18','17']);assert.equal(libraryCounts(s).uploaded,3);
});
test('editing an old photo does not move it ahead of recently captured photos',()=>{
 const s=createLibrary();upsert(s,{...asset('old',1000),creationTime:1});upsert(s,{...asset('recent',50),creationTime:50});
 assert.deepEqual(pendingAssets(s).map(r=>r.asset.id),['recent','old']);
});
test('failed, interrupted and cloud-only photos are never acknowledged as uploaded',async()=>{
 const s=createLibrary();upsert(s,asset('a'));
 await assert.rejects(uploadBatch(s,{save,active,upload:async()=>{throw Error('network')}}));
 assert.equal(libraryCounts(s).uploaded,0);
 await uploadBatch(s,{save,active,upload:async()=>false});assert.equal(libraryCounts(s).pendingUpload,1);
 await uploadBatch(s,{save,active:()=>false,upload:async()=>{throw Error('must not run')}});
});
test('screenshots videos GIFs are excluded without semantic filtering',()=>{
 const s=createLibrary();for(const a of [{...asset('shot'),mediaSubtypes:['screenshot']},{...asset('gif'),filename:'x.GIF'},{...asset('vid'),mediaType:'video'},asset('dark')])upsert(s,a);
 assert.deepEqual(pendingAssets(s).map(r=>r.asset.id),['dark']);
});
test('small batch has no duplicate upload and zero budget does no work',async()=>{
 const s=createLibrary();upsert(s,asset('a'));let calls=0;
 await uploadBatch(s,{save,active,maxUploads:0,upload:async()=>{calls++;return true}});assert.equal(calls,0);
 await uploadBatch(s,{save,active,upload:async()=>{calls++;return true}});assert.equal(calls,1);
});
test('temporarily unavailable iCloud photo backs off while other photos continue',async()=>{
 const s=createLibrary();upsert(s,asset('cloud',3));upsert(s,asset('local',2));let calls=[];
 const upload=async a=>{calls.push(a.id);return a.id!=='cloud'};
 await uploadBatch(s,{save,active,maxUploads:1,upload});
 await uploadBatch(s,{save,active,maxUploads:1,upload});
 assert.deepEqual(calls,['cloud','local']);assert.equal(libraryCounts(s).pendingUpload,1);
 upsert(s,asset('cloud',4));await uploadBatch(s,{save,active,maxUploads:1,upload});
 assert.deepEqual(calls,['cloud','local','cloud']);
});

function queue(entries, capacity=24, staging=true) {
 const finished=[];
 return {staging,finished,snapshot:async()=>({entries,capacity}),finish:async ids=>finished.push(...ids)};
}
test('queued is not uploaded, held items are skipped, and the newest waiting asset goes first',async()=>{
 const state=createLibrary(), seen=[];
 for (const [id,t] of [['recent',5],['older',2],['last',1]]) upsert(state,asset(id,t));
 const transfers=queue([{id:'job1',asset:'recent',version:5,status:'queued'}],2);
 await uploadBatch(state,{save,active,transfers,upload:async a=>{seen.push(a.id);return 'queued'}});
 assert.deepEqual(seen,['older']);
 assert.equal(libraryCounts(state).uploaded,0); assert.equal(libraryCounts(state).pendingUpload,3);
 assert.equal(state.assets.older.retryAfter,0); assert.deepEqual(transfers.finished,[]);
});
test('server receipt is checkpointed before removal; failures back off and stale receipts never ack edits',async()=>{
 const state=createLibrary(), seen=[];
 for (const id of ['ok','edited','failed','bad','dup']) upsert(state,asset(id,3));
 state.assets.dup.uploadedVersion=3;
 const transfers=queue(['ok','edited','failed','bad','dup','gone'].map(id=>({
   id,asset:id,version:id==='edited'?2:3,status:id==='bad'?'excluded':id==='failed'?'failed':'uploaded'
 })));
 await assert.rejects(uploadBatch(state,{active,transfers,save:async()=>{throw Error('full disk')},upload:async()=>true}),/full disk/);
 assert.deepEqual(transfers.finished,[]);
 await uploadBatch(state,{active,transfers,save,upload:async a=>{seen.push(a.id);return 'queued'}});
 assert.deepEqual(transfers.finished,['ok','edited','failed','bad','dup','gone']);
 assert.deepEqual(seen,['edited']); assert.equal(state.assets.edited.uploadedVersion,undefined);
 assert.equal(state.assets.ok.uploadedVersion,3); assert.equal(state.assets.bad.excluded,true);
 assert.ok(state.assets.failed.retryAfter>Date.now()); assert.equal(libraryCounts(state).uploaded,2);
});
test('full queue does not review more photos, direct work can still proceed on a different asset',async()=>{
 const state=createLibrary();upsert(state,asset('a'));upsert(state,asset('b'));
 const transfers=queue([{id:'job1',asset:'a',version:1,status:'queued'}],1);
 const seen=[];const upload=async a=>{seen.push(a.id);return true};
 await uploadBatch(state,{save,active,transfers,upload});assert.deepEqual(seen,[]);
 transfers.staging=false;
 await uploadBatch(state,{save,active,transfers,upload});assert.deepEqual(seen,['b']);
 assert.equal(libraryCounts(state).pendingUpload,1);
});
test('native backpressure does not penalize images or continue staging the rest of a batch',async()=>{
 const state=createLibrary();upsert(state,asset('a'));upsert(state,asset('b'));
 let calls=0;
 await uploadBatch(state,{save,active,transfers:queue([]),upload:async()=>{calls++;return 'full'}});
 assert.equal(calls,1);assert.equal(state.assets.a.retryAfter,0);assert.equal(libraryCounts(state).uploaded,0);
});

test('manual foreground work takes over only selected stalled tasks, never ones sending bytes',async()=>{
 const state=createLibrary(), steps=[];
 for(const [id,t] of [['active',8],['new',7],['old',2]])upsert(state,asset(id,t));
 const transfers=queue(Object.values(state.assets).map(r=>({id:r.asset.id,asset:r.asset.id,version:r.version,
   status:r.asset.id==='active'?'queued':'waiting'})));
 transfers.finish=async ids=>steps.push('cancel '+ids.join(','));
 const args={save,active,maxUploads:1,transfers,upload:async a=>{steps.push('upload '+a.id);return true}};
 await uploadBatch(state,args);assert.deepEqual(steps,[]);
 transfers.staging=false;await uploadBatch(state,args);assert.deepEqual(steps,['cancel new','upload new']);
});

test('PhotoKit reserves only free host slots and excludes URLSession files even if the queue is full',async()=>{
 const state=createLibrary(); for(const id of ['a','b','c'])upsert(state,asset(id));
 const transfers=queue([{asset:'a',version:1,status:'queued',id:'a-task'}],1);
 const calls=[];
 transfers.exchange=async(items,reserve)=>{calls.push([items,reserve]);return [{asset:'c',version:1,status:'uploaded'}]};
 await uploadBatch(state,{save,active,transfers,upload:async()=>assert.fail('queue full')});
 assert.deepEqual(calls,[[[{asset:'b',version:1},{asset:'c',version:1}],0]]);
 assert.equal(state.assets.c.uploadedVersion,1);assert.equal(state.assets.a.uploadedVersion,undefined);
});
test('PhotoKit takes no credit for edits or deleted assets and busy uploads are not duplicated',async()=>{
 const state=createLibrary();for (const id of ['a','b','c','d']) upsert(state,asset(id,100));
 const transfers=queue([]),staged=[];
 transfers.exchange=async()=>[{asset:'a',version:100,status:'busy'},{asset:'b',version:99,status:'uploaded'},
   {asset:'c',version:100,status:'excluded'},{asset:'gone',version:100,status:'uploaded'}];
 await uploadBatch(state,{save,active,transfers,upload:async a=>{staged.push(a.id);return 'queued'}});
 assert.deepEqual(staged,['b','d']); assert.equal(libraryCounts(state).uploaded,0);
 assert.equal(state.assets.c.excluded,true);assert.equal(state.assets.gone,undefined);
});
test('PhotoKit exchange failure leaves ordinary reviewed uploads available',async()=>{
 const state=createLibrary();upsert(state,asset('a'));const transfers=queue([]);
 transfers.exchange=async()=>{throw Error('extension unavailable')};
 await uploadBatch(state,{save,active,transfers,upload:async()=>true});
 assert.equal(libraryCounts(state).uploaded,1);
});
