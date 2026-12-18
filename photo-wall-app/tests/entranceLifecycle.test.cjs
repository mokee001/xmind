const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
const scope = { exports: {}, setTimeout, clearTimeout };
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/opening/entranceLifecycle.ts', 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText, scope);
const { runEntrance } = scope.exports;
function harness() {
  let callback, task, settlements = 0, stops = 0;
  const clock = { setTimeout: cb => { task = cb; return 1; }, clearTimeout: () => { task = null; } };
  const animation = { start: cb => { callback = cb; }, stop: () => { stops++; callback?.({ finished: false }); } };
  const dispose = runEntrance(animation, () => settlements++, 1380, clock);
  return { complete: () => callback({ finished: true }), interrupt: () => callback({ finished: false }), deadline: () => task?.(), dispose, state: () => ({ settlements, stops, pending: !!task }) };
}
test('native animation completion exposes the page exactly once, even if stop invokes its callback', () => {
  const h = harness(); h.complete(); h.complete(); assert.equal(h.state().settlements, 1); assert.equal(h.state().pending, false);
});
test('interrupted animation cannot leave the login page inaccessible', () => {
  const h = harness(); h.interrupt(); assert.equal(h.state().settlements, 1); assert.equal(h.state().pending, false);
});
test('missing native completion callback is recovered by the deadline', () => {
  const h = harness(); h.deadline(); assert.equal(h.state().settlements, 1); h.complete(); assert.equal(h.state().settlements, 1);
});
test('back navigation/unmount cancels animation without later state updates', () => {
  const h = harness(); h.dispose(); h.complete(); h.deadline(); assert.equal(h.state().settlements, 0); assert.equal(h.state().pending, false);
});
test('failed animation startup still exposes the login page', () => {
  let settled = 0, task;
  runEntrance({ start: () => { throw Error('native animation unavailable'); }, stop: () => {} }, () => settled++, 1380,
    { setTimeout: cb => { task = cb; return 1; }, clearTimeout: () => { task = null; } });
  assert.equal(settled, 1); assert.equal(task, null);
});
