const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const plist = require('@expo/plist').default;
const xcode = require('xcode');
const { syncExistingProject } = require('../plugins/withPhotoUpload');

const app = require('../app.config')({ config: require('../app.json').expo });
const extension = 'EchoPhotoUpload';
const entitlement = 'com.apple.security.application-groups';
const strip = value => value.replace(/^"|"$/g, '');
const entries = records => Object.values(records).filter(row => row.isa);
const read = file => fs.readFileSync(file, 'utf8');
const config = { ...app, ios: { ...app.ios, bundleIdentifier: 'com.example.fixture', buildNumber: '33' } };

// A clean Expo-style host with no extension sections. Never write to the real Xcode project.
function fixture(t, selected = config) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'echo-upload-plugin-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const location = file => path.join(root, file);
  const write = (file, text) => {
    fs.mkdirSync(path.dirname(location(file)), { recursive: true });
    fs.writeFileSync(location(file), text);
  };
  const project = 'ios/Fixture.xcodeproj/project.pbxproj';
  const pbx = xcode.project(location(project));
  const [main, group, products, target, list, debug, release] = 'ABCDEF1'.split('').map(char => char.repeat(24));
  const host = mode => ({ isa: 'XCBuildConfiguration', name: mode, buildSettings: {
    IPHONEOS_DEPLOYMENT_TARGET: '15.1', SWIFT_VERSION: '5.0', PRODUCT_BUNDLE_IDENTIFIER: selected.ios.bundleIdentifier,
    INFOPLIST_FILE: 'Fixture/Info.plist', CODE_SIGN_ENTITLEMENTS: 'Fixture/Fixture.entitlements', DEVELOPMENT_TEAM: 'EXAMPLE',
  } });
  const ref = value => ({ value, comment: 'Fixture' });
  pbx.hash = { project: { archiveVersion: 1, objectVersion: 54, classes: {}, rootObject: main, objects: {
    PBXProject: { [main]: { isa: 'PBXProject', attributes: {}, targets: [ref(target)], mainGroup: group, productRefGroup: products } },
    PBXGroup: { [group]: { isa: 'PBXGroup', children: [ref(products)] }, [products]: { isa: 'PBXGroup', children: [] } },
    PBXNativeTarget: { [target]: { isa: 'PBXNativeTarget', name: 'Fixture', buildConfigurationList: list,
      productType: '"com.apple.product-type.application"', dependencies: [], buildPhases: [] } },
    XCConfigurationList: { [list]: { isa: 'XCConfigurationList', buildConfigurations: [ref(debug), ref(release)], defaultConfigurationName: 'Release' } },
    XCBuildConfiguration: { [debug]: host('Debug'), [release]: host('Release') },
  } } };
  write(project, pbx.writeSync());
  write('ios/Fixture/Info.plist', plist.build({ NSPhotoLibraryUsageDescription: 'original' }));
  write('ios/Fixture/Fixture.entitlements', plist.build({ [entitlement]: ['group.other'], 'keychain-access-groups': ['private'] }));
  write('targets/EchoPhotoUpload/EchoPhotoUpload.swift', '');
  write('targets/EchoPhotoUpload/Files/Helper.swift', '');
  const run = () => syncExistingProject(root, selected);
  return { location, run, write, readProject: () => xcode.project(location(project)).parseSync().hash.project.objects,
    content: () => read(location(project)), info: file => ({ ...plist.parse(read(location(file))) }) };
}

test('Expo regenerates a single ExtensionKit target, host dependency and Extensions copy phase', t => {
  assert.ok(app.plugins.includes('./plugins/withPhotoUpload'));
  const f = fixture(t);
  f.run();
  const first = f.content();
  f.run();
  assert.equal(f.content(), first);
  const o = f.readProject();
  const [host, ext] = entries(o.PBXNativeTarget).sort((a, b) => a.name === 'Fixture' ? -1 : 1);
  assert.equal(entries(o.PBXNativeTarget).length, 2);
  assert.equal(ext.name, extension);
  assert.equal(strip(ext.productType), 'com.apple.product-type.extensionkit-extension');
  assert.equal(o.PBXFileReference[ext.productReference].explicitFileType, 'wrapper.extensionkit-extension');
  assert.equal(host.dependencies.length, 1);
  assert.equal(o.PBXNativeTarget[o.PBXTargetDependency[host.dependencies[0].value].target], ext);
  const embeds = host.buildPhases.map(ref => o.PBXCopyFilesBuildPhase[ref.value]).filter(Boolean);
  assert.equal(embeds.length, 1);
  assert.equal(strip(embeds[0].dstPath), '$(EXTENSIONS_FOLDER_PATH)');
  assert.equal(Number(embeds[0].dstSubfolderSpec), 16);
  assert.deepEqual(embeds[0].files.map(ref => o.PBXBuildFile[ref.value].fileRef), [ext.productReference]);
  for (const t of [host, ext]) {
    const modes = o.XCConfigurationList[t.buildConfigurationList].buildConfigurations;
    assert.equal(modes.length, 2);
    for (const mode of modes) {
      const s = o.XCBuildConfiguration[mode.value].buildSettings;
      assert.equal(String(s.IPHONEOS_DEPLOYMENT_TARGET), t === host ? '15.1' : '26.1');
      assert.equal(Number(s.SWIFT_VERSION), t === host ? 5 : 6);
      assert.equal(s.DEVELOPMENT_TEAM, 'EXAMPLE');
      if (t === ext) {
        assert.equal(s.PRODUCT_BUNDLE_IDENTIFIER, 'com.example.fixture.EchoPhotoUpload');
        assert.equal(s.APPLICATION_EXTENSION_API_ONLY, 'YES');
        assert.equal(String(s.CURRENT_PROJECT_VERSION), '33');
        assert.equal(s.MARKETING_VERSION, app.version);
        assert.equal(s.SKIP_INSTALL, 'YES');
      }
    }
  }
});

