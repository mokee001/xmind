const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
const old = { deviceId: 'E590', name: 'old', accountToken: 'secret', apiBase: 'https://example.test' };
function setup({ cached = old, credential = null, response = { devices: [{ device_id: 'E590', claimed: true, name: 'cloud' }] }, fail = false } = {}) {
 const calls = [], exports = {};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/restoreBinding.ts', 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText, {
  exports, require: name => name === './unbindDevice' ? { reconcileUnbind: async (_, __, devices) => devices } : name === './displayApi' ? { api: async (base, path, options) => { calls.push(['query', options.headers['X-Account-Token']]); if (fail) throw Error('offline'); return response; } } : {
   applyAccountReset: async (phone,epoch)=>calls.push(['reset',phone,epoch]), loadBinding: async phone => { calls.push(['phone', phone]); return cached; }, loadAccountCredential: async () => credential,
   saveBinding: async (phone, binding) => calls.push(['save', binding]), removeBinding: async phone => calls.push(['remove', phone]),
  },
 });
 return { restore: exports.restoreCloudBinding, calls };
}
test('same-phone relogin restores the cloud device using retained credentials', async () => {
 const x = setup(); const result = await x.restore('13800138000');
 assert.equal(result.name, 'cloud'); assert.equal(result.accountToken, 'secret');
 assert.equal(x.calls.find(c => c[0] === 'query')[1], 'secret');
});
test('lost selected-device cache can be recovered using separate account credential', async () => {
 const x = setup({ cached: null, credential: old }); assert.equal((await x.restore('13800138000')).deviceId, 'E590');
});
test('confirmed cloud unbind clears only selected-device cache', async () => {
 const x = setup({ response: { devices: [] } }); assert.equal(await x.restore('13800138000'), null);
 assert.equal(x.calls.filter(c => c[0] === 'remove').length, 1);
});
test('offline or malformed response never clears cached binding', async () => {
 for (const options of [{ fail: true }, { response: {} }, { response: { devices: [null] } }]) {
  const x = setup(options); await assert.rejects(x.restore('13800138000'));
  assert.equal(x.calls.some(c => c[0] === 'remove' || c[0] === 'save'), false);
 }
});
test('a phone number alone never grants cloud access', async () => {
 const x = setup({ cached: null }); assert.equal(await x.restore('13900139000'), null);
 assert.equal(x.calls.some(c => c[0] === 'query'), false);
});
test('multiple owned devices retain the previously selected device', async () => {
 const x = setup({ response: { devices: [{ device_id: 'B4DC', claimed: true }, { device_id: 'E590', claimed: true }] } });
 assert.equal((await x.restore('13800138000')).deviceId, 'E590');
});

test('verified cloud account takes precedence over stale demo device cache',async()=>{
 const x=setup({credential:{apiBase:old.apiBase,accountToken:'verified-account'},response:{devices:[{device_id:'B4DC',claimed:true}]}});
 const result=await x.restore('13800138000');assert.equal(result.deviceId,'B4DC');assert.equal(result.accountToken,'verified-account');assert.equal(x.calls.find(c=>c[0]==='query')[1],'verified-account');
});

test('server account reset is applied even when no devices remain bound', async()=>{
 const x=setup({response:{devices:[],account_reset_epoch:'reset-1234567890123456'}});
 assert.equal(await x.restore('13800138000'),null);
 assert.deepEqual(x.calls.find(c=>c[0]==='reset'),['reset','13800138000','reset-1234567890123456']);
});

test('guest migration cannot replace or clear binding before requested ownership is confirmed',async()=>{
 for(const devices of [[],[{device_id:'B4DC',claimed:true}]]){
  const x=setup({response:{devices}});await assert.rejects(x.restore('1','E590'),/原设备归属/);
  assert.equal(x.calls.some(c=>c[0]==='save'||c[0]==='remove'),false);
 }
});
