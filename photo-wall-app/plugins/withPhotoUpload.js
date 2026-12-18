const fs = require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');
const plist = require('@expo/plist').default;
const { IOSConfig, withEntitlementsPlist, withInfoPlist, withPodfile, withXcodeProject } = require('expo/config-plugins');

const name = 'EchoPhotoUpload';
const groups = 'com.apple.security.application-groups';
const keychain = 'keychain-access-groups';
const devHost = 'com.lin2dabeat.echoopening.dev';
const prefix = '$(AppIdentifierPrefix)';
const devShared = prefix + devHost + '.albumSync';
const productType = 'com.apple.product-type.extensionkit-extension';
const modulePath = 'modules/local-photo-curation/ios';
const quote = JSON.stringify;
const unquote = value => String(value).replace(/^"|"$/g, '');
const ref = (value, comment) => ({ value, comment });

function settings(config) {
  const host = config.ios?.bundleIdentifier;
  if (!host) throw new Error('EchoPhotoUpload requires ios.bundleIdentifier');
  const group = 'group.' + host + '.albumSync';
  const keychainOnly = host === devHost;
  const shared = keychainOnly
    ? { EchoUploadKeychainGroup: devShared }
    : { EchoAlbumGroup: group, EchoUploadKeychainGroup: group };
  return { host, shared, bundle: host + '.' + name, group, keychainOnly };
}

function sharedInfo(existing, options) {
  const result = { ...existing, ...options.shared };
  if (options.keychainOnly) delete result.EchoAlbumGroup;
  return result;
}

function signingEntitlements(existing, options, isExtension = false) {
  const result = { ...existing };
  const otherGroups = (existing[groups] || []).filter(value =>
    value !== options.group && value !== 'group.' + devHost + '.albumSync');
  if (!options.keychainOnly) otherGroups.push(options.group);
  if (otherGroups.length) result[groups] = otherGroups;
  else delete result[groups];

  // The first explicit keychain group becomes the default. Keep old SecureStore
  // items private to the app, and only share items written to the second group.
  const devDefault = prefix + devHost + (isExtension ? '.' + name : '');
  const others = (existing[keychain] || []).filter(value => value !== devShared && value !== devDefault);
  if (options.keychainOnly) result[keychain] = [devDefault, devShared, ...others];
  else if (others.length) result[keychain] = others;
  else delete result[keychain];
  return result;
}

function extensionInfo(options) {
  return {
    CFBundleDevelopmentRegion: '$(DEVELOPMENT_LANGUAGE)',
    CFBundleExecutable: '$(EXECUTABLE_NAME)',
    CFBundleIdentifier: '$(PRODUCT_BUNDLE_IDENTIFIER)',
    CFBundleInfoDictionaryVersion: '6.0',
    CFBundleName: '$(PRODUCT_NAME)',
    CFBundlePackageType: '$(PRODUCT_BUNDLE_PACKAGE_TYPE)',
    CFBundleShortVersionString: '$(MARKETING_VERSION)',
    CFBundleVersion: '$(CURRENT_PROJECT_VERSION)',
    EXAppExtensionAttributes: { EXExtensionPointIdentifier: 'com.apple.photos.background-upload' },
    BackgroundUploadURLBase: 'https://api.mokeedesign.cn',
    EchoHostBundleIdentifier: options.host,
  };
}

function writeIfChanged(file, text) {
  if (fs.existsSync(file) && fs.readFileSync(file, 'utf8') === text) return;
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text);
}

// Xcode 27 rejects legacy iOS targets in some image and resource pods. A
// command-line deployment override would also lower the Photos extension.
const podFloor = [
  '# echo-photo-upload: enforce the host minimum only in the Pods project',
  'pods = installer.pods_project',
  'configs = pods.build_configurations + pods.targets.flat_map(&:build_configurations)',
  'configs.each do |config|',
  "  version = config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'].to_s",
  '  next unless version.match?(/\\A\\d+(?:\\.\\d+)*\\z/)',
  "  if Gem::Version.new(version) < Gem::Version.new('15.1')",
  "    config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.1'",
  '  end',
  'end',
];
// The generated ios/ directory is not versioned. Register the local podspecs
// that LocalPhotoCuration depends on when generating a fresh host project.
function withEnginePods(source) {
  const anchor = /^([ \t]*)use_expo_modules![ \t]*\r?$/m;
  if (!anchor.test(source)) throw new Error('Expected use_expo_modules! in the host Podfile.');
  const newline = source.includes('\r\n') ? '\r\n' : '\n';
  const pods = ['EchooCore', 'EchooApple', 'EchooGateway'].filter(name =>
    !new RegExp(`^[ \\t]*pod[ \\t]+['"]${name}['"]`, 'm').test(source));
  return source.replace(anchor, (line, indent) =>
    pods.map(name => `${indent}pod '${name}', :path => '../modules/echoo-engine'${newline}`).join('') + line);
}

