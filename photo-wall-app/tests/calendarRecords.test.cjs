const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
const compile = file => ts.transpileModule(fs.readFileSync(file, 'utf8'),
  { compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText;
const exportsBox = {}, modes = {};
vm.runInNewContext(compile('src/display/dailyTemplateModes.ts'), { exports: modes });
vm.runInNewContext(compile('src/home/calendarRecords.ts'), { exports: exportsBox, Date, Math,
  require(name) { assert.equal(name, '../display/dailyTemplateModes'); return modes; } });
test('calendar orders real records without mutation and derives days from the following display', () => {
  const records = [ { id: 'old', date: '2026-10-01T08:00:00Z' }, { id: 'invalid', date: '?' }, { id: 'latest', date: '2026-10-08T08:00:00Z' }, { id: 'middle', date: '2026-10-03T08:00:00Z' } ];
  const entries = exportsBox.calendarEntries(records, Date.parse('2026-10-10T08:00:00Z'));
  assert.equal(JSON.stringify(entries.map(e => [e.id, e.displayDays])), JSON.stringify([['latest', 2], ['middle', 5], ['old', 2]]));
  assert.equal(records[0].id, 'old');
  assert.equal(records.length, 4);
  assert.equal(exportsBox.calendarEntries([]).length, 0);
});
test('calendar displays 超赞 for new and archived GO titles without rewriting history or other themes', () => {
  const date = '2026-12-23T03:00:00Z';
  const records = [
    { id: 'stored', date, templateId: 'go_model_1', title: 'GO' },
    { id: 'legacy', date, title: 'go_model_1' },
    { id: 'untitled', date, templateId: 'go_model_1' },
    { id: 'english', date, templateId: 'go_model_1', title: 'gogo' },
    { id: 'no-id', date, title: 'gogo' },
    { id: 'new', date, templateId: 'go_model_1', title: '超赞' },
    { id: 'other-id', date, templateId: 'sticker_model_1', title: 'gogo' },
    { id: 'other', date, templateId: 'cool_model_1', title: '6767' },
    { id: 'unrelated', date, title: 'GO' },
  ];
  const original = structuredClone(records);
  const entries = exportsBox.calendarEntries(records);
  assert.deepEqual(Array.from(entries, e => e.title), ['超赞', '超赞', '超赞', '超赞', '超赞', '超赞', 'gogo', '6767', 'GO']);
  assert.deepEqual(Array.from(entries, e => e.templateId), records.map(r => r.templateId));
  assert.deepEqual(records, original);
});
