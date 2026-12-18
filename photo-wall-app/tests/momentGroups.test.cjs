const { test } = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const fs = require('node:fs');
const vm = require('node:vm');
const ts = require('typescript');

const box = { exports: {} };
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/momentGroups.ts', 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
}).outputText, box);
const { groupMoments, editPeople, emptyEdits, resolveId, resolveMoments } = box.exports;

const day = 86400000, minute = 60000, start = Date.UTC(2025, 0, 1, 8);
const hash = value => createHash('sha256').update(value).digest('hex');
const face = (angle, side = 0, quality = .8) => ({
  print: [Math.cos(angle), Math.sin(angle)], quality,
  box: [.05 + side * .5, .1, .35 + side * .5, .5],
});
const pair = () => [face(0), face(1.5, 1)];
function photo(name, angle = 0, options = {}) {
  return { key: hash(name), sha: hash('sha/' + name), version: 1, taken: start,
    cover: 'https://example.invalid/' + name, categories: ['daily', 'people'],
    people: [], flags: [], faces: angle === null ? [] : [face(angle)], ...options };
}
const priorOf = groups => Object.fromEntries(groups.people.flatMap(p => p.members.map(m => [m.face, p.id])));
const owner = (groups, key) => groups.people.find(p => p.members.some(m => m.key === hash(key)));
const topic = (groups, name) => groups.topics.find(p => p.id === 'moment-' + name);
const saved = (...selected) => ({ version: 2, selected });
const keys = person => Array.from(person.members, m => m.key).sort();

test('same person across distinct photos, best cover and one vote per image', () => {
  const a = photo('a'), b = photo('b', 0, { faces: [face(.07, 0, .95)] });
  const groups = groupMoments([a, b, { ...a }]);
  assert.equal(groups.people.length, 1);
  const [person] = groups.people;
  assert.equal(person.visible, true);
  assert.equal(person.count, 2);
  assert.equal(person.avatar, b.cover);
  assert.deepEqual(Array.from(person.filters), ['local_people']);
  assert.equal(groupMoments([a, a]).people[0].visible, false);
});

test('co-occurring people stay separate and a group-level hint cannot label either face', () => {
  const photos = ['one', 'two'].map(name => photo(name, null, { faces: pair(), people: ['person_A'] }));
  const groups = groupMoments(photos);
  assert.equal(groups.people.length, 2);
  for (const person of groups.people) assert.deepEqual(keys(person), photos.map(p => p.key).sort());
  const [a, b] = groups.people;
  assert.throws(() => editPeople(groups, emptyEdits(), { type: 'merge', who: a.id, other: b.id }), /不能合并/);
  // This distance requires a valid single-person hint to resolve the pair.
  const portrait = photo('portrait', .49, { people: ['person_A'] });
  assert.equal(groupMoments([...photos, portrait]).people.length, 3);
  assert.equal(groupMoments([portrait, photo('solo', 0, { people: ['person_A'] })]).people.length, 1);
  assert.equal(groupMoments([portrait, photo('different', 1.2, { people: ['person_A'] })]).people.length, 2);
});

test('a pet-only detection, tiny faces, empty features and poor quality cannot create a person', () => {
  const pets = photo('pet', 0, { categories: ['pets'] });
  const weak = photo('weak', null, { faces: [
    face(0, 0, .01), { ...face(0), print: [] }, { ...face(0), box: [.1, .1, .11, .11] },
  ] });
  assert.equal(groupMoments([pets, weak]).people.length, 0);
  assert.equal(groupMoments([photo('human-and-pet', 0, { categories: ['pets', 'people'] })]).people.length, 1);
});

test('hiding a companion cannot move a group-level identity hint onto the remaining face', () => {
  const photos = [photo('pair', null, { people: ['person_A'], faces: pair() }),
                  photo('solo', .49, { people: ['person_A'] })];
  const initial = groupMoments(photos);
  assert.equal(initial.people.length, 3);
  const companion = initial.people.find(p => p.members[0].box[0] > .5);
  const edits = editPeople(initial, emptyEdits(), {
    type: 'hide', who: companion.id, face: companion.members[0].face,
  });
  const updated = groupMoments(photos, edits, priorOf(initial));
  assert.equal(updated.people.length, 2);
  assert.notEqual(owner(updated, 'solo').id, owner(updated, 'pair').id);
});