test('only the local developer bundle migrates from App Groups to the default and shared keychain groups', t => {
  const host = 'com.lin2dabeat.echoopening.dev';
  const f = fixture(t, { ...config, ios: { ...config.ios, bundleIdentifier: host } });
  const obsolete = 'group.' + host + '.albumSync', prefix = '$(AppIdentifierPrefix)';
  const access = prefix + host + '.albumSync';
  const hostFile = 'ios/Fixture/Fixture.entitlements', extensionFile = 'ios/EchoPhotoUpload/EchoPhotoUpload.entitlements';
  const infoFiles = ['ios/Fixture/Info.plist', 'ios/EchoPhotoUpload/Info.plist'];
  for (const file of infoFiles) f.write(file, plist.build({ EchoAlbumGroup: obsolete, EchoUploadKeychainGroup: obsolete }));
  for (const file of [hostFile, extensionFile]) f.write(file, plist.build({ [entitlement]: [obsolete] }));
  f.run();
  const first = f.content();
  f.run();
  assert.equal(f.content(), first);
  assert.doesNotMatch(first, /com\.apple\.ApplicationGroups\.iOS/);
  assert.equal(first.match(/com\.apple\.Keychain =/g)?.length, 2);
  for (const file of infoFiles) {
    const info = f.info(file);
    assert.equal(info.EchoAlbumGroup, undefined);
    assert.equal(info.EchoUploadKeychainGroup, access);
  }
  for (const [file, id] of [[hostFile, host], [extensionFile, host + '.EchoPhotoUpload']]) {
    assert.deepEqual(f.info(file), { 'keychain-access-groups': [prefix + id, access] });
  }
});

test('dev and distribution Expo hooks preserve unrelated identifiers and remove stale developer credentials', async () => {
  const plugin = require('../plugins/withPhotoUpload');
  const host = 'com.lin2dabeat.echoopening.dev';
  const dev = { ...config, ios: { ...config.ios, bundleIdentifier: host } };
  const official = { ...config, ios: { ...config.ios, bundleIdentifier: host + '.store' } };
  const entitlementMods = async (selected, original) => {
    const mods = plugin({ ...selected, ios: { ...selected.ios } }).mods.ios;
    return (await mods.entitlements({ ...selected, modRequest: {}, modResults: original })).modResults;
  };
  const unrelated = 'group.other.albumSync', shared = '$(AppIdentifierPrefix)' + host + '.albumSync';
  const initial = { [entitlement]: ['group.' + host + '.albumSync', unrelated],
    'keychain-access-groups': ['existing'], 'other-flag': true };
  const migrated = await entitlementMods(dev, initial);
  assert.deepEqual(migrated, { ...initial, [entitlement]: [unrelated],
    'keychain-access-groups': ['$(AppIdentifierPrefix)' + host, shared, 'existing'] });
  assert.deepEqual(await entitlementMods(dev, migrated), migrated);
  const production = await entitlementMods(official, migrated);
  assert.deepEqual(production, { ...initial, [entitlement]: [unrelated, 'group.' + host + '.store.albumSync'] });
});

test('both processes address the same private group, retaining original keychain, permissions and other groups', t => {
  const f = fixture(t);
  f.run(); f.run();
  const group = 'group.com.example.fixture.albumSync';
  const host = f.info('ios/Fixture/Info.plist'), ext = f.info('ios/EchoPhotoUpload/Info.plist');
  assert.equal(host.NSPhotoLibraryUsageDescription, 'original');
  assert.equal(ext.EchoHostBundleIdentifier, 'com.example.fixture');
  assert.equal(ext.BackgroundUploadURLBase, 'https://api.mokeedesign.cn');
  assert.equal(ext.EXAppExtensionAttributes.EXExtensionPointIdentifier, 'com.apple.photos.background-upload');
  assert.equal(ext.NSExtension, undefined);
  for (const info of [host, ext]) {
    assert.equal(info.EchoAlbumGroup, group);
    assert.equal(info.EchoUploadKeychainGroup, group);
  }
  assert.deepEqual(f.info('ios/Fixture/Fixture.entitlements'), {
    [entitlement]: ['group.other', group], 'keychain-access-groups': ['private'],
  });
  assert.deepEqual(f.info('ios/EchoPhotoUpload/EchoPhotoUpload.entitlements'), { [entitlement]: [group] });
});

