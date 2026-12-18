const { withAppDelegate, withInfoPlist, withDangerousMod } = require('expo/config-plugins');
const fs = require('node:fs');
const path = require('node:path');

const albumSessionHandler = `  public override func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    // Expo's file system subscriber holds completions for sessions it doesn't own.
    if identifier == AlbumTransferQueue.identifier {
      AlbumTransferQueue.shared.handleEvents(completion: completionHandler)
    } else {
      super.application(application, handleEventsForBackgroundURLSession: identifier, completionHandler: completionHandler)
    }
  }`;

function withAlbumSession(source) {
  if (!/^import LocalPhotoCuration$/m.test(source)) source = 'import LocalPhotoCuration\n' + source;
  if (source.includes(albumSessionHandler)) return source;
  const appDelegate = /^public class AppDelegate: ExpoAppDelegate \{$/m;
  if (!appDelegate.test(source) || source.includes('handleEventsForBackgroundURLSession')) {
    throw new Error('Unexpected AppDelegate or existing background URL session handler. Review the album transfer adapter.');
  }
  return source.replace(appDelegate, match => match + '\n' + albumSessionHandler + '\n');
}

// Expo SDK 54's generated entry point predates the UIScene requirement.
function migrateAppDelegate(source) {
  source = withAlbumSession(source);
  if (source.includes('// echo-scene-lifecycle')) return source
    .replace(/(let sceneWindow = UIWindow\(windowScene: windowScene\)\n)(?!    sceneWindow.backgroundColor)/, '$1    sceneWindow.backgroundColor = .black\n')
    .replace(/(    sceneWindow.makeKeyAndVisible\(\))/, match => source.includes('sceneWindow.rootViewController?.view.backgroundColor') ? match : '    sceneWindow.rootViewController?.view.backgroundColor = .black\n' + match);
  const start = /#if os\(iOS\) \|\| os\(tvOS\)\s+window = UIWindow\(frame: UIScreen\.main\.bounds\)[\s\S]*?#endif/;
  if (!start.test(source)) throw new Error('Unexpected AppDelegate startup; review the scene lifecycle migration.');
  return source.replace('var window: UIWindow?', 'var window: UIWindow?\n  var sceneLaunchOptions: [UIApplication.LaunchOptionsKey: Any]?')
    .replace(start, '    sceneLaunchOptions = launchOptions')
    + '\n' + fs.readFileSync(path.join(__dirname, 'EchoSceneDelegate.swift'), 'utf8');
}
function sceneManifest() {
  return {
    UIApplicationSupportsMultipleScenes: false,
    UISceneConfigurations: { UIWindowSceneSessionRoleApplication: [{
      UISceneConfigurationName: 'Default Configuration',
      UISceneDelegateClassName: '$(PRODUCT_MODULE_NAME).EchoSceneDelegate',
    }] },
  };
}
module.exports = function withSceneLifecycle(config) {
  config = withInfoPlist(config, config => {
    config.modResults.UIApplicationSceneManifest = sceneManifest();
    return config;
  });
  config = withDangerousMod(config, ['ios', async config => {
    const storyboard = path.join(config.modRequest.platformProjectRoot, config.modRequest.projectName, 'SplashScreen.storyboard');
    if (fs.existsSync(storyboard)) {
      const source = fs.readFileSync(storyboard, 'utf8');
      fs.writeFileSync(storyboard, source.replace(/<color key="backgroundColor"[^>]*\/>/g,
        '<color key="backgroundColor" white="0" alpha="1" colorSpace="custom" customColorSpace="genericGamma22GrayColorSpace"/>'));
    }
    return config;
  }]);
  return withAppDelegate(config, config => {
    if (config.modResults.language !== 'swift') throw new Error('Scene lifecycle adapter requires Swift AppDelegate.');
    config.modResults.contents = migrateAppDelegate(config.modResults.contents);
    return config;
  });
};
module.exports.migrateAppDelegate = migrateAppDelegate;
module.exports.sceneManifest = sceneManifest;
