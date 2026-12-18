const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
const scope = { exports: {}, Math };
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/components/sheetGesture.ts', 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText, scope);
const { shouldStartSheetDrag: start, shouldDismissSheet: dismiss } = scope.exports;
test('downward header drag dismisses but horizontal device selection and list scroll do not', () => {
  assert.equal(start(2, 20, 451, 441), true);
  assert.equal(start(35, 20, 451, 441), false);
  assert.equal(start(2, -30, 451, 441), false);
  assert.equal(start(2, 30, 600, 441), false);
  assert.equal(start(2, 30, 600, 441, 406), true);
  assert.equal(start(35, 20, 600, 441, 406), false);
  assert.equal(start(0, 30, 200, 441), false);
});
test('tiny movements snap back; deliberate distance or downward flick closes', () => {
  assert.equal(dismiss(10, 2, 406), false);
  assert.equal(dismiss(30, .1, 406), false);
  assert.equal(dismiss(30, .8, 406), true);
  assert.equal(dismiss(100, .1, 406), true);
  assert.equal(dismiss(-100, -.8, 406), false);
  assert.equal(dismiss(100, .1, 700), false);
  assert.equal(dismiss(150, .1, 700), true);
});
