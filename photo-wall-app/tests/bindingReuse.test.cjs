const {test}=require('node:test'),assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function harness(response){
 let claims=0;
 const previous={deviceId:'a',accountToken:'owner',apiBase:'https://test',name:'EchO'};
 const box={exports:{},AbortController,setTimeout,clearTimeout,Error,JSON,require:name=>name==='./displayFlow'?{validateClaim:()=>previous}:{provisionApiBase:'https://test'},fetch:async(url)=>{
  if(url.endsWith('/auto-claim')){claims++;return {ok:true,text:async()=>JSON.stringify({})}}
  if(response instanceof Error)throw response;
  return {ok:response.status===undefined,status:response.status||200,text:async()=>JSON.stringify(response)};
 }};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/displayApi.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,box);
 return {get claims(){return claims},run:()=>box.exports.reuseOrClaimDevice(previous,'a','setup',new AbortController().signal,'owner')};
}
for(const response of [Error('offline'),{status:401,error:'expired'},{status:500,error:'service'},{devices:[{device_id:'a'}]},{}])test('query failure never reclaims device '+JSON.stringify(response),async()=>{
 const h=harness(response);await assert.rejects(h.run());assert.equal(h.claims,0);
});
test('confirmed membership reuses credential and latest binding ID',async()=>{
 const h=harness({devices:[{device_id:'a',claimed:true,binding_id:'b'}]});assert.equal((await h.run()).bindingId,'b');assert.equal(h.claims,0);
});
test('confirmed absent membership allows explicit pairing to claim once',async()=>{
 const h=harness({devices:[]});await h.run();assert.equal(h.claims,1);
});
