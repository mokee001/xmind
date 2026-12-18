const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');

function fixture() {
  let dependencies, cleanup;
  const events = [], api = {};
  const useEffect = (effect, next) => {
    if (dependencies && next.every((value, index) => Object.is(value, dependencies[index]))) return;
    cleanup?.(); dependencies = next; cleanup = effect();
  };
  vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/device/useKnownDeviceReconnect.ts', 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS },
  }).outputText, { exports: api, require: name => {
    if (name === 'react') return { useEffect };
    if (name === './bleProvisioning') return { watchBoundDevice: id => {
      events.push(['watch', id]); return () => events.push(['cancel', id]);
    } };
    throw Error(name);
  } });
  const render = (display, account = 'account-A', stage = 'done') =>
    api.useKnownDeviceReconnect(account, stage, display.ready, display.binding);
  return { events, render, unmount: () => cleanup?.() };
}
const bound = { ready: true, binding: { deviceId: 'E590', bindingId: 'binding-A' }, bindingError: '' };

test('cached binding reconnects during cloud outage and repeated cloud errors do not drop an existing link', () => {
  const f = fixture();
  f.render({ ...bound, bindingError: 'offline' });
  f.render({ ...bound, binding: { ...bound.binding }, bindingError: 'timeout' });
  f.render(bound);
  assert.deepEqual(f.events, [['watch', 'E590']]);
  f.unmount(); assert.deepEqual(f.events.at(-1), ['cancel', 'E590']);
});
test('confirmed unbind and account switch cancel the previous link', () => {
  const f = fixture(); f.render(bound);
  f.render({ ...bound, binding: null });
  assert.deepEqual(f.events, [['watch', 'E590'], ['cancel', 'E590']]);
  f.render(bound); f.render(bound, 'account-B');
  assert.deepEqual(f.events.slice(-2), [['cancel', 'E590'], ['watch', 'E590']]);
  f.unmount();
});
test('setup owns the radio; reconnect resumes only when setup and hydration finish', () => {
  const f = fixture(); f.render({ ...bound, ready: false });
  f.render(bound, 'account-A', 'scanning'); assert.deepEqual(f.events, []);
  f.render(bound); f.render(bound, 'account-A', 'wifi');
  assert.deepEqual(f.events, [['watch', 'E590'], ['cancel', 'E590']]);
  f.render(bound); assert.deepEqual(f.events.at(-1), ['watch', 'E590']); f.unmount();
});
