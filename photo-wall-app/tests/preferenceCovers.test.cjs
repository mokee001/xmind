const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const ts = require('typescript');
const { createHash } = require('node:crypto');

function load(path) {
  const box = { exports: {} };
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(path, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
  }).outputText, box);
  return box.exports;
}
const { groupMoments, editPeople, emptyEdits } = load('src/display/momentGroups.ts');
const { preferenceCovers } = load('src/home/preferenceCovers.ts');
const hash = s => createHash('sha256').update(s).digest('hex');
const shot = (key, faces = [], categories = ['people'], taken = 1) => ({
  key, sha: hash(key), cover: 'https://example.invalid/' + key, version: 10, categories, taken, faces,
  people: [], flags: [],
});
const face = (box, quality = .7, angle = 0) => ({ box, quality, print: [Math.cos(angle), Math.sin(angle)] });
const simple = (key, q = .7, angle = 0) => shot(key, [face([.36,.25,.57,.47], q, angle)]);
const pair = (key = 'pair') => shot(key, [face([.25,.23,.4,.42]), face([.53,.22,.68,.41], .7, 1.5)]);
const people = 'cloud-reviewed_people', plants = 'cloud-reviewed_plants';
const card = (id, original) => ({ id, avatar: original.cover, count: 42, kind: 'topic',
  filters: ['local_' + id.split('_').pop()] });
function select(rows, groups = groupMoments(rows), pending = false, previous) {
  return preferenceCovers([card(people,rows[0])], rows, groups, pending, previous)[people];
}

test('a clear group beats the newest distant hiker and an adequate solo portrait', () => {
  const distant = shot('mountain', [face([.41,.35,.48,.43], .9)], ['nature','people'], 100);
  const rows = [distant, simple('portrait'), pair()];
  const items = [card(people,distant), card('cloud-reviewed_nature',distant)];
  const groups = groupMoments(rows), before = JSON.stringify({ items, rows, groups });
  const result = preferenceCovers(items, rows, groups, false);
  assert.equal(result[people].key, 'pair');
  assert.deepEqual(Object.keys(result), [people]);
  assert.equal(JSON.stringify({ items, rows, groups }), before);
  assert.equal(select([...rows].reverse()).key, 'pair');
  assert.equal(select([distant,simple('portrait')]).key, 'portrait');
});

test('native expanded crop keeps both heads above the caption, with room around them', () => {
  const image = pair(), { box: [x,y,r,b] } = select([image]);
  for (const [width,height] of [[1000,1000],[900,1200],[1200,900]]) {
    const side = Math.min(width, height, 1.9 * Math.max((r-x) * width, (b-y) * height));
    const origin = (center, size) => Math.max(0, Math.min(size-side, center * size - side / 2));
    const left = origin((x+r)/2,width), top = origin((y+b)/2,height);
    for (const { box: [l,t,right,btm] } of image.faces) {
      assert.ok((l*width-left)/side > .05 && (right*width-left)/side < .95);
      assert.ok((t*height-top)/side > .09 && (btm*height-top)/side < .73);
    }
  }
});

test('prefer a distinct photo to the individual card, skip soft and unsuitable covers', () => {
  const hero = simple('hero',.88), alternative = simple('alternative',.77);
  const rows = [hero, alternative, simple('soft',.26,2), shot('edge', [face([.07,.71,.27,.97], .84, 1.5)])];
  const groups = groupMoments(rows);
  assert.equal(groups.people.find(p => p.visible).avatar, hero.cover);
  assert.equal(groups.people.find(p => p.visible).members[0].quality, .88);
  assert.equal(select(rows,groups).key, 'alternative');
  assert.equal(select([simple('soft',.26), simple('sharp',.63,2)]).key, 'sharp');
});

test('only authorized, non-hidden, current-version members can replace a people cover', () => {
  const good = simple('good',.9), other = simple('other',.5,1.5);
  const rows = [good,other], groups = groupMoments(rows);
  const who = groups.people.find(p => p.members[0].key === 'good');
  const edits = editPeople(groups, emptyEdits(), {type:'hide',who:who.id,face:who.members[0].face});
  assert.equal(select(rows,groupMoments(rows,edits)).key,'other');
  assert.equal(select(rows,groupMoments([other])).key,'other');
  for (const stale of [{version:11},{categories:['pets']},{cover:'replaced'}]) {
    assert.equal(select([{...good,...stale},other],groups).key,'other');
  }
  assert.equal(select([good],groupMoments([]),true),null);
  assert.equal(select([good],groupMoments([]),false),undefined);
  assert.equal(preferenceCovers([card(people,good)],[],groups,true)[people],undefined);
});

test('no wrong first cover or churn as batches arrive, reselect on completion or loss of access', () => {
  const a = simple('a'), b = pair(), rows = [a,b];
  const first = select(rows,groupMoments([a]),true);
  assert.equal(first.key,'a');
  assert.equal(select(rows,groupMoments(rows),true,{[people]:first}).key,'a');
  assert.equal(select(rows,groupMoments(rows),false,{[people]:first}).key,'pair');
  assert.equal(select(rows,groupMoments([b]),true,{[people]:first}).key,'pair');
});

test('prefer plants as the subject without changing the pet card, counts, or category membership', () => {
  const mixed = shot('mixed',[],['pets','plants'],50), pure = shot('flower',[],['plants']);
  const nature = shot('garden',[],['nature','plants'],40);
  const rows = [mixed,nature,pure], cards = [card(plants,mixed),card('cloud-reviewed_pets',mixed)];
  const before = JSON.stringify({ rows,cards });
  const render = (eligible,pending=false) => preferenceCovers(cards,rows,groupMoments(eligible),pending);
  assert.equal(render(rows)[plants].key, 'flower');
  assert.equal(render([mixed,nature])[plants].key, 'garden');
  assert.equal(render([mixed])[plants], undefined);
  assert.equal(render([],true)[plants], null);
  assert.equal(render(rows)['cloud-reviewed_pets'], undefined);
  assert.equal(preferenceCovers([card(plants,pure)],rows,groupMoments(rows),false)[plants],undefined);
  assert.equal(JSON.stringify({ rows,cards }), before);
});