function setPodDeploymentFloor(source) {
  if (source.includes(podFloor[0])) return source;
  const hook = /^([ \t]*)post_install do \|installer\|[ \t]*\r?\n[\s\S]*?(?=^\1end[ \t]*\r?$)/m;
  if (!hook.test(source)) throw new Error('Expected the Expo post_install hook for the iOS dependency version floor.');
  const newline = source.includes('\r\n') ? '\r\n' : '\n';
  return source.replace(hook, (before, indent) =>
    before + newline + podFloor.map(line => indent + '  ' + line).join(newline) + newline);
}

function swiftSources(root) {
  const dir = path.join(root, 'targets', name);
  const files = fs.readdirSync(dir, { recursive: true }).filter(file => file.endsWith('.swift')).sort();
  if (!files.includes(name + '.swift')) throw new Error('Missing targets/' + name + '/' + name + '.swift');
  return [
    ...files.map(file => 'targets/' + name + '/' + file),
    ...['PhotoUploadReview.swift', 'PhotoReviewPolicy.swift', 'PhotoUploadShared.swift'].map(file => modulePath + '/' + file),
  ];
}

// node-xcode's addTarget('app_extension') creates a legacy PlugIns extension.
// ExtensionFoundation needs an ExtensionKit product and an Extensions copy phase.
// Stable IDs let us update only our own objects across repeated Expo prebuilds.
function configureProject(project, root, config) {
  const options = settings(config);
  const objects = project.hash.project.objects;
  const { uuid: projectId, firstProject: main } = project.getFirstProject();
  const [hostId, host] = IOSConfig.Target.findFirstNativeTarget(project);
  const id = key => createHash('sha256').update(name + ':' + key).digest('hex').slice(0, 24).toUpperCase();
  const targetId = id('target');
  const other = main.targets.find(t => t.value !== targetId && unquote(objects.PBXNativeTarget[t.value].name) === name);
  if (other) throw new Error('Review the existing EchoPhotoUpload target before enabling the plugin.');
  const set = (isa, uuid, comment, fields) => {
    const section = objects[isa] ||= {};
    section[uuid] = { isa, ...fields };
    section[uuid + '_comment'] = comment;
    return ref(uuid, comment);
  };
  const append = (array, item) => {
    if (!array.some(entry => entry.value === item.value)) array.push(item);
  };
  const files = [];
  const builds = { Sources: [], Frameworks: [], Resources: [] };
  function addFile(file, type, phase, sourceTree = 'SOURCE_ROOT') {
    const label = path.basename(file);
    const fileRef = set('PBXFileReference', id('file:' + file), label, {
      lastKnownFileType: type, name: quote(label), path: quote(file), sourceTree,
    });
    files.push(fileRef);
    if (phase) builds[phase].push(set('PBXBuildFile', id('build:' + file), label + ' in ' + phase, {
      fileRef: fileRef.value, fileRef_comment: label,
    }));
  }

  const infoPath = name + '/Info.plist';
  const entitlementsPath = name + '/' + name + '.entitlements';
  addFile(infoPath, 'text.plist.xml');
  addFile(entitlementsPath, 'text.plist.entitlements');
  for (const file of swiftSources(root)) addFile('../' + file, 'sourcecode.swift', 'Sources');
  // Compile the model into the .appex itself. No Pods or React Native linkage.
  addFile('../' + modulePath + '/Resources/PhotoReview.mlmodel', 'file.mlmodel', 'Sources');
  addFile('../' + modulePath + '/Resources/PhotoReview-LICENSE.txt', 'text', 'Resources');
  for (const framework of ['Foundation', 'ExtensionFoundation', 'Photos']) {
    addFile('System/Library/Frameworks/' + framework + '.framework', 'wrapper.framework', 'Frameworks', 'SDKROOT');
  }
  const groupId = id('group');
  // Removed/renamed Swift sources must not survive as stale build inputs.
  for (const child of objects.PBXGroup[groupId]?.children || []) {
    const file = unquote(objects.PBXFileReference[child.value]?.path);
    if (child.value !== id('file:' + file) || files.some(f => f.value === child.value)) continue;
    for (const [section, uuid] of [['PBXFileReference', child.value], ['PBXBuildFile', id('build:' + file)]]) {
      delete objects[section][uuid];
      delete objects[section][uuid + '_comment'];
    }
  }
  append(objects.PBXGroup[main.mainGroup].children, set('PBXGroup', groupId, name, {
    children: files, name, sourceTree: '"<group>"',
  }));
  const product = name + '.appex';
  const productRef = set('PBXFileReference', id('product'), product, {
    explicitFileType: 'wrapper.extensionkit-extension', includeInIndex: 0, path: product, sourceTree: 'BUILT_PRODUCTS_DIR',
  });
  append(objects.PBXGroup[main.productRefGroup].children, productRef);
  const phaseSettings = { buildActionMask: 2147483647, runOnlyForDeploymentPostprocessing: 0 };
  const buildPhases = Object.entries(builds).map(([phase, entries]) =>
    set('PBX' + phase + 'BuildPhase', id(phase), phase, { ...phaseSettings, files: entries }));
  const hostList = objects.XCConfigurationList[host.buildConfigurationList];
  const configs = hostList.buildConfigurations.map(({ value }) => {
    const { name: mode, buildSettings: existing } = objects.XCBuildConfiguration[value];
    const buildSettings = {
      ...objects.XCBuildConfiguration[id('config:' + mode)]?.buildSettings,
      APPLICATION_EXTENSION_API_ONLY: 'YES',
      CODE_SIGN_ENTITLEMENTS: entitlementsPath,
      CODE_SIGN_STYLE: 'Automatic',
      COREML_CODEGEN_LANGUAGE: 'None',
      CURRENT_PROJECT_VERSION: config.ios.buildNumber || existing.CURRENT_PROJECT_VERSION || 1,
      ENABLE_APP_SANDBOX: 'YES',
      GENERATE_INFOPLIST_FILE: 'NO',
      INFOPLIST_FILE: infoPath,
      IPHONEOS_DEPLOYMENT_TARGET: '26.1',
      LD_RUNPATH_SEARCH_PATHS: ['"$(inherited)"', '"@executable_path/Frameworks"', '"@executable_path/../../Frameworks"'],
      MARKETING_VERSION: config.version || existing.MARKETING_VERSION,
      PRODUCT_BUNDLE_IDENTIFIER: options.bundle,
      PRODUCT_NAME: '"$(TARGET_NAME)"',
      SKIP_INSTALL: 'YES',
      SWIFT_VERSION: '6.0',
      TARGETED_DEVICE_FAMILY: existing.TARGETED_DEVICE_FAMILY || '"1,2"',
    };
    const team = config.ios.appleTeamId || existing.DEVELOPMENT_TEAM;
    if (team) buildSettings.DEVELOPMENT_TEAM = team;
    return set('XCBuildConfiguration', id('config:' + mode), unquote(mode), { name: mode, buildSettings });
  });
  const list = set('XCConfigurationList', id('configs'), 'Build configuration list for PBXNativeTarget "' + name + '"', {
    buildConfigurations: configs, defaultConfigurationIsVisible: 0, defaultConfigurationName: hostList.defaultConfigurationName,
  });
  append(main.targets, set('PBXNativeTarget', targetId, name, {
    buildConfigurationList: list.value, buildConfigurationList_comment: list.comment,
    buildPhases, buildRules: [], dependencies: [], name, productName: name,
    productReference: productRef.value, productReference_comment: product,
    productType: quote(productType),
  }));
  const proxy = set('PBXContainerItemProxy', id('proxy'), 'PBXContainerItemProxy', {
    containerPortal: projectId, containerPortal_comment: 'Project object', proxyType: 1,
    remoteGlobalIDString: targetId, remoteInfo: name,
  });
  append(host.dependencies, set('PBXTargetDependency', id('dependency'), 'PBXTargetDependency', {
    target: targetId, target_comment: name, targetProxy: proxy.value, targetProxy_comment: proxy.comment,
  }));
  const embed = 'Embed ExtensionKit Extensions';
  const copy = set('PBXBuildFile', id('embedProduct'), product + ' in ' + embed, {
    fileRef: productRef.value, fileRef_comment: product, settings: { ATTRIBUTES: ['RemoveHeadersOnCopy'] },
  });
  const embedPhase = set('PBXCopyFilesBuildPhase', id('embed'), embed, {
    ...phaseSettings, name: quote(embed), dstPath: '"$(EXTENSIONS_FOLDER_PATH)"', dstSubfolderSpec: 16, files: [copy],
  });
  append(host.buildPhases, embedPhase);
  const infoFile = path.join(root, 'ios', infoPath);
  const previous = fs.existsSync(infoFile) ? plist.parse(fs.readFileSync(infoFile, 'utf8')) : {};
  const signFile = path.join(root, 'ios', entitlementsPath);
  const signing = signingEntitlements(fs.existsSync(signFile) ? plist.parse(fs.readFileSync(signFile, 'utf8')) : {}, options, true);
  const hostSettings = objects.XCBuildConfiguration[hostList.buildConfigurations[0].value].buildSettings;
  const hostFile = path.join(root, 'ios', unquote(hostSettings.CODE_SIGN_ENTITLEMENTS));
  const hostSigning = signingEntitlements(fs.existsSync(hostFile) ? plist.parse(fs.readFileSync(hostFile, 'utf8')) : config.ios.entitlements || {}, options);
  const attributes = main.attributes.TargetAttributes ||= {};
  for (const [key, entitlements] of [[hostId, hostSigning], [targetId, signing]]) {
    const target = attributes[key] ||= {};
    const capabilities = target.SystemCapabilities ||= {};
    if (entitlements[groups]?.length) capabilities['com.apple.ApplicationGroups.iOS'] = { enabled: 1 };
    else delete capabilities['com.apple.ApplicationGroups.iOS'];
    if (entitlements[keychain]?.length) capabilities['com.apple.Keychain'] = { enabled: 1 };
    else delete capabilities['com.apple.Keychain'];
  }
  writeIfChanged(infoFile, plist.build(sharedInfo({ ...previous, ...extensionInfo(options) }, options)));
  writeIfChanged(signFile, plist.build(signing));
  return project;
}

