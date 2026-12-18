const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
function setup() {
 const storage = new Map(), exports = {};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/home/localHistory.ts', 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 } }).outputText, { exports, require: name => name === 'react-native' ? { Platform: { OS: 'web' } } : name.includes('loginSession') ? { DEVICE_LOCAL: 'device-local' } : {}, window: { localStorage: { getItem: k => storage.get(k), setItem: (k,v) => storage.set(k,v) } }, Map, Set, Date, Promise, JSON, encodeURIComponent });
 return exports;
}
const record = id => ({ id, date: '2026-11-04T00:00:00Z', image: { uri: 'file:///documents/test.png' }, title: '我的投屏' });
test('guest favourites persist; merging is explicit, additive, idempotent and account isolated', async () => {
 const api = setup();
 await api.archiveRecords('device-local', [record('one'), record('two')]);
 await api.storeLikes('device-local', ['one']);
 assert.equal((await api.readHistory('device-local')).likes[0], 'one');
 assert.equal((await api.readHistory('account-a')).records.length, 0);
 await api.archiveRecords('account-a', [record('one'), record('three')]);
 await api.storeLikes('account-a', ['three']);
 await api.mergeGuestHistory('account-a'); await api.mergeGuestHistory('account-a');
 const result = await api.readHistory('account-a');
 assert.equal(result.records.length, 3);
 assert.deepEqual([...result.likes].sort(), ['one', 'three']);
 assert.equal((await api.readHistory('device-local')).records.length, 2);
 assert.equal((await api.readHistory('account-b')).records.length, 0);
});
test('concurrent record archival and favourite changes retain both writes', async () => {
 const api = setup();
 await Promise.all([api.archiveRecords('device-local', [record('one')]), api.storeLikes('device-local', ['one']), api.archiveRecords('device-local', [record('two')])]);
 const result = await api.readHistory('device-local');
 assert.equal(result.records.length, 2); assert.equal(result.likes[0], 'one');
 await api.storeLikes('device-local', []);
 assert.equal((await api.readHistory('device-local')).likes.length, 0);
});
