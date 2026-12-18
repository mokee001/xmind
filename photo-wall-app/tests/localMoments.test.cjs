const { test } = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const fs = require('node:fs');
const vm = require('node:vm');
const ts = require('typescript');

const compiled = new Map();
function load(path, deps, fetch) {
  if (!compiled.has(path)) compiled.set(path, ts.transpileModule(fs.readFileSync(path, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
  }).outputText);
  const box = { exports: {}, require(name) { assert.ok(name in deps, name); return deps[name]; },
    URL, Date, Error, AbortController, setTimeout: (...args) => setTimeout(...args).unref(), clearTimeout, fetch };
  vm.runInNewContext(compiled.get(path), box, { filename: path });
  return box.exports;
}
const digest = text => createHash('sha256').update(text).digest('hex');
const phone = '1001', client = 'photos-install-fixture-0001';
const account = { apiBase: 'https://example.invalid', accountToken: 'fixture-token', deviceId: 'device' };
function photo(i, version = 1720000000000 + i, sha = digest('photo-' + i)) {
  return { key: digest('asset-' + i), sha, taken: 1710000000000 + i, version, categories: ['people'],
    people: [], cover: '/api/selection/thumb/owner-all/' + sha };
}

// Run the actual JS native bridge, storage namespace, parser, grouping and publisher.
// Replace only OS services, network transport and the unrelated upload worker.
function fixture(count = 3) {
  const files = new Map(), secure = new Map([['echo.album-source-install-v1', client]]);
  const photos = Array.from({ length: count }, (_, i) => photo(i));
  const visible = new Map(photos.map(p => [p.key, p.version]));
  const h = { files, photos, secure, visible, checks: [], reviews: [], requests: [], controller: new AbortController(),
    catalog: { version: 1, photos }, permission: { granted: true }, nativeRequests: [] };
  const native = {
    momentStateDirectoryAsync: async () => 'file:///state/',
    async visibleMomentKeysAsync(keys) {
      h.checks.push(Array.from(keys));
      return Array.from(keys).filter(key => visible.has(key)).map(key => ({ key, version: visible.get(key) }));
    },
    async reviewMomentKeysAsync(keys) {
      h.reviews.push(Array.from(keys));
      assert.ok(keys.length <= 12);
      const rows = Array.from(keys, key => ({ key, version: visible.get(key), taken: 0,
        lat: 30.123, lon: 120.456, flags: [], faces: [{ box: [.1, .2, .4, .5], quality: .9, print: [.8123, .1123] }] }));
      return h.onReview ? h.onReview(rows) : rows;
    },
    addListener: () => ({ remove() {} }),
    async generateFivePetTrialAsync(base, token, payload) {
      h.nativeRequests.push(JSON.parse(payload));
      return { wallId: 'native', imagePath: '/output/native.jpg', templateId: 'pets.five_pet_collage' };
    },
  };
  async function fetch(url, options) {
    const path = new URL(url).pathname;
    const body = options.body && JSON.parse(options.body);
    h.requests.push({ path, body, headers: options.headers });
    let data;
    if (path === '/api/selection/content') {
      data = { people: [], peopleAvailable: false, albums: [], categories: [],
        ...(body.sourceClientId === client ? { deviceCatalog: h.catalog } : {}) };
    } else if (path === '/api/templates') {
      data = { templates: [{ id: 'template_1', qualified: true, height: 2, width: 1 }] };
    } else if (path === '/api/selection/readiness') {
      data = { ready: true, contract: 'unified-recollections-v1', matchingVersion: 'photo-fit-v1',
        template: 'template_1', renderer: 'cloud', ...h.readiness };
    } else if (path === '/api/generate') {
      data = { wall_id: 'wall', image_url: '/output/wall.jpg' };
    } else if (path === '/api/selection/pet-trial/photos') {
      data = { photos: [{ id: 'pet' }] };
    } else throw new Error('Unexpected path ' + path);
    return { ok: true, status: 200, text: async () => JSON.stringify(data) };
  }
  const deps = {
    'react-native': { Platform: { OS: 'ios' } },
    'expo-modules-core': { requireOptionalNativeModule(name) { assert.equal(name, 'LocalPhotoCuration'); return native; } },
    'expo-media-library': { getPermissionsAsync: async () => h.permission },
    'expo-file-system/legacy': {
      documentDirectory: 'documents/', cacheDirectory: 'cache/', makeDirectoryAsync: async () => {},
      getInfoAsync: async file => ({ exists: files.has(file) }),
      readAsStringAsync: async file => files.get(file),
      writeAsStringAsync: async (file, contents) => files.set(file, contents),
      moveAsync: async ({ from, to }) => { files.set(to, files.get(from)); files.delete(from); },
      deleteAsync: async file => files.delete(file),
    },
    'expo-secure-store': {
      getItemAsync: async key => secure.get(key) ?? null,
      setItemAsync: async (key, text) => secure.set(key, text),
      deleteItemAsync: async key => secure.delete(key),
    },
    './syncRecognizedAlbum': { syncRecognizedAlbum: async () => { h.onSync?.(); return true; } },
    './displayFlow': {}, '../device/provisioningSession': {}, './firstDisplayPreparation': { cancelFirstDisplayPreparation() {} },
  };
  h.restart = () => {
    deps['local-photo-curation'] = load('modules/local-photo-curation/index.js', deps, fetch);
    for (const name of ['displayApi', 'displayStorage', 'momentGroups', 'photoPreferences', 'recognizedContent',
      'localMoments', 'albumPublish', 'petPreparation']) {
      h[name] = deps['./' + name] = load('src/display/' + name + '.ts', deps, fetch);
    }
  };
  h.restart();
  h.content = (user = account) => h.localMoments.preferenceContent(user, h.controller.signal);
  h.index = async (options = {}, user = account, number = phone) =>
    h.localMoments.indexMoments(number, user, (await h.content(user)).catalog, h.controller.signal, options);
  h.publish = (preferences, selection = {}) => h.albumPublish.prepareAlbumWall(account, h.controller.signal,
    () => {}, undefined, preferences, phone, false, undefined, selection);
  h.savePerson = async () => {
    const { groups } = await h.index();
    const selected = groups.people.filter(p => p.visible);
    assert.equal(selected.length, 1);
    await h.photoPreferences.savePhotoPreferences(phone, { version: 2, selected }, account);
    return h.photoPreferences.loadPhotoPreferences(phone, account);
  };
  return h;
}