module.exports = function withPhotoUpload(config) {
  const options = settings(config);
  config = withPodfile(config, mod => {
    mod.modResults.contents = withEnginePods(setPodDeploymentFloor(mod.modResults.contents));
    return mod;
  });
  config = withInfoPlist(config, mod => {
    mod.modResults = sharedInfo(mod.modResults, options);
    return mod;
  });
  config = withEntitlementsPlist(config, mod => {
    mod.modResults = signingEntitlements(mod.modResults, options);
    return mod;
  });
  return withXcodeProject(config, mod => {
    configureProject(mod.modResults, mod.modRequest.projectRoot, mod);
    return mod;
  });
};

// Re-sync a checked-out native project after adding extension sources without
// regenerating the Podfile or rerunning other Expo plugins.
function syncExistingProject(root, config) {
  const options = settings(config);
  const file = IOSConfig.Paths.getPBXProjectPath(root);
  const project = require('xcode').project(file).parseSync();
  const [, host] = IOSConfig.Target.findFirstNativeTarget(project);
  const objects = project.hash.project.objects;
  const list = objects.XCConfigurationList[host.buildConfigurationList];
  const current = objects.XCBuildConfiguration[list.buildConfigurations[0].value].buildSettings;
  if (unquote(current.PRODUCT_BUNDLE_IDENTIFIER) !== options.host) {
    throw new Error('Host bundle identifier differs from app.config.js. Set IOS_BUNDLE_IDENTIFIER or run Expo prebuild.');
  }
  const info = path.join(root, 'ios', unquote(current.INFOPLIST_FILE));
  const entitlements = path.join(root, 'ios', unquote(current.CODE_SIGN_ENTITLEMENTS));
  const read = file => plist.parse(fs.readFileSync(file, 'utf8'));
  const hostInfo = read(info);
  const signing = signingEntitlements(read(entitlements), options);
  configureProject(project, root, config);
  writeIfChanged(file, project.writeSync());
  writeIfChanged(info, plist.build(sharedInfo(hostInfo, options)));
  writeIfChanged(entitlements, plist.build(signing));
}

module.exports.syncExistingProject = syncExistingProject;
module.exports.setPodDeploymentFloor = setPodDeploymentFloor;
if (require.main === module) {
  syncExistingProject(path.resolve(__dirname, '..'), require('../app.config')({ config: require('../app.json').expo }));
}
