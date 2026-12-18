const {test}=require('node:test');const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function fixture(){
 let finish,timer,cancelled=0,created=0;const removed=[];
 const deps={'expo-secure-store':{},'expo-file-system/legacy':{
  createDownloadResumable:()=>{created++;return{downloadAsync:()=>new Promise(resolve=>finish=resolve),cancelAsync:async()=>{cancelled++;}}},
  getInfoAsync:async()=>({exists:true,size:100}),deleteAsync:async path=>removed.push(path),
 }};
 const box={exports:{},require:n=>deps[n],Date,Math,Promise,Error,setTimeout:fn=>{timer=fn;return 1},clearTimeout:()=>{}};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/displayStorage.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,box);
 return{download:signal=>box.exports.cachePreview('/d/','https://test/image','test',signal),finish:result=>finish(result),timeout:()=>timer(),removed,get cancelled(){return cancelled},get created(){return created}};
}
test('preview is returned only after a complete successful download',async()=>{
 const f=fixture(),download=f.download();f.finish({status:200});assert.match(await download,/^\/d\/.+\.png$/);assert.equal(f.cancelled,0);
});
test('preview timeout cancels the transfer and a late response cannot resume publication',async()=>{
 const f=fixture(),download=f.download();const rejected=assert.rejects(download,/超时/);f.timeout();await rejected;f.finish({status:200});assert.equal(f.cancelled,1);assert.ok(f.removed.length);
});
test('aborted task cannot start or retain a preview download',async()=>{
 const f=fixture(),c=new AbortController();c.abort();await assert.rejects(f.download(c.signal),/暂停/);assert.equal(f.created,0);
 const active=new AbortController(),download=f.download(active.signal);const rejected=assert.rejects(download,/暂停/);active.abort();await rejected;assert.equal(f.cancelled,1);
});