test('request binds the installation to its authenticated account and rejects untrusted catalog rows', async () => {
  const h = fixture(1), p = h.photos[0];
  p.people = ['person_abc', 'person_local_' + p.key, 1, 'not-a-person'];
  h.photos.push({ ...photo(1), cover: 'https://foreign.invalid' + photo(1).cover },
    { ...photo(2), cover: photo(3).cover }, { ...photo(4), key: 'bad' }, { ...photo(5), version: null }, null);
  const result = await h.content();
  assert.equal(h.requests[0].headers['X-Account-Token'], account.accountToken);
  assert.deepEqual(h.requests[0].body, { sources: ['all'], sourceClientId: client });
  assert.equal(result.catalog.length, 1);
  assert.equal(result.catalog[0].cover, account.apiBase + p.cover);
  assert.deepEqual(Array.from(result.catalog[0].people), ['person_abc']);
  h.catalog.version = 2;
  assert.equal((await h.content()).catalog, undefined);
});

test('a cold restart reuses local scans but calls the native visibility check even on cache hits', async () => {
  const h = fixture();
  await h.index();
  const previousChecks = h.checks.length;
  h.restart();
  assert.equal((await h.index()).groups.people[0].count, 3);
  assert.equal(h.reviews.length, 1);
  assert.ok(h.checks.length > previousChecks);
  assert.deepEqual(h.checks.at(-1).slice().sort(), h.photos.map(p => p.key).sort());
  assert.ok([...h.files].some(([path, value]) => path.startsWith('cache/') && value.includes('"print"')));
  for (const [path, data] of h.files) {
    assert.ok(!path.endsWith('.next'));
    if (!path.startsWith('cache/')) assert.doesNotMatch(data, /"print"|"lat"|"lon"|"box"/);
  }
});

test('an old visual cache is rebuilt in batches without losing corrections or publishing face descriptors', async () => {
  const h = fixture(16);
  const { groups } = await h.index({ batches: 2 });
  const who = groups.people[0].id;
  await h.index({ batches: 0, edit: { type: 'relation', who, value: 'friend' } });
  const file = [...h.files.keys()].find(path => path.startsWith('cache/'));
  const state = [...h.files.keys()].find(path => path.startsWith('file:///state/'));
  const original = h.files.get(state);
  const old = JSON.parse(h.files.get(file));
  h.files.set(file, JSON.stringify({ ...old, revision: 2 }));
  h.restart();
  h.onReview = rows => rows.map(row => ({ ...row, faces: row.faces.map(f => ({
    ...f, model: 'sface-v1', print: [1, ...Array(127).fill(0)],
  })) }));
  const first = await h.index();
  assert.equal(first.more, true);
  assert.equal(h.files.get(state), original);
  assert.equal(first.groups.people[0].confirmed, 'friend');
  h.restart();
  const last = await h.index();
  assert.equal(last.more, false);
  assert.equal(last.groups.people.length, 1);
  assert.equal(last.groups.people[0].count, 16);
  assert.equal(last.groups.people[0].id, who);
  assert.equal(last.groups.people[0].confirmed, 'friend');
  assert.equal(h.reviews.length, 4);
  assert.equal(JSON.parse(h.files.get(file)).revision, 3);
  assert.doesNotMatch(JSON.stringify([h.requests, h.files.get(state), last.groups]), /"print"|"sface-v1"/);
});