test('only the extension sources and local review code are compiled, including the model and its license', t => {
  const f = fixture(t);
  f.run();
  const o = f.readProject();
  const paths = type => entries(o[type])[0].files.map(ref => strip(o.PBXFileReference[o.PBXBuildFile[ref.value].fileRef].path));
  assert.deepEqual(paths('PBXSourcesBuildPhase'), [
    '../targets/EchoPhotoUpload/EchoPhotoUpload.swift', '../targets/EchoPhotoUpload/Files/Helper.swift',
    '../modules/local-photo-curation/ios/PhotoUploadReview.swift', '../modules/local-photo-curation/ios/PhotoReviewPolicy.swift',
    '../modules/local-photo-curation/ios/PhotoUploadShared.swift', '../modules/local-photo-curation/ios/Resources/PhotoReview.mlmodel',
  ]);
  assert.deepEqual(paths('PBXResourcesBuildPhase'), ['../modules/local-photo-curation/ios/Resources/PhotoReview-LICENSE.txt']);
  assert.ok(paths('PBXFrameworksBuildPhase').some(file => file.endsWith('ExtensionFoundation.framework')));
  fs.renameSync(f.location('targets/EchoPhotoUpload/Files/Helper.swift'), f.location('targets/EchoPhotoUpload/Renamed.swift'));
  f.run();
  assert.doesNotMatch(f.content(), /Helper\.swift/);
  assert.match(f.content(), /Renamed\.swift in Sources/);
});

test('Expo hooks preserve the host, version floor and signing configuration across repeated prebuilds', async t => {
  const f = fixture(t);
  const plugin = require('../plugins/withPhotoUpload');
  const mods = plugin({ ...config, ios: { ...config.ios } }).mods.ios;
  const run = async (key, modResults) => (await mods[key]({
    ...config, ios: { ...config.ios }, modRequest: { projectRoot: f.location('') }, modResults,
  })).modResults;
  const project = xcode.project(f.location('ios/Fixture.xcodeproj/project.pbxproj')).parseSync();
  const prepared = await run('xcodeproj', project);
  const first = prepared.writeSync();
  assert.equal((await run('xcodeproj', prepared)).writeSync(), first);
  const host = await run('infoPlist', { Existing: 'ok' });
  assert.equal(host.Existing, 'ok');
  const signed = await run('entitlements', { [entitlement]: ['group.other'] });
  assert.deepEqual((await run('entitlements', signed))[entitlement], ['group.other', host.EchoAlbumGroup]);
  assert.equal(host.EchoAlbumGroup, host.EchoUploadKeychainGroup);
  assert.equal(host.EchoAlbumGroup, f.info('ios/EchoPhotoUpload/Info.plist').EchoAlbumGroup);
  const podfile = "target 'app' do\n  use_expo_modules!\n  post_install do |installer|\n    react_native_post_install(installer)\n  end\nend\n";
  const result = (await run('podfile', { contents: podfile })).contents;
  for (const name of ['EchooCore', 'EchooApple', 'EchooGateway']) {
    const pod = `  pod '${name}', :path => '../modules/echoo-engine'`;
    assert.ok(result.includes(pod) && result.indexOf(pod) < result.indexOf('use_expo_modules!'));
  }
  assert.equal((await run('podfile', { contents: result })).contents, result);
  assert.ok(result.includes('installer.pods_project'));
  assert.equal(result, plugin.setPodDeploymentFloor(result));
  assert.ok(result.indexOf('installer.pods_project') > result.indexOf('react_native_post_install'));
  assert.throws(() => plugin.setPodDeploymentFloor(''), /post_install/);
});

test('CocoaPods hook raises only old iOS minimums, leaving 15.1, higher versions and inherited values alone', t => {
  const { spawnSync } = require('node:child_process');
  const plugin = require('../plugins/withPhotoUpload');
  const source = plugin.setPodDeploymentFloor('post_install do |installer|\nend\n');
  const ruby = [
    'require "json"',
    'def post_install',
    '  cfg = Struct.new(:build_settings)',
    '  values = ["9.0", "12.1", "15.0.1", "15.1", "15.10", "26.1", "$(inherited)", nil]',
    '  items = values.map { |v| cfg.new({"IPHONEOS_DEPLOYMENT_TARGET" => v}) }',
    '  target = Struct.new(:build_configurations).new(items.drop(1))',
    '  project = Struct.new(:build_configurations, :targets).new(items.take(1), [target])',
    '  yield Struct.new(:pods_project).new(project)',
    '  puts JSON.generate(items.map { |item| item.build_settings["IPHONEOS_DEPLOYMENT_TARGET"] })',
    'end', source,
  ].join('\n');
  const result = spawnSync('ruby', ['-e', ruby], { encoding: 'utf8' });
  if (result.error?.code === 'ENOENT') return t.skip('Ruby is required to execute the CocoaPods hook.');
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(JSON.parse(result.stdout), ['15.1', '15.1', '15.1', '15.1', '15.10', '26.1', '$(inherited)', null]);
});
