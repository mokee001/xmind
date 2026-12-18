const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
function load(disk, platform = 'ios', failWrite = false) {
  const exports = {};
  vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/onboarding/guideProgress.ts', 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText, {
    exports,
    window: { localStorage: { getItem: key => disk[key], setItem: (key, value) => { if (failWrite) throw Error('write failed'); disk[key] = value; }, removeItem: key => { delete disk[key]; } } },
    require: name => name === 'react-native' ? { Platform: { OS: platform }, Settings: { get: key => disk[key], set: value => { if (failWrite) throw Error('write failed'); Object.assign(disk, value); } } } : {
      documentDirectory: '/docs/', getInfoAsync: async path => ({ exists: path in disk }),
      readAsStringAsync: async path => disk[path], writeAsStringAsync: async (path, value) => { if (failWrite) throw Error('write failed'); disk[path] = value; },
    },
  });
  return exports;
}
test('settings round trip and process recreation resume the photo permission page', async () => {
  const disk = {}, first = load(disk);
  assert.equal(await first.readGuideProgress(), null);
  await first.saveGuideProgress('Photos');
  assert.equal(await load(disk).readGuideProgress(), 'Photos');
  await load(disk).saveGuideProgress('Device');
  assert.equal(await load(disk).readGuideProgress(), 'Device');
});
test('completion or explicit reset clears resume state; invalid state cannot route', async () => {
  const disk = {}, app = load(disk);
  await app.saveGuideProgress('Photos'); await app.saveGuideProgress(null);
  assert.equal(await load(disk).readGuideProgress(), null);
  disk['echo.guide-progress.v1'] = 'SomethingElse';
  assert.equal(await load(disk).readGuideProgress(), null);
});
test('full and limited photo access use the next button, denied permission does not', () => {
  const { hasPhotoAccess } = load({});
  assert.equal(hasPhotoAccess({ granted: true, accessPrivileges: 'all' }), true);
  assert.equal(hasPhotoAccess({ granted: false, accessPrivileges: 'limited' }), true);
  assert.equal(hasPhotoAccess({ granted: false, accessPrivileges: 'none' }), false);
});

test('legacy first welcome resumes at the remaining photo page', async()=> { const disk={'echo.guide-progress.v1':'Welcome'}; assert.equal(await load(disk).readGuideProgress(),'Photos'); });

for (const platform of ['ios', 'web', 'android']) {
  test(`${platform}: old guest/login state does not complete onboarding`, async () => {
    const disk = { 'echo.device-session.v1': 'active', 'echo.login-session.v2': '{"phone":"13800138000"}' };
    const app = load(disk, platform);
    assert.equal(await app.isGuideCompleted(), false);
    await app.saveGuideProgress('Photos');
    assert.equal(await load(disk, platform).isGuideCompleted(), false);
    assert.equal(await load(disk, platform).readGuideProgress(), 'Photos');
    await app.saveGuideProgress('Device');
    assert.equal(await load(disk, platform).isGuideCompleted(), false);
    assert.equal(await load(disk, platform).readGuideProgress(), 'Device');
  });
  test(`${platform}: completion persists across launches and session changes; reset replays from start`, async () => {
    const disk = {}, app = load(disk, platform);
    await app.saveGuideProgress('Device');
    await app.completeGuide();
    assert.equal(await load(disk, platform).isGuideCompleted(), true);
    assert.equal(await load(disk, platform).readGuideProgress(), null);
    disk['echo.device-session.v1'] = 'active';
    disk['echo.login-session.v2'] = 'expired';
    assert.equal(await load(disk, platform).isGuideCompleted(), true);
    delete disk['echo.device-session.v1']; delete disk['echo.login-session.v2'];
    assert.equal(await load(disk, platform).isGuideCompleted(), true);
    await app.resetGuide();
    assert.equal(await load(disk, platform).isGuideCompleted(), false);
    assert.equal(await load(disk, platform).readGuideProgress(), null);
  });
  test(`${platform}: a failed completion write cannot skip onboarding next launch`, async () => {
    const disk = {};
    await load(disk, platform).saveGuideProgress('Device');
    await assert.rejects(load(disk, platform, true).completeGuide(), /write failed/);
    assert.equal(await load(disk, platform).isGuideCompleted(), false);
  });
}
