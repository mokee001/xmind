const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const ts = require('typescript');

const localSourceReleases = {go_model_1: '1.0.2', petplanet_model_1: '1.2.0', traveljournal_model_1: '1.0.0',
  calendar_model_1: '1.0.0', dailylife_model_1: '0.5.15'};
const modes = {colorwalk_model_1: 'color', cool_model_1: 'abstract',
  colorwalk_model_2: 'colorwalk_model_2', sticker_model_1: 'sticker_model_1', petshare_model_1: 'petshare_model_1',
  christmas_model_1: 'christmas_model_1', ...Object.fromEntries(Object.keys(localSourceReleases).map(id => [id, id]))};
const ids = Object.keys(modes);
const modeModule = { exports: {} };
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/dailyTemplateModes.ts', 'utf8'),
  {compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020}}).outputText, modeModule);
const catalog = { contract: 'daily-template-v1', templates: ids.map(id => ({id, qualified: true, version: localSourceReleases[id]})) };
function fixture(response = catalog, wrongId = false, sync = async () => true, loadProfile = async () => null, version = '18.0',
  readClient = async () => 'photos-test-install') {
  const calls = [], requests = [];
  let clientReads = 0, generationError;
  const dependencies = {
    'react-native': {Platform: {OS: 'ios', Version: version}},
    './dailyTemplateModes': modeModule.exports,
    './displayStorage': { albumSourceClientId: () => { clientReads++; return readClient(); } },
    '../home/profileStorage': { loadProfile },
    'local-photo-curation': { generateDailyTemplate: async (_base, _token, _report, body) => {
      calls.push(body);
      if (generationError) throw generationError;
      return { wallId: 'wall', imagePath: '/output/image.png', templateId: wrongId ? 'template_1' : body.daily_template,
        title: body.daily_template === 'go_model_1' ? 'gogo' : body.daily_template === 'petplanet_model_1' ? '宠物星球' : '原有主题名' };
    } },
    './displayApi': {
      api: async (_base, path) => {
        requests.push(path);
        assert.equal(path, '/api/selection/daily-template/catalog');
        if (response instanceof Error) throw response;
        return response;
      },
      headers: () => ({}), imageUrl: (_, uri) => uri,
    },
    './photoPreferences': { preferredAlbumIds: () => [], preferredCollectionIds: () => [],
      preferenceFilters: () => ({}), preferenceSources: () => ['all'] },
    './recognizedContent': { selectionContract: 'test' },
    './syncRecognizedAlbum': { syncRecognizedAlbum: async () => { calls.push('sync'); return sync(); } },
  };
  const box = { exports: {}, require: name => dependencies[name], Error };
  vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/dailyTemplate.ts', 'utf8'),
    { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 } }).outputText, box);
  const binding = {apiBase: 'https://test', deviceId: 'device'};
  const controller = new AbortController();
  const signal = controller.signal;
  return { calls, requests, get clientReads() { return clientReads; }, available: id => box.exports.dailyTemplateAvailable(binding, signal, id),
    cancel: () => controller.abort(),
    failGeneration: error => { generationError = error; },
    drop: id => box.exports.prepareDailyTemplate(binding, signal, () => {}, 'user', {}, id, 'task', 1234,
      () => calls.push('generating')) };
}
for (const id of ids) {
  test(id + ' keeps its identity through selection and publication', async () => {
    const f = fixture();
    assert.equal(await f.available(id), true);
    const result = await f.drop(id);
    assert.equal(f.calls.length, 3);
    assert.deepEqual(f.calls.slice(0, 2), ['sync', 'generating']);
    assert.equal(f.calls[2].daily_template, id);
    const usesLocalSource = Object.hasOwn(localSourceReleases, id);
    assert.equal(f.clientReads, usesLocalSource ? 1 : 0);
    assert.equal(Object.hasOwn(f.calls[2], 'album_source_client'), usesLocalSource);
    if (usesLocalSource) {
      assert.equal(f.calls[2].album_source_client, 'photos-test-install');
      assert.deepEqual(Object.keys(f.calls[2]).sort(), ['album_source_client', 'daily_template', 'deadlineAt',
        'device_id', 'exclude_filters', 'selection_contract', 'selection_sources', 'task_id', 'template']);
    }
    assert.ok(!JSON.stringify(result).includes('photos-test-install'));
    assert.equal(Object.hasOwn(f.calls[2], 'christmasNickname'), id === 'christmas_model_1');
    assert.equal(f.calls[2].color_scan_complete, id === "colorwalk_model_2" ? true : undefined);
    assert.equal(f.calls[2].task_id, 'task');
    assert.equal(f.calls[2].device_id, 'device');
    assert.equal(f.calls[2].deadlineAt, 1234);
    assert.equal(result.templateId, id);
    assert.equal(result.title, id === 'go_model_1' ? '超赞' : id === 'petplanet_model_1' ? '宠物星球' : '原有主题名');
  });
  test(id + ' rejects missing and unqualified entries before photo access', async () => {
    for (const response of [
      Object.assign(new Error('missing'), {status: 404}), {},
      {...catalog, templates: catalog.templates.filter(item => item.id !== id)},
      {...catalog, templates: [{id, qualified: false}]}, {...catalog, templates: [{id}]},
      {...catalog, templates: [{id, qualified: true, available: false}]},
    ]) {
      const f = fixture(response);
      assert.equal(await f.available(id), false);
      await assert.rejects(f.drop(id));
      assert.equal(f.clientReads, 0);
      assert.deepEqual(f.calls, []);
    }
  });
  test(id + ' blocks a mismatched result and preserves connection errors', async () => {
    await assert.rejects(fixture(catalog, true).drop(id), /模板任务不匹配/);
    await assert.rejects(fixture(new Error('offline')).available(id), /offline/);
  });
  test(id + ' cancellation during catalog lookup never opens Photos or starts generation', async () => {
    const f = fixture();
    const drop = f.drop(id);
    f.cancel();
    await assert.rejects(drop, /已暂停/);
    assert.deepEqual(f.calls, []);
  });
}