test('limited access evicts revoked entries, respects current cloud scope, and restores explicit corrections', async () => {
  const h = fixture();
  const { groups } = await h.index(), who = groups.people[0].id;
  await h.index({ batches: 0, edit: { type: 'relation', who, value: 'family' } });
  const removed = h.photos[0];
  h.visible.delete(removed.key);
  h.catalog = { version: 1, photos: h.photos.slice(0, 2) };
  const restricted = await h.index();
  assert.equal(restricted.groups.people[0].count, 1);
  assert.equal(restricted.groups.people[0].members[0].key, h.photos[1].key);
  const cache = [...h.files].find(([path]) => path.startsWith('cache/'));
  assert.deepEqual(Object.keys(JSON.parse(cache[1]).scans), [h.photos[1].key]);
  h.visible.clear();
  assert.equal((await h.index()).groups.people.length, 0);
  h.visible.set(removed.key, removed.version);
  const restored = (await h.index()).groups.people[0];
  assert.equal(restored.confirmed, 'family');
  assert.equal(restored.id, who);
});

test('a local edit blocks stale cloud metadata, then current version and changed bytes trigger fresh scans', async () => {
  const h = fixture(2), previous = h.photos[0];
  await h.index();
  h.visible.set(previous.key, previous.version + 5);
  assert.equal((await h.index()).groups.people[0].count, 1);
  assert.equal(h.reviews.length, 1);
  h.photos[0] = photo(0, previous.version + 5);
  assert.equal((await h.index()).groups.people[0].count, 2);
  h.photos[0] = photo(0, previous.version + 5, digest('different-bytes'));
  await h.index();
  assert.deepEqual(h.reviews.slice(1), [[previous.key], [previous.key]]);
});

test('cross-account, token and server changes never inherit cached faces or manual relationships', async () => {
  const h = fixture();
  const who = (await h.index()).groups.people[0].id;
  await h.index({ batches: 0, edit: { type: 'relation', who, value: 'friend' } });
  for (const [user, number] of [[account, '1002'], [{ ...account, accountToken: 'other' }, phone],
    [{ ...account, accountToken: 'other', apiBase: 'https://other.invalid' }, phone]]) {
    const n = h.reviews.length;
    const { groups } = await h.index({}, user, number);
    assert.equal(h.reviews.length, n + 1);
    assert.equal(groups.people[0].confirmed, undefined);
  }
});

test('an explicit account reset cannot revive manual relationships from the in-memory cache', async () => {
  const h = fixture();
  const who = (await h.index()).groups.people[0].id;
  await h.index({ batches: 0, edit: { type: 'relation', who, value: 'family' } });
  await h.displayStorage.applyAccountReset(phone, 'reset_epoch_fixture_0001');
  assert.equal((await h.index()).groups.people[0].confirmed, undefined);
});

test('clearing access removes temporary and committed scans but keeps corrections in private state', async () => {
  const h = fixture();
  const who = (await h.index()).groups.people[0].id;
  await h.index({ batches: 0, edit: { type: 'relation', who, value: 'friend' } });
  const path = [...h.files.keys()].find(key => key.startsWith('cache/'));
  h.files.set(path + '.next', h.files.get(path));
  await h.localMoments.clearMomentCache(phone, account);
  assert.ok(!h.files.has(path) && !h.files.has(path + '.next'));
  assert.ok([...h.files.keys()].some(key => key.startsWith('file:///state/')));
  assert.equal((await h.index()).groups.people[0].confirmed, 'friend');
  assert.equal(h.reviews.length, 2);
});

test('after cache eviction, previously confirmed people get scanned before newly arrived portraits', async () => {
  const h = fixture(32);
  const older = h.photos.slice(0, 2);
  h.catalog.photos = older;
  const stored = await h.savePerson();
  await h.index({ batches: 0, edit: { type: 'relation', who: stored.selected[0].id, value: 'family' } });
  await h.localMoments.clearMomentCache(phone, account);
  h.catalog.photos = h.photos;
  const oldKeys = older.map(p => p.key);
  h.onReview = rows => rows.map(row => oldKeys.includes(row.key) ? row :
    { ...row, faces: [{ ...row.faces[0], print: [0, 1] }] });
  const result = await h.index({ batches: 2 });
  assert.deepEqual(h.reviews[1].slice(0, 2).sort(), oldKeys.sort());
  assert.deepEqual(Array.from(result.groups.people.find(p => p.id === stored.selected[0].id).members, m => m.key).sort(), oldKeys);
});