test('manual relationship corrections survive regrouping, can be changed and cleared', () => {
  const photos = [photo('one'), photo('two'), photo('other', 1.5)];
  let edits = emptyEdits();
  const who = owner(groupMoments(photos), 'one').id;
  for (const value of ['family', 'friend', 'none', undefined]) {
    edits = editPeople(groupMoments(photos, edits), edits, { type: 'relation', who, value });
    const next = groupMoments([...photos].reverse(), edits);
    assert.equal(owner(next, 'one').confirmed, value);
    for (const relation of ['family', 'friend']) {
      const group = topic(next, relation);
      if (value === relation) {
        assert.equal(group.count, 2); assert.deepEqual(Array.from(group.filters), ['local_people']);
      } else assert.equal(group, undefined);
    }
  }
});

test('a merge redirects both saved IDs and clears incompatible explicit relationships', () => {
  const photos = [photo('a'), photo('a2'), photo('b', 1.5), photo('b2', 1.5)];
  const first = groupMoments(photos);
  const a = owner(first, 'a'), b = owner(first, 'b');
  const preferences = saved(a, b);
  let edits = editPeople(first, emptyEdits(), { type: 'relation', who: a.id, value: 'family' });
  edits = editPeople(first, edits, { type: 'relation', who: b.id, value: 'friend' });
  edits = editPeople(first, edits, { type: 'merge', who: a.id, other: b.id });
  const next = groupMoments(photos, edits, priorOf(first));
  assert.equal(next.people.length, 1);
  assert.equal(next.people[0].confirmed, undefined);
  assert.equal(resolveId(b.id, next.aliases), a.id);
  const resolved = resolveMoments(preferences, next);
  assert.equal(resolved.selected.length, 1);
  assert.equal(resolved.selected[0].count, 4);
  assert.equal(preferences.selected.length, 2);
});

test('chained merges preserve a single explicit correction and all earlier preference IDs', () => {
  const photos = [photo('a'), photo('b', 1.5), photo('c', 3)];
  let groups = groupMoments(photos);
  const [a, b, c] = ['a', 'b', 'c'].map(name => owner(groups, name));
  let edits = editPeople(groups, emptyEdits(), { type: 'relation', who: a.id, value: 'friend' });
  for (const [from, to] of [[a, b], [b, c]]) {
    edits = editPeople(groups, edits, { type: 'merge', who: to.id, other: from.id });
    groups = groupMoments(photos, edits, priorOf(groups));
  }
  const result = resolveMoments(saved(a, b, c), groups);
  assert.equal(result.selected.length, 1);
  assert.equal(result.selected[0].id, c.id);
  assert.equal(result.selected[0].confirmed, 'friend');
  assert.equal(topic(groups, 'friend').count, 3);
});

test('splitting the cover protects the original preference and hiding removes the observation', () => {
  const photos = [photo('a'), photo('b'), photo('c')];
  const first = groupMoments(photos), [old] = first.people;
  const removed = old.members[0];
  const split = editPeople(first, emptyEdits(), { type: 'split', who: old.id, face: removed.face });
  const next = groupMoments(photos, split, priorOf(first));
  const retained = resolveMoments(saved(old), next).selected[0];
  assert.equal(retained.id, old.id);
  assert.equal(retained.count, 2);
  assert.ok(!keys(retained).includes(removed.key));
  const separate = next.people.find(p => p.id !== old.id);
  assert.deepEqual(keys(separate), [removed.key]);
  const hide = editPeople(next, split, { type: 'hide', who: separate.id, face: removed.face });
  assert.equal(groupMoments(photos, hide, priorOf(next)).people.length, 1);
  assert.throws(() => editPeople(next, split, { type: 'hide', who: old.id, face: removed.face }));
});