test('local-source themes never generate without the installation ID or after cancellation while reading it', async () => {
  for (const id of Object.keys(localSourceReleases)) {
    const failed = fixture(catalog, false, undefined, undefined, '18.0', async () => { throw new Error('storage unavailable'); });
    await assert.rejects(failed.drop(id), /storage unavailable/);
    assert.deepEqual(failed.calls, ['sync']);
    const stopped = fixture(catalog, false, undefined, undefined, '18.0', async () => { stopped.cancel(); return 'client'; });
    await assert.rejects(stopped.drop(id), /已暂停/);
    assert.deepEqual(stopped.calls, ['sync']);
  }
});

test('local-source modes round-trip without category aliases and use the 30 minute generation budget', () => {
  for (const id of Object.keys(localSourceReleases)) {
    assert.equal(modeModule.exports.dailyModeForTemplate(id), id);
    assert.equal(modeModule.exports.dailyTemplateForMode(id), id);
    assert.equal(modeModule.exports.generationBudgetMs(id), 30 * 60 * 1000);
  }
});

test('an older catalog cannot substitute Christmas or an existing abstract theme for a new Drop', async () => {
  const older = {...catalog, templates: catalog.templates.filter(item => !(item.id in localSourceReleases))};
  const f = fixture(older);
  assert.equal(await f.available('christmas_model_1'), true);
  assert.equal(await f.available('cool_model_1'), true);
  assert.equal(await f.available('sticker_model_1'), true);
  for (const id of Object.keys(localSourceReleases)) {
    assert.equal(await f.available(id), false);
    await assert.rejects(f.drop(id), /此日常模板暂不可用/);
  }
  assert.deepEqual(f.calls, []);
});

test('Christmas reads only the current profile for native rendering, even with zero photos', async () => {
  const id = 'christmas_model_1';
  const live = {contract: catalog.contract, templates: [{id, version: '1.0.0', qualified: true}]};
  const reads = [];
  let nickname = '  Sample 🎄  ';
  const f = fixture(live, false, async () => true, async user => {
    reads.push(user);
    return { nickname, avatar: 'private-avatar' };
  });
  const wall = await f.drop(id);
  const request = f.calls.at(-1);
  assert.equal(request.christmasNickname, 'Sample 🎄');
  assert.equal(request.daily_template, id);
  assert.equal(request.minPhotos, undefined);
  assert.equal(request.requireFivePet, undefined);
  assert.equal(JSON.stringify(request).includes('private-avatar'), false);
  assert.equal(JSON.stringify(wall).includes('Sample'), false);
  nickname = 'Second';
  await f.drop(id);
  assert.equal(f.calls.at(-1).christmasNickname, 'Second');
  assert.deepEqual(reads, ['user','user']);
  for (const load of [async () => null, async () => ({ nickname: '   ' }), async () => { throw Error('locked'); }]) {
    const empty = fixture(live, false, undefined, load);
    await empty.drop(id);
    assert.equal(empty.calls.at(-1).christmasNickname, '');
  }
  const other = fixture(catalog, false, undefined, async () => { reads.push('unexpected'); });
  for (const otherId of ids.filter(item => item !== id)) await other.drop(otherId);
  assert.deepEqual(reads, ['user','user']);
});