test('concurrent scans serialize, keep the twelve-photo limit and continue on the next batch', async () => {
  const h = fixture(26);
  const [first, second] = await Promise.all([h.index(), h.index()]);
  assert.ok(first.more && second.more);
  assert.equal((await h.index()).more, false);
  assert.deepEqual(h.reviews.map(keys => keys.length), [12, 12, 2]);
  assert.equal(new Set(h.reviews.flat()).size, 26);
});

test('cancellation while Vision is running never commits the interrupted scan', async () => {
  const h = fixture();
  h.onReview = rows => { h.controller.abort(); return rows; };
  await assert.rejects(h.index());
  assert.equal(h.files.size, 0);
  h.controller = new AbortController();
  h.onReview = undefined;
  assert.equal((await h.index()).groups.people[0].count, 3);
  assert.equal(h.reviews.length, 2);
});

test('permission lost during a new scan also invalidates previously cached photos', async () => {
  const h = fixture();
  h.catalog = { version: 1, photos: h.photos.slice(0, 2) };
  await h.index();
  h.catalog.photos = h.photos;
  h.onReview = () => { h.visible.clear(); return []; };
  const result = await h.index();
  assert.equal(result.groups.people.length, 0);
});

test('person preference is a soft topic for ordinary, five-pet and pet-pool requests, never a membership filter', async () => {
  const h = fixture(4);
  const stored = await h.savePerson();
  assert.doesNotMatch(JSON.stringify(stored), /members|avatar|person_local_|"print"|"box"/);
  h.restart();
  const requests = h.requests.length, checks = h.checks.length;
  assert.equal((await h.publish(stored)).wallId, 'wall');
  h.readiness = { template: 'pets.five_pet_collage', renderer: 'native-five-pet', match: { petCount: 5 } };
  assert.equal((await h.publish(stored, { requireFivePet: true })).wallId, 'native');
  await h.petPreparation.preparePetPool(phone, account, h.controller.signal, () => {}, stored);
  assert.equal(h.checks.length, checks);
  assert.ok(!h.requests.slice(requests).some(r => r.path === '/api/selection/content'));
  const bodies = h.requests.filter(r => ['/api/selection/readiness', '/api/generate'].includes(r.path)).map(r => r.body);
  const petPool = h.requests.find(r => r.path.endsWith('pet-trial/photos'));
  bodies.push(...h.nativeRequests, JSON.parse(petPool.headers['X-Echo-Selection']));
  for (const body of bodies) {
    assert.deepEqual(body.filters, ['local_people']);
    assert.deepEqual(body.selection_sources || body.sources, ['all']);
    assert.deepEqual(body.exclude_filters, []);
    assert.doesNotMatch(JSON.stringify(body), /moment-|person_|members|confirmed|suggestion|avatar|"faces"|"print"|"box"|"lat"|"lon"/);
  }
});

test('relationships, trips and events use only existing broad hints, even for stale local or legacy IDs', async () => {
  const h = fixture();
  const who = (await h.index()).groups.people[0].id;
  const result = await h.index({ batches: 0, edit: { type: 'relation', who, value: 'family' } });
  const family = result.groups.topics.find(topic => topic.id === 'moment-family');
  const selected = [family, {...family, id:'moment-trips'}, {...family, id:'moment-events'},
    {...family, id:'legacy', kind:'person', filters:['person_abc']},
    {...family, id:'old-topic', filters:['collection_trip','person_abc','moment_secret','local_food']}];
  await h.photoPreferences.savePhotoPreferences(phone, { version: 2, selected }, account);
  await h.index({batches: 0, edit: {type:'relation', who, value:'friend'}});
  h.restart();
  assert.equal((await h.publish(await h.photoPreferences.loadPhotoPreferences(phone, account))).wallId, 'wall');
  for (const r of h.requests.filter(r => ['/api/selection/readiness', '/api/generate'].includes(r.path))) {
    assert.deepEqual(r.body.filters, ['local_people','travel','group','local_food']);
    assert.doesNotMatch(JSON.stringify(r.body), /family|friend|家人|朋友|person_|moment[-_]|collection_/);
  }
});

test('unavailable classification cannot block an otherwise approved Drop or change template eligibility', async () => {
  const h = fixture(), stored = await h.savePerson();
  h.catalog = undefined;
  h.visible.clear();
  h.onReview = () => { throw Error('should never classify on the generation path'); };
  assert.equal((await h.publish(stored)).wallId, 'wall');
  assert.ok(h.requests.some(r => r.path === '/api/generate'));
});

test('loss of actual Photos authorization still blocks generation regardless of preference', async () => {
  const h = fixture(), stored = await h.savePerson();
  h.permission = { granted: false, accessPrivileges: 'none' };
  await assert.rejects(h.publish(stored), /权限/);
  assert.ok(!h.requests.some(r => r.path === '/api/generate' || r.path === '/api/selection/readiness'));
});