test('a changed cover keeps the former ID, temporarily missing people remain saved and unrelated preferences pass through', () => {
  const first = groupMoments([photo('a'), photo('b')]);
  const [old] = first.people;
  const next = groupMoments([photo('a'), photo('b'), photo('new', 0, { faces: [face(0, 0, .99)] })],
    emptyEdits(), priorOf(first));
  const other = { id: 'cloud-food', kind: 'topic', label: 'food', count: 1, filters: ['food'] };
  const resolved = resolveMoments(saved(old, other), next);
  assert.equal(resolved.selected[0].id, old.id);
  assert.equal(resolved.selected[0].avatar, photo('new').cover);
  assert.equal(resolved.selected[1], other);
  assert.equal(resolveMoments(saved(old), groupMoments([])).selected[0].id, old.id);
});

test('after a recluster the saved ID follows maximum overlap, not the most new faces', () => {
  const before = groupMoments([photo('a'), photo('b'), photo('c')]);
  const after = groupMoments([photo('a'), photo('b', 1.5), photo('c', 1.5), photo('d'), photo('e'), photo('f')],
    emptyEdits(), priorOf(before));
  const retained = resolveMoments(saved(before.people[0]), after).selected[0];
  assert.deepEqual(keys(retained), [hash('b'), hash('c')].sort());
  assert.notEqual(owner(after, 'a').id, retained.id);
});

test('a sustained location baseline identifies a trip, not a single burst or home photos', () => {
  const home = [0, 7, 15].map(i => photo('home' + i, null, { lat: 31, lon: 121, taken: start + i * day }));
  const away = [0, 60].map(i => photo('away' + i, null, { lat: 34, lon: 118, taken: start + 21 * day + i * minute }));
  assert.equal(topic(groupMoments(away), 'trips'), undefined);
  assert.equal(topic(groupMoments([...home, away[0]]), 'trips'), undefined);
  const trip = topic(groupMoments([...home, ...away].reverse()), 'trips');
  assert.equal(trip.count, 2); assert.deepEqual(Array.from(trip.filters), ['travel']);
  assert.equal(trip.avatar, away[1].cover);
});

test('travel cues need time separation, gatherings need social context or explicit event cues', () => {
  const travel = [0, 45].map(i => photo('trip' + i, null, { flags: ['travel'], taken: start + i * minute }));
  assert.equal(topic(groupMoments(travel), 'trips').count, 2);
  assert.equal(topic(groupMoments([travel[0], { ...travel[1], taken: start + minute }]), 'trips'), undefined);
  const dinner = [0, 15].map(i => photo('dinner' + i, null, { categories: ['food', 'people'], faces: pair(), taken: start + i * minute }));
  assert.equal(topic(groupMoments(dinner), 'events').count, 2);
  assert.equal(topic(groupMoments([{ ...dinner[0], faces: [] }, dinner[1]]), 'events'), undefined);
  assert.equal(topic(groupMoments([photo('festival', null, { flags: ['celebrations'] })]), 'events').count, 1);
});

test('false human detections on pet photos cannot establish a gathering', () => {
  const pets = [0, 15].map(i => photo('pet' + i, null, {
    categories: ['pets', 'food'], faces: pair(), taken: start + i * minute,
  }));
  assert.equal(topic(groupMoments(pets), 'events'), undefined);
});

test('relationship suggestions require recurring evidence across separate days and never auto-confirm', () => {
  const dates = [0, 14, 28, 42, 56, 70, 84, 98];
  const daily = dates.map(i => photo('daily' + i, null, { taken: start + day * i, faces: pair() }));
  const friends = daily.slice(0, 3).map(p => ({ ...p, categories: ['people', 'food'] }));
  for (const [photos, expected] of [[daily, 'family'], [friends, 'friend']]) {
    const groups = groupMoments(photos);
    assert.equal(groups.people.length, 2);
    for (const person of groups.people) {
      assert.equal(person.suggestion, expected);
      assert.equal(person.confirmed, undefined);
    }
    assert.equal(topic(groups, expected), undefined);
  }
  const burst = friends.map((p, i) => ({ ...p, taken: start + i * minute }));
  for (const photos of [burst, friends.slice(0, 2), daily.map(p => ({ ...p, faces: [face(0)] }))]) {
    assert.ok(groupMoments(photos).people.every(p => !p.suggestion));
  }
});