test('cancelled Christmas profile lookup and failed sync never start the native renderer', async () => {
  const id = 'christmas_model_1';
  const f = fixture(catalog, false, undefined, async () => { f.cancel(); return {nickname:'sample'}; });
  await assert.rejects(f.drop(id), /已暂停/);
  assert.deepEqual(f.calls, ['sync']);
  const failed = fixture(catalog, false, async () => { throw Error('sync failed'); });
  await assert.rejects(failed.drop(id), /sync failed/);
  assert.deepEqual(failed.calls, ['sync']);
});

test('Color grid distinguishes pending sync from a completed scan and stops on failed sync', async () => {
  const pending = fixture(catalog, false, async () => false);
  await pending.drop('colorwalk_model_2');
  assert.equal(pending.calls[2].color_scan_complete, false);
  const failed = fixture(catalog, false, async () => { throw new Error('sync failed'); });
  await assert.rejects(failed.drop('colorwalk_model_2'), /sync failed/);
  assert.deepEqual(failed.calls, ['sync']);
});

for (const id of ['go_model_1', 'petplanet_model_1']) test(id + ' propagates sync, missing-original and analysis failures without substituting a decoration-only result', async () => {
  const failed = fixture(catalog, false, async () => { throw new Error('sync failed'); });
  await assert.rejects(failed.drop(id), /sync failed/);
  assert.deepEqual(failed.calls, ['sync']);
  assert.equal(failed.clientReads, 0);
  for (const message of ['original pending', 'analysis failed']) {
    const f = fixture();
    const failure = new Error(message);
    f.failGeneration(failure);
    await assert.rejects(f.drop(id), error => error === failure);
    assert.equal(f.calls.length, 3);
    assert.equal(f.calls[2].daily_template, id);
  }
});

test('Pet Planet requires its own live catalog entry and uses the authorized installation for a manual Drop', async () => {
  const id = 'petplanet_model_1';
  const legacy = fixture({...catalog, templates:catalog.templates.filter(item => item.id !== id)});
  assert.equal(await legacy.available('petshare_model_1'), true);
  assert.equal(await legacy.available('go_model_1'), true);
  await assert.rejects(legacy.drop(id), /此日常模板暂不可用/);
  assert.deepEqual(legacy.calls, []);
  assert.equal(legacy.clientReads, 0);
  const f = fixture({ contract:catalog.contract, templates:[{id, version:localSourceReleases[id], qualified:true}] });
  const wall = await f.drop(id);
  const request = f.calls.at(-1);
  assert.equal(wall.templateId, id);
  assert.equal(wall.title, '宠物星球');
  assert.equal(request.template, 'auto');
  assert.equal(request.daily_template, id);
  assert.equal(request.album_source_client, 'photos-test-install');
  assert.equal(request.task_id, 'task');
  assert.equal(request.requireFivePet, undefined);
  assert.equal(request.preference_revision_id, undefined);
});

test('Pet Stare delegates photo count to generation and never treats a failed sync as an empty album', async () => {
  const id = 'petshare_model_1';
  const live = {contract: catalog.contract, templates: [{id, version: '0.3.0', qualified: true}]};
  const empty = fixture(live, false, async () => true); // Scan completed, no upload required.
  await empty.drop(id);
  const body = empty.calls[2];
  assert.equal(body.daily_template, id);
  assert.equal(body.template, 'auto');
  assert.equal(body.requireFivePet, undefined);
  assert.equal(body.minPhotos, undefined);
  const failed = fixture(live, false, async () => { throw new Error('sync failed'); });
  await assert.rejects(failed.drop(id), /sync failed/);
  assert.deepEqual(failed.calls, ['sync']);
});

