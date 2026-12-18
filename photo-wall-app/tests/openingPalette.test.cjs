const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
function load(path, require) {
  const scope = { exports: {}, require };
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(path, 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText, scope);
  return scope.exports;
}
const timeline = load('src/opening/timeline.ts');
const { openingColorAt } = load('src/opening/palette.ts', name => {
  assert.equal(name, './timeline'); return timeline;
});
test('the first photo reveal does not change the decorative veil colour', () => {
  for (let ms = 0; ms <= 1220; ms++) assert.equal(openingColorAt(ms), '#fdff44');
});
test('each palette transition starts and ends at its adjacent stage colours', () => {
  for (let i = 1; i < timeline.stages.length; i++) {
    const stage = timeline.stages[i], previous = timeline.stages[i - 1];
    assert.equal(openingColorAt(stage.start), previous.color);
    assert.equal(openingColorAt(stage.start + timeline.TRANSITION), stage.color);
    for (let ms = stage.start + 1; ms <= stage.start + timeline.TRANSITION; ms++) {
      const before = openingColorAt(ms - 1), after = openingColorAt(ms);
      for (const offset of [1, 3, 5]) {
        assert.ok(Math.abs(parseInt(before.slice(offset, offset + 2), 16) - parseInt(after.slice(offset, offset + 2), 16)) <= 2);
      }
    }
  }
});
test('seeking and replaying resolve the same colours without stale stage state', () => {
  assert.equal(openingColorAt(3660), '#000000');
  assert.equal(openingColorAt(0), '#fdff44');
  assert.equal(openingColorAt(1550), '#5c81e7');
  assert.equal(openingColorAt(3660), '#000000');
});
