const {test}=require('node:test');
const assert=require('node:assert/strict');
const {runSelectionSync}=require('../src/selectionSync.cjs');
const asset=(id,version=1)=>({id,modificationTime:version});
function harness(initial){
 let state=initial,head=[asset('new')],uploaded=[],reviewed=[];
 const run=(recentOnly,limit=8)=>runSelectionSync({recentOnly,maxPages:1,maxUploads:limit,
  load:async()=>structuredClone(state),save:async s=>{state=structuredClone(s)},active:()=>true,
  readPage:async()=>({assets:recentOnly?head:[asset('new'),asset('old')],endCursor:'next',hasNextPage:true}),
  curate:async assets=>{reviewed.push(...assets.map(a=>a.id));return {assets,reviewedIds:assets.map(a=>a.id)}},
  upload:async a=>{uploaded.push(a.id);return true}});
 return {run,uploaded,reviewed,set head(v){head=v},get state(){return state}};
}
test('fresh head preserves historical pending work and prevents duplicate upload',async()=>{
 const h=harness({after:'old-cursor',seen:{},pending:{assets:[asset('new'),asset('old')],index:0,after:'older',hasNext:true}});
 await h.run(true);assert.deepEqual(h.uploaded,['new']);assert.equal(h.state.after,'old-cursor');
 await h.run(false);assert.deepEqual(h.uploaded,['new','old']);assert.equal(h.state.after,'older');
});
test('unchanged photos skip analysis and upload; new versions are reconsidered',async()=>{
 const h=harness(null);await h.run(true);await h.run(true);
 assert.deepEqual(h.uploaded,['new']);assert.deepEqual(h.reviewed,['new']);
 h.head=[asset('new',2)];await h.run(true);assert.deepEqual(h.uploaded,['new','new']);
});
test('fresh batch resumes after upload budget and checks head again after completion',async()=>{
 const h=harness(null);h.head=[asset('a'),asset('b'),asset('c')];
 await h.run(true,1);await h.run(true,1);await h.run(true,1);await h.run(true,1);
 h.head=[asset('d'),asset('a')];await h.run(true,1);
 assert.deepEqual(h.uploaded,['a','b','c','d']);
});
test('confirmed scan cannot treat an unreadable scoped asset or a pending upload as empty',async()=>{
 let ledger,reviewed=false,uploaded=false;
 const run=()=>runSelectionSync({requireConfirmedScan:true,active:()=>true,
   load:async()=>structuredClone(ledger),save:async state=>{ledger=structuredClone(state)},
   readPage:async()=>({assets:[asset('pending')],hasNextPage:false}),
   curate:async assets=>({assets,reviewedIds:reviewed?['pending']:[]}),upload:async()=>uploaded});
 assert.equal(await run(),false);
 reviewed=true;
 assert.equal(await run(),false);
 assert.equal(ledger.pending.index,0);
 uploaded=true;
 assert.equal(await run(),true);
 assert.equal(ledger.seen.pending,1);
});