test('rejected face observations cannot count as companions for relationship suggestions', () => {
  const meals = [0, 14, 28].map(i => photo('meal' + i, null, {
    categories: ['people', 'food'], faces: [face(0), face(1.5, 1, .01)], taken: start + i * day,
  }));
  const groups = groupMoments(meals);
  assert.equal(groups.people.length, 1);
  assert.equal(groups.people[0].suggestion, undefined);
});

test('a few domestic scenes do not establish friendship or family', () => {
  const photos = [0, 14, 28].map(i => photo('home' + i, null, {
    flags: ['home'], faces: pair(), taken: start + day * i,
  }));
  const groups = groupMoments(photos);
  assert.equal(groups.people.length, 2);
  assert.ok(groups.people.every(person => person.suggestion === undefined));
});

test('a manual correction overrides the automatic suggestion and shared photos are counted once', () => {
  const photos = [0, 14, 28].map(i => photo('meal' + i, null, {
    categories: ['food', 'people'], faces: pair(), taken: start + day * i,
  }));
  let groups = groupMoments(photos), edits = emptyEdits();
  for (const person of groups.people) {
    assert.equal(person.suggestion, 'friend');
    edits = editPeople(groups, edits, { type: 'relation', who: person.id, value: 'family' });
    groups = groupMoments(photos, edits, priorOf(groups));
  }
  assert.equal(topic(groups, 'friend'), undefined);
  assert.equal(topic(groups, 'family').count, 3);
  assert.ok(groups.people.every(person => person.confirmed === 'family'));
});

test('a multi-select merge validates everyone together and cannot merge co-occurring people indirectly', () => {
  const photos = [photo('one'), photo('two', 1.2), photo('three', 2.4)];
  const first = groupMoments(photos);
  const [a,b,c] = first.people;
  const merged = editPeople(first, emptyEdits(), { type: 'merge', who: a.id, other: b.id, additional: [c.id] });
  const next = groupMoments(photos, merged, priorOf(first));
  assert.equal(next.people.length, 1);
  assert.equal(next.people[0].count, 3);
  const blocked = groupMoments([photo('separate', 3), photo('together', null, {faces:pair()})]);
  const solo = owner(blocked,'separate');
  const pairIds = blocked.people.filter(p => p.id !== solo.id).map(p => p.id);
  assert.throws(() => editPeople(blocked, emptyEdits(), { type:'merge', who: solo.id,
    other: pairIds[0], additional: [pairIds[1]] }), /不能合并/);
});

test('borderline isolated views stay separate, but a second matching view supports a merge', () => {
  const a = photo('a', 0), b = photo('b', .38), b2 = photo('b2', .39);
  let groups = groupMoments([a,b]);
  assert.equal(groups.people.length, 2);
  assert.equal(groups.people[0].similar[0], groups.people[1].id);
  assert.equal(groupMoments([a,b,b2]).people.length, 1);
});

// Synthetic unit descriptors only. Angles specify cosine similarities precisely,
// without embedding any real person's face data in the test fixtures.
function sface(direction, quality = .8, side = 0, model = 'sface-v1') {
  const degrees = typeof direction === 'number' ? direction * Math.PI / 180 : 0;
  const axes = Array.isArray(direction) ? direction : [Math.cos(degrees), Math.sin(degrees)];
  const magnitude = Math.hypot(...axes);
  const vector = Array(128).fill(0);
  axes.forEach((value, i) => { vector[i] = value / magnitude; });
  return { ...face(0, side, quality), model, print: vector };
}
const portrait = (name, direction, quality, model) =>
  photo(name, null, { faces: [sface(direction, quality, 0, model)] });

test('SFace unifies three former two-photo identities across poses and coalesces their saved choices', () => {
  const names = ['front1', 'front2', 'turned1', 'turned2', 'side1', 'side2'];
  const old = groupMoments(names.map((name, i) => photo(name, Math.floor(i / 2) * 1.6)));
  assert.deepEqual(Array.from(old.people, p => p.count), [2, 2, 2]);
  const preferences = saved(...old.people);
  const poses = [0, 2, 56, 58, [.43, .36, .83], [.42, .37, .83]];
  const photos = names.map((name, i) => portrait(name, poses[i], .99 - .04 * i));
  const next = groupMoments([...photos].reverse(), emptyEdits(), priorOf(old));
  assert.equal(next.people.length, 1);
  const [person] = next.people;
  assert.deepEqual(keys(person), names.map(hash).sort());
  assert.equal(person.avatar, photos[0].cover);
  assert.equal(person.visible, true);
  for (const prev of old.people) assert.equal(resolveId(prev.id, next.aliases), person.id);
  const resolved = resolveMoments(preferences, next);
  assert.deepEqual(Array.from(resolved.selected, p => p.count), [6]);
  assert.deepEqual(Array.from(resolved.selected[0].filters), ['local_people']);
  assert.equal(preferences.selected.length, 3);
});

