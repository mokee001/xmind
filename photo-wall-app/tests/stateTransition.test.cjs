const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const ts = require('typescript');
const box = { exports: {} };
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/navigation/stateTransition.ts', 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText, box);
const { stateTransition, replacementDirection } = box.exports;
test('help pushes and returns without replaying the current hardware stage', () => {
  for (const stage of ['Search', 'Device', 'Pairing', 'Network', 'Connecting', 'Binding']) {
    assert.equal(stateTransition(stage, 'Help', undefined, 'Help'), 'push');
    assert.equal(stateTransition('Help', stage, undefined, 'Help'), 'pop');
    assert.equal(stateTransition(stage, stage, undefined, 'Help'), null);
  }
});
test('retry unwinds help before returning to a fresh search', () => {
  assert.equal(stateTransition('Help', 'Search', undefined, 'Help'), 'pop');
  assert.equal(stateTransition('Pairing', 'Search', undefined, 'Help'), 'replace');
  assert.equal(replacementDirection('Pairing', 'Search', ['Search', 'Device', 'Pairing']), 'pop');
});
test('connection entry and exit use the home stack without remounting home', () => {
  assert.equal(stateTransition('DeviceHome', 'DeviceConnection', 'DeviceHome'), 'push');
  assert.equal(stateTransition('DeviceConnection', 'DeviceHome', 'DeviceHome'), 'pop');
});
test('forward progress slides in; failed Wi-Fi returns to the network list', () => {
  const pages = ['Search', 'Device', 'Pairing', 'Network', 'Connecting', 'Binding'];
  for (let i = 1; i < pages.length; i++) {
    assert.equal(stateTransition(pages[i - 1], pages[i]), 'replace');
    assert.equal(replacementDirection(pages[i - 1], pages[i], pages), 'push');
  }
  assert.equal(replacementDirection('Connecting', 'Network', pages), 'pop');
});
