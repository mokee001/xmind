const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
function load(fail=false) {
 let content='[]';
 const box={exports:{},require:()=>({getInfoAsync:async()=>({exists:true}),readAsStringAsync:async()=>content,writeAsStringAsync:async(p,v)=>{if(fail)throw Error('disk');content=v;}})};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/displayTiming.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,box);
 return { ...box.exports, records:()=>JSON.parse(content) };
}
test('journal serializes concurrent marks and caps retained events',async()=>{
 const h=load();await Promise.all(Array.from({length:405},(_,i)=>h.recordTiming('/d/','trace','step'+i)));
 assert.equal(h.records().length,400);assert.equal(h.records()[0].event,'step5');
});
test('diagnostic storage failure never fails real work; work errors still propagate',async()=>{
 const h=load(true), t=h.createDisplayTiming('/d/');
 assert.equal(await t.measure('upload',async()=>42),42);
 await assert.rejects(t.measure('upload',async()=>{throw Error('network');}),/network/);
});