test('a second SFace view can corroborate a change in pose, but a single borderline pair cannot', () => {
  const front = portrait('front', 0, .97), turned = portrait('turn', 64, .92);
  const pair = groupMoments([front, turned]);
  assert.equal(pair.people.length, 2);
  assert.deepEqual(Array.from(pair.people[0].similar), [pair.people[1].id]);
  const supported = groupMoments([front, turned, portrait('another', 63, .81)]);
  assert.equal(supported.people.length, 1);
  assert.equal(supported.people[0].count, 3);
  const weak = groupMoments([front, turned, portrait('further', 75, .81)]);
  assert.equal(weak.people.length, 2);
  assert.deepEqual(keys(owner(weak, 'turn')), [hash('turn'), hash('further')].sort());
});

test('SFace does not join groups on one bridge pair without independent support on both sides', () => {
  const photos = [portrait('a', 0, .98), portrait('b', 64, .97),
    portrait('b2', 75, .90), portrait('a2', -11, .89)];
  const groups = groupMoments(photos);
  assert.equal(groups.people.length, 2);
  for (const name of ['a', 'b']) {
    assert.deepEqual(keys(owner(groups, name)), [hash(name), hash(name + '2')].sort());
  }
});

test('SFace same-frame exclusion survives subsequent matches and forbids a manual merge', () => {
  const shots = [portrait('a', 0, .99), portrait('b', 64, .95),
    photo('together', null, { faces: [sface(0, .91), sface(64, .9, 1)], people: ['person_hint'] }),
    portrait('a2', 1, .7), portrait('b2', 63, .69)];
  const groups = groupMoments(shots);
  assert.equal(groups.people.length, 2);
  const a = owner(groups, 'a'), b = owner(groups, 'b');
  assert.notEqual(a.id, b.id);
  for (const [who, name] of [[a, 'a'], [b, 'b']]) {
    assert.deepEqual(keys(who), [hash(name), hash(name + '2'), hash('together')].sort());
  }
  assert.throws(() => editPeople(groups, emptyEdits(), { type: 'merge', who: a.id, other: b.id }));
});

test('identical numeric coordinates from SFace, Vision and unversioned vectors never match across models', () => {
  const rows = ['sface-v1', 'vision', undefined].flatMap((model, i) => [1, 2].map(j => {
    const p = portrait('model' + i + '-' + j, 0, .98 - i * .1 - j * .01, model);
    if (model === undefined) delete p.faces[0].model;
    return { ...p, people: ['person_common_hint'] };
  }));
  const groups = groupMoments(rows);
  assert.equal(groups.people.length, 3);
  for (let i = 0; i < 3; i++) {
    const names = [1, 2].map(j => 'model' + i + '-' + j);
    const person = owner(groups, names[0]);
    assert.deepEqual(keys(person), names.map(hash).sort());
    assert.equal(person.similar.length, 0);
  }
});

test('SFace cannot undo a manual split or resurrect a hidden face on the next scan', () => {
  const photos = [portrait('cover', 0, .98), portrait('keep', 1, .93),
    portrait('keep2', 2, .9), portrait('hidden', 3, .85)];
  const first = groupMoments(photos);
  const [person] = first.people;
  const member = name => person.members.find(m => m.key === hash(name)).face;
  let edits = editPeople(first, emptyEdits(), { type: 'split', who: person.id, face: member('cover') });
  const separate = groupMoments(photos, edits, priorOf(first));
  const splitId = owner(separate, 'cover').id;
  assert.notEqual(splitId, person.id);
  edits = editPeople(separate, edits, { type: 'hide', who: person.id, face: member('hidden') });
  const rescan = groupMoments([...photos, portrait('new', 4, .99)], edits, priorOf(separate));
  assert.equal(rescan.people.length, 2);
  assert.equal(owner(rescan, 'cover').id, splitId);
  assert.equal(owner(rescan, 'keep').id, person.id);
  assert.equal(owner(rescan, 'keep2').id, person.id);
  assert.equal(owner(rescan, 'hidden'), undefined);
  assert.equal(rescan.people.reduce((n, p) => n + p.count, 0), 4);
  assert.equal(resolveMoments(saved(person), rescan).selected[0].id, person.id);
});