// Exercise the real hook's dispatch, including the suspension while iOS shows the
// permission sheet. No device, album, or live service is touched by this fixture.
async function displayFixture({available = true, version = '18.0', permission = async () => true, retry} = {}) {
  const events = [];
  const device = {deviceId: 'test', accountToken: 'test'};
  const effects = [];
  const deps = {
    react: {
      useRef: current => ({current}), useEffect: effect => effects.push(effect),
      useState: value => [typeof value === 'function' ? value() : value, () => {}],
    },
    'react-native': {Platform: {OS: 'ios', Version: version}, AppState: {currentState: 'active', addEventListener: () => ({remove(){}})}},
    './displayStatus': {getDisplayStatus: () => ({phase: 'idle', task: retry?.task}), subscribeDisplayStatus: () => () => {},
      displayAction: () => 'publish', displayButtonLabel: () => ''},
    './displayFeedback': {shouldNotifyDisplayFailure: () => true},
    './displayRecovery': {issueCopy: {failed: {hint: '这次未完成，请重试'}}},
    './displayStorage': {loadBinding: async () => device, loadAccountCredential: async () => device,
      saveBinding: async () => {}, ledgerDirectory: async () => '/test/', loadLedger: async () => ({records: []})},
    './restoreBinding': {restoreCloudBinding: async () => device},
    './automation': {isAlbumSyncRunning: () => false, activateAutomation: async () => {}, restoreDisplayTask: async () => {},
      syncAlbum: async (_phone, mode) => retry && mode === 'manual' ? retry.run() : events.push('send:' + mode)},
    './dailyTemplate': {dailyTemplateAvailable: async (_binding, _signal, id) => {events.push('check:' + id); return available;}},
    './dailyTemplateModes': modeModule.exports,
  };
  const box = { exports: {}, require: name => deps[name], AbortController, Error };
  vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/useDisplay.ts','utf8'),
    {compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020}}).outputText, box);
  const display = box.exports.useDisplay('account', text => events.push(text), () => {events.push('permission'); return permission();});
  effects.forEach(effect => effect());
  await new Promise(resolve => setImmediate(resolve));
  return {display, events};
}

test('manual retry shows the local iOS requirement instead of the generic failure from the journal', async () => {
  const version = '17.7.2';
  const mode = 'traveljournal_model_1';
  const native = fixture(catalog, false, undefined, undefined, version);
  const retry = {task: {mode, state: 'failed', issue: 'failed'}, run: () => native.drop(mode)};
  const {display, events} = await displayFixture({version, retry});
  await display.publish();
  assert.deepEqual(events, ['此主题需要 iOS 18 或以上系统']);
  assert.deepEqual(native.requests, []);
  assert.deepEqual(native.calls, []);
});

test('offline catalog entries never open Photos or replace the current task', async () => {
  for (const id of ids) {
    const offline = await displayFixture({available: false});
    await offline.display.publishDaily(id);
    assert.deepEqual(offline.events, ['check:' + id, '该主题暂未上线']);
  }
});

for (const version of ['16.7', '17.0', '17.7.2', '18.0']) {
  test('iOS ' + version + ' checks the selected template before catalog, Photos and dispatch', async () => {
    const { display, events } = await displayFixture({version});
    const native = fixture(catalog, false, undefined, undefined, version);
    for (const [id, mode] of Object.entries(modes)) {
      const minimum = id === 'traveljournal_model_1' ? 18 : 17;
      await display.publishDaily(id);
      if (parseInt(version, 10) < minimum) {
        const message = '此主题需要 iOS ' + minimum + ' 或以上系统';
        assert.deepEqual(events.splice(0), [message], id);
        // Restored jobs also go through preparation without a fresh card tap.
        await assert.rejects(native.drop(id), {message});
        assert.deepEqual(native.requests, [], id);
        assert.deepEqual(native.calls, [], id);
      } else {
        assert.deepEqual(events.splice(0), ['check:' + id, 'permission', 'send:' + mode], id);
        assert.equal((await native.drop(id)).templateId, id);
        assert.deepEqual(native.requests.splice(0), ['/api/selection/daily-template/catalog'], id);
        assert.deepEqual(native.calls.splice(0, 2), ['sync', 'generating'], id);
        assert.equal(native.calls.shift().daily_template, id);
      }
    }
  });
}

test('granting Photos permission resumes exactly the selected theme, dismissal sends nothing', async () => {
  for (const [id, mode] of Object.entries(modes)) {
    for (const granted of [false, true]) {
      let resolve;
      const answer = new Promise(done => { resolve = done; });
      const {display,events} = await displayFixture({permission: () => answer});
      const waiting = display.publishDaily(id);
      await new Promise(done => setImmediate(done));
      assert.deepEqual(events, ['check:' + id, 'permission']);
      await display.publish();
      await display.publishDaily(id);
      resolve(granted);
      await waiting;
      assert.deepEqual(events, ['check:' + id, 'permission', ...(granted ? ['send:' + mode] : [])]);
    }
  }
});
