const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
const api = {};
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/device/knownDeviceReconnect.js', 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
}).outputText, { exports: api, setTimeout, clearTimeout, Promise });
const tick = () => new Promise(resolve => setImmediate(resolve));
async function until(predicate) { for (let i = 0; i < 100; i++) { if (predicate()) return; await tick(); } assert.fail('expected state was not reached'); }
function fixture({ saved = 'transport-590', info, pending = false, restored = false } = {}) {
  const calls = [], logs = [], records = new Map(saved ? [['pwe6-E590', saved]] : []);
  let managerStarts = 0;
  let disconnected, rejectPending, scan, power = 'PoweredOn';
  const device = {
    id: 'transport-590',
    onDisconnected: cb => { disconnected = cb; return { remove() { calls.push('unsubscribe'); } }; },
    discoverAllServicesAndCharacteristics: async () => { calls.push('discover'); return device; },
  };
  const manager = {
    state: async () => power,
    onStateChange: callback => { callback(power); return { remove() {} }; },
    connectedDevices: async () => restored ? [device] : [],
    connectToDevice: async (id, options) => { calls.push(['connect', id, options]); if (pending) return new Promise((_, reject) => { rejectPending = reject; }); return device; },
    cancelDeviceConnection: async id => { calls.push(['cancel', id]); if (rejectPending) { const reject = rejectPending; rejectPending = null; reject(Error('cancelled')); } },
    startDeviceScan: async (services, options, callback) => { calls.push(['scan', [...services]]); scan = callback; },
    stopDeviceScan: async () => { calls.push('scan_stop'); },
  };
  const link = new api.KnownDeviceReconnect({ manager: () => { managerStarts++; return manager; }, serviceUUID: 'echo-service',
    readInfo: async () => { calls.push('read_encrypted_info'); return info || { deviceId: 'pwe6-E590', supportsLinkReconnect: true }; },
    load: async id => records.get(id), save: async (id, value) => { value ? records.set(id, value) : records.delete(id); },
    log: (event, data) => logs.push({ event, data }),
  });
  return { link, calls, logs, records, managerStarts: () => managerStarts, found: device => scan(null, device), disconnect: () => disconnected(), powerOff: () => { power = 'PoweredOff'; } };
}
test('confirmed device reconnects by saved UUID, checks full encrypted identity and sends no provisioning commands', async () => {
 const f = fixture(); await f.link.setDevice('pwe6-E590'); await until(() => f.logs.some(e => e.event === 'known_device_linked'));
 assert.equal(f.calls.filter(c => Array.isArray(c) && c[0] === 'connect').length, 1);
 assert.ok(f.calls.includes('read_encrypted_info')); assert.ok(!f.calls.some(c => Array.isArray(c) && c[0] === 'scan'));
 await f.link.setDevice(null); assert.ok(f.calls.includes('unsubscribe'));
});
test('logout/unbind cancels a pending native connection and drains it before provisioning can own BLE', async () => {
 const f = fixture({ pending: true }); await f.link.setDevice('pwe6-E590'); await until(() => f.calls.some(c => Array.isArray(c) && c[0] === 'connect'));
 await f.link.setDevice(null); assert.ok(f.calls.some(c => Array.isArray(c) && c[0] === 'cancel'));
 assert.equal(f.logs.length, 0);
});
test('wrong hardware ID never becomes a trusted link and invalidates the old transport hint', async () => {
 const f = fixture({ info: { deviceId: 'other-E590', supportsLinkReconnect: true } });
 await f.link.setDevice('pwe6-E590'); await until(() => f.logs.length > 0); await f.link.setDevice(null);
 assert.ok(!f.records.has('pwe6-E590')); assert.ok(!f.logs.some(e => e.event === 'known_device_linked'));
});
test('a legacy firmware is not kept connected in provisioning mode', async () => {
 const f = fixture({ info: { deviceId: 'pwe6-E590' } }); await f.link.setDevice('pwe6-E590'); await until(() => f.logs.length > 0); await f.link.setDevice(null);
 assert.equal(f.logs[0].data.reason, 'firmware_reconnect_unsupported'); assert.ok(f.calls.some(c => Array.isArray(c) && c[0] === 'cancel'));
});
test('a cloud binding without local physical confirmation never silently pairs a new phone', async () => {
 const f = fixture({ saved: null }); await f.link.setDevice('pwe6-E590'); await tick(); await f.link.setDevice(null);
 assert.ok(!f.calls.some(c => Array.isArray(c) && ['scan', 'connect'].includes(c[0])));
 assert.equal(f.logs.length, 0); assert.equal(f.managerStarts(), 0);
});
test('rapid account/binding changes cannot start an obsolete reconnect worker', async () => {
 const f = fixture(); const first = f.link.setDevice('obsolete'); const second = f.link.setDevice('pwe6-E590');
 await Promise.all([first, second]); await until(() => f.logs.some(e => e.event === 'known_device_linked')); await f.link.setDevice(null);
 assert.ok(!f.logs.some(e => e.data?.deviceId === 'obsolete'));
});
test('hardware disconnect is retried without Wi-Fi setup or another physical authorization', async () => {
 const f = fixture(); await f.link.setDevice('pwe6-E590'); await until(() => f.logs.some(e => e.event === 'known_device_linked'));
 f.disconnect(); await new Promise(resolve => setTimeout(resolve, 1600)); await until(() => f.logs.filter(e => e.event === 'known_device_linked').length === 2);
 await f.link.setDevice(null);
});
test('Bluetooth off remains cancellable without requesting permission or starting setup', async () => {
 const f = fixture(); f.powerOff(); await f.link.setDevice('pwe6-E590'); await tick(); await f.link.setDevice(null); assert.ok(!f.calls.some(c => Array.isArray(c) && c[0] === 'connect'));
});

test('iOS restored GATT connection is verified and reused instead of connected twice', async () => {
 const f = fixture({ restored: true }); await f.link.setDevice('pwe6-E590'); await until(() => f.logs.some(e => e.event === 'known_device_linked'));
 assert.ok(!f.calls.some(c => Array.isArray(c) && c[0] === 'connect')); assert.ok(f.calls.includes('read_encrypted_info'));
 await f.link.setDevice(null);
});