test('a disputed SFace view stays unassigned when both independent galleries are equally close', () => {
  const a = [portrait('a', 0, .98), portrait('a2', 1, .97)];
  const b = [portrait('b', 90, .94), portrait('b2', 89, .93)];
  const ambiguous = portrait('unsure', [.44, .44, .78], .8);
  for (const gallery of [a, b]) assert.equal(groupMoments([...gallery, ambiguous]).people.length, 1);
  const groups = groupMoments([...a, ...b, ambiguous]);
  assert.equal(groups.people.length, 3);
  const third = owner(groups, 'unsure');
  assert.equal(third.visible, false);
  assert.equal(third.count, 1);
  assert.deepEqual(Array.from(third.similar).sort(), [owner(groups, 'a').id, owner(groups, 'b').id].sort());
  assert.deepEqual(Array.from(groups.people.filter(p => p.visible), p => p.count), [2, 2]);
});

test('a user-confirmed SFace identity keeps its relationship and prior aliases after a cover change', () => {
  const names = ['u1', 'u2', 'v1', 'v2', 'w1', 'w2'];
  const previous = groupMoments(names.map((name, i) => photo(name, Math.floor(i / 2) * 1.6)));
  const chosen = owner(previous, 'v1');
  const edits = editPeople(previous, emptyEdits(), { type: 'relation', who: chosen.id, value: 'friend' });
  const portraits = names.map((name, i) => portrait(name, i * 9, .97 - .03 * i));
  const combined = groupMoments(portraits, edits, priorOf(previous));
  assert.equal(combined.people.length, 1);
  assert.equal(combined.people[0].id, chosen.id);
  const fresh = portrait('updated-cover', 18, .99);
  const revised = groupMoments([fresh, ...portraits.slice(1)], { ...edits, aliases: combined.aliases }, priorOf(combined));
  const restored = resolveMoments(saved(...previous.people), revised);
  assert.equal(restored.selected.length, 1);
  assert.equal(restored.selected[0].id, chosen.id);
  assert.equal(restored.selected[0].avatar, fresh.cover);
  assert.equal(restored.selected[0].confirmed, 'friend');
  assert.equal(topic(revised, 'friend').count, 6);
});

test('SFace must not link incompatible endpoints through a chain of individually plausible pairs', () => {
  // Neighboring pairs have ~0.44 cosine similarity, but the endpoints have
  // negative similarity. A different cover order must not bridge that gap.
  for (const order of [[0, 1, 64, 65, 128, 129], [0, 64, 128, 1, 65, 129]]) {
    const photos = order.map((angle, i) => portrait('pose' + angle, angle, .99 - .02 * i));
    const groups = groupMoments(photos);
    for (const first of [0, 1]) for (const last of [128, 129]) {
      assert.notEqual(owner(groups, 'pose' + first).id, owner(groups, 'pose' + last).id,
        'unexpected transitive match for order ' + order.join(', '));
    }
  }
});

test('a portrait processed first can match later poses outside the initial high-quality gallery', () => {
  const early = portrait('early', 78, .99);
  const higherQuality = Array.from({length: 7}, (_, i) => portrait('front-' + i, 0, .97 - i * .01));
  const last = [portrait('pose-1', 32, .75), portrait('pose-2', 33, .73)];
  const partial = groupMoments([early, ...higherQuality]);
  assert.equal(partial.people.length, 2);
  const all = groupMoments([early, ...higherQuality, ...last], emptyEdits(), priorOf(partial));
  assert.equal(all.people.length, 1);
  assert.equal(all.people[0].count, 10);
  assert.equal(all.people[0].id, partial.people[0].id);
});
