const {test}=require('node:test'),assert=require('node:assert/strict');
const {withReviewedPhoto,photoReviewPolicy,applyUploadReviewPolicy}=require('../src/photoReview.cjs');
const valid={policy:photoReviewPolicy,state:'passed',uri:'file:///reviewed.jpg',categories:['pets']};
test('upload receives only the reviewed derivative and bounded public evidence',async()=>{
 const calls=[];const outcome=await withReviewedPhoto('file:///original.jpg',{active:()=>true,review:async()=>valid,
  upload:async(uri,review)=>{calls.push({uri,review});return true},remove:async uri=>calls.push(uri)});
 assert.equal(outcome,true);assert.deepEqual(calls,[{uri:'file:///reviewed.jpg',review:{policy:photoReviewPolicy,state:'passed',categories:['pets']}},'file:///reviewed.jpg']);
});
test('rejected, uncertain, unavailable, stale-policy and invalid results never call transport',async()=>{
 for(const result of [{policy:photoReviewPolicy,state:'rejected'}, {policy:photoReviewPolicy,state:'deferred'},
  undefined, {...valid,policy:'old'}, {...valid,uri:'file:///original.jpg'}, {...valid,categories:['invented']}, {...valid,categories:[]}]){
  let calls=0;const resultValue=await withReviewedPhoto('file:///original.jpg',{active:()=>true,review:async()=>result,upload:async()=>{calls++;return true},remove:async()=>{}});
  assert.equal(calls,0);assert.equal(resultValue,result?.state==='rejected'?'excluded':false);
 }
});
test('cancellation after native inspection and failed network sends both clean derivative',async()=>{
 let removed=[];let sent=0;
 const ops={review:async()=>valid,active:()=>false,upload:async()=>{sent++;},remove:async p=>removed.push(p)};
 assert.equal(await withReviewedPhoto('file:///original.jpg',ops),false);assert.equal(sent,0);
 await assert.rejects(withReviewedPhoto('file:///original.jpg',{...ops,active:()=>true,upload:async()=>{throw Error('offline')}}));
 assert.deepEqual(removed,['file:///reviewed.jpg','file:///reviewed.jpg']);
});
test('one-time policy migration rechecks legacy uploads and preserves strict type exclusions',()=>{
 const state={revision:0,assets:{camera:{asset:{mediaType:'photo'},version:1,uploadedVersion:1,excluded:true},
  screenshot:{asset:{mediaSubtypes:['screenshot']},uploadedVersion:1}},manifest:{complete:true}};
 assert.equal(applyUploadReviewPolicy(state),true);assert.equal(state.assets.camera.excluded,false);
 assert.equal(state.assets.camera.uploadedVersion,undefined);assert.equal(state.assets.screenshot.excluded,true);
 assert.equal(state.manifest,undefined);state.assets.camera.uploadedVersion=1;
 assert.equal(applyUploadReviewPolicy(state),false);assert.equal(state.assets.camera.uploadedVersion,1);
});
