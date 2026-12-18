const {test}=require('node:test');const assert=require('node:assert/strict');
const fs=require('node:fs');const vm=require('node:vm');const ts=require('typescript');
const output=ts.transpileModule(fs.readFileSync('src/display/displayFlow.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}});
const box={exports:{},Error};vm.runInNewContext(output.outputText,box);
const {confirmDisplay,validateClaim}=box.exports;
const binding={deviceId:'device-a',accountToken:'test-only-token',apiBase:'https://example.test',name:'EchO'};
const ledger={records:[],pending:{revision:'revision-new',uri:'file:///saved-preview.png',title:'我的一天'}};
test('queued status alone is not proof of displayed content',()=>{
 assert.equal(confirmDisplay(ledger,{device_id:'device-a',revision:'revision-new',state:'queued'},binding,'2026-10-19'),ledger);
 assert.equal(confirmDisplay(ledger,{device_id:'device-a',revision:'revision-new',displayed_revision:'revision-old',state:'displayed'},binding,'2026-10-19'),ledger);
});
test('a matching ACK from a different device cannot create history',()=>{
 assert.equal(confirmDisplay(ledger,{device_id:'device-b',displayed_revision:'revision-new'},binding,'2026-10-19'),ledger);
});
test('exact display acknowledgement commits the saved image once, surviving restore',()=>{
 const restored=JSON.parse(JSON.stringify(ledger));
 const ack={device_id:'device-a',displayed_revision:'revision-new',state:'displayed'};
 const result=confirmDisplay(restored,ack,binding,'2026-10-19');
 assert.equal(result.records.length,1);assert.equal(result.records[0].image.uri,'file:///saved-preview.png');assert.equal(result.pending,undefined);
 assert.equal(confirmDisplay(result,ack,binding,'2026-10-20').records.length,1);
 assert.equal(confirmDisplay({...result,pending:ledger.pending},ack,binding,'2026-10-20').records.length,1);
});
test('binding accepts only the requested, claimed device with a usable credential',()=>{
 for(const data of [{device:{device_id:'device-b',claimed:true},account_token:'x'},{device:{device_id:'device-a',claimed:false},account_token:'x'},{device:{device_id:'device-a',claimed:true}}]) assert.throws(()=>validateClaim(data,'device-a','https://example.test'));
 assert.equal(validateClaim({device:{device_id:'device-a',claimed:true},account_token:'x'},'device-a','https://example.test').deviceId,'device-a');
});

test('large numeric publish revision uses the exact device string',()=>{
 const exact='1793700059955485696';
 assert.equal(box.exports.publicationRevision({revision:Number(exact),device:{revision:exact}}),exact);
 assert.throws(()=>box.exports.publicationRevision({revision:Number(exact)}));
});
test('legacy rounded pending revision recovers only from the same publish task',()=>{
 const exact='1793700059955485696';
 const old={records:[],pending:{...ledger.pending,revision:String(Number(exact)),timingId:'task-a'}};
 const device={device_id:'device-a',displayed_revision:exact,publish_task:{id:'task-a',revision:exact}};
 assert.equal(confirmDisplay(old,device,binding,'today').records[0].revision,exact);
 assert.equal(confirmDisplay(old,{...device,publish_task:{id:'other',revision:exact}},binding,'today'),old);
});

test('missing receipts and incomplete status never imply a binding change',()=>{
 const p={...ledger.pending,timingId:'task-a',acceptedAt:100000};
 const current={device_id:binding.deviceId,created_at:50,revision:'',displayed_revision:''};
 for(const status of [current,{...current,created_at:200,revision:undefined},{...current,created_at:200,displayed_revision:undefined},{...current,created_at:NaN},{...current,created_at:200,publish_task:{id:'task-a',revision:'new'}},{...current,created_at:200,device_id:'other'}]) {
  assert.equal(box.exports.publicationBindingChanged(p,undefined,binding,status),false);
 }
 assert.equal(box.exports.publicationBindingChanged({...p,bindingId:'same'},undefined,binding,{...current,created_at:200,binding_id:'same'}),false);
});
test('a new binding cannot acknowledge an old binding publication',()=>{
 const old={...ledger,pending:{...ledger.pending,bindingId:'old-binding'}};
 const device={device_id:binding.deviceId,binding_id:'new-binding',displayed_revision:old.pending.revision};
 assert.equal(confirmDisplay(old,device,{...binding,bindingId:'new-binding'},'today'),old);
});
