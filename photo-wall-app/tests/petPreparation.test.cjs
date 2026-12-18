const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
function harness(photos, granted = true, fail = false, pending = 0) {
 let syncs = 0;
 const dependencies = {
  './photoPreferences':{defaultPreferences:{version:2,selected:[]},preferredAlbumIds:()=>[],preferredCollectionIds:()=>[],preferenceSources:()=>['all'],preferenceFilters:()=>({filters:[]})},
  'expo-media-library': { getPermissionsAsync: async () => ({granted}) },
  './displayApi': { headers: () => ({}), api: async () => { if(syncs && pending-- > 0) throw Object.assign(Error('indexing'),{status:409}); if(fail && (fail !== 409 || !syncs)) throw Object.assign(Error('offline'),{status:fail===409?409:503}); return {photos: syncs && fail === 409 ? Array.from({length:5},(_,id)=>({id})) : photos}; } },
  './syncRecognizedAlbum': { syncRecognizedAlbum: async (...args) => { syncs++; assert.equal(args[6].maxUploads,12); assert.notEqual(args[6].recentOnly,true); } },
 };
 const box = { exports:{}, require: name => dependencies[name], Error, setTimeout: fn => setTimeout(fn,0), clearTimeout };
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/petPreparation.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,box);
 return { run:()=>box.exports.preparePetPool('1',{},new AbortController().signal,()=>{}), get syncs(){return syncs;} };
}
test('sufficient candidates start without waiting for upload',async()=>{const h=harness(Array.from({length:5},(_,id)=>({id})));await h.run();assert.equal(h.syncs,0);});
test('empty pool performs only bounded incremental refill',async()=>{const h=harness([]);await assert.rejects(h.run(),/本轮已检查/);assert.equal(h.syncs,6);});
test('permission revoked blocks cached pool',async()=>{const h=harness([{id:'a'}],false);await assert.rejects(h.run());assert.equal(h.syncs,0);});
test('failed or malformed pool response never triggers blind sync',async()=>{for(const h of [harness([],true,true),harness(null)]){await assert.rejects(h.run());assert.equal(h.syncs,0);}});

test('new account without a library can perform its first upload',async()=>{const h=harness([],true,409);await h.run();assert.equal(h.syncs,1)});

test('waits for asynchronous indexing after one upload without uploading again',async()=>{
 const h=harness([],true,409,2);await h.run();assert.equal(h.syncs,1);
});
test('indexing wait has a finite boundary',async()=>{
 const h=harness([],true,false,30);await assert.rejects(h.run(),/仍在识别/);assert.equal(h.syncs,1);
});

test('reduced pet layout can start from fewer than five candidates',async()=>{const h=harness([{id:'cat'}]);await h.run();assert.equal(h.syncs,0);});
