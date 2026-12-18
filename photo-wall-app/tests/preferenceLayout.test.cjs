const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const ts = require('typescript');

const box = { exports: {} };
const source = fs.readFileSync('src/home/preferenceLayout.ts', 'utf8');
vm.runInNewContext(ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
}).outputText, box);
const { preferenceSheetHeight, preferenceGrid, preferenceGap } = box.exports;

test('all preference variants keep the 393×852 sheet and footer in place', () => {
  assert.equal(preferenceSheetHeight(852), 748);
  assert.equal(preferenceGap, 10);
  for (let count = 1; count <= 12; count++) {
    const { columns, leftInset, tile } = preferenceGrid(353, count);
    assert.deepEqual([columns, leftInset, tile.width, tile.height], count <= 4 ? [2, -1, 172, 171] : [3, 0, 111, 112]);
    const rows = Math.ceil(count / columns);
    assert.ok(116 + rows * tile.height + (rows - 1) * preferenceGap <= 594);
  }
});

test('wrapped cards have explicit nonzero heights and stay within their measured viewport', () => {
  for (const width of [280, 335, 350, 353, 362, 390, 400.5]) {
    for (const count of [1, 2, 3, 4, 5, 7, 8, 12, 13, 25]) {
      const { columns, leftInset, tile } = preferenceGrid(width, count);
      assert.ok(tile.height > 0 && tile.width > 0);
      const used = tile.width * columns + (columns - 1) * preferenceGap;
      assert.ok(used <= width - leftInset);
      assert.ok(width - leftInset - used < columns);
    }
  }
});
