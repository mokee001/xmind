const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
const exportsBox = {};
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/home/calendarRecords.ts', 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText, { exports: exportsBox, Date, Math });
test('calendar orders real records without mutation and derives days from the following display', () => {
  const records = [ { id: 'old', date: '2026-10-01T08:00:00Z' }, { id: 'invalid', date: '?' }, { id: 'latest', date: '2026-10-08T08:00:00Z' }, { id: 'middle', date: '2026-10-03T08:00:00Z' } ];
  const entries = exportsBox.calendarEntries(records, Date.parse('2026-10-10T08:00:00Z'));
  assert.equal(JSON.stringify(entries.map(e => [e.id, e.displayDays])), JSON.stringify([['latest', 2], ['middle', 5], ['old', 2]]));
  assert.equal(records[0].id, 'old');
  assert.equal(records.length, 4);
  assert.equal(exportsBox.calendarEntries([]).length, 0);
});
