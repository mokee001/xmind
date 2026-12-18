const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
const api = {};
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/device/pairingPresentation.ts', 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 } }).outputText, { exports: api });
test('Bluetooth power and permission failures are not shown as no nearby devices', () => {
 assert.equal(api.searchPresentation(api.bluetoothIssue({ power: 'off', bluetooth: 'allowed' }), '').title, '请开启手机蓝牙');
 assert.equal(api.bluetoothIssue(null, '请在系统设置中允许 PhotoWall 使用蓝牙'), 'denied');
 assert.equal(api.searchPresentation('denied', '').button, '开启手机蓝牙');
 assert.equal(api.searchPresentation('restricted', '').title, '蓝牙访问受限');
 assert.equal(api.searchPresentation('unsupported', '').button, '');
});
test('empty scan, transport failure and active search have distinct messaging', () => {
 assert.equal(api.searchPresentation(null, '').button, '');
 assert.equal(api.searchPresentation(null, '未发现设备，请确认设备已开启配对模式').title, '未发现可连接设备');
 assert.equal(api.searchPresentation(null, '扫描连接异常').title, '设备搜索失败');
 assert.equal(api.bluetoothIssue({ power: 'on', bluetooth: 'allowed' }, '请打开手机蓝牙后重试'), null);
});
