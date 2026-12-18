const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const {migrateAppDelegate}=require('../plugins/withSceneLifecycle');

test('album transfers bypass Expo only for their own session, on fresh and existing scene projects', () => {
  const fresh = `import Expo
public class AppDelegate: ExpoAppDelegate {
  var window: UIWindow?
  func launch() {
#if os(iOS) || os(tvOS)
    window = UIWindow(frame: UIScreen.main.bounds)
#endif
  }
}`;
  const generated = migrateAppDelegate(fresh);
  const native = fs.readFileSync('ios/app/AppDelegate.swift', 'utf8');
  const handler = /  public override func application\(\s+_ application: UIApplication,\s+handleEventsForBackgroundURLSession identifier: String,\s+completionHandler: @escaping \(\) -> Void\s+\) \{[\s\S]*?\n  \}\n\n/;
  const old = native.replace('import LocalPhotoCuration\n', '').replace(handler, '');
  assert.equal(migrateAppDelegate(old), native);
  for (const source of [generated, native]) {
    assert.equal(migrateAppDelegate(source), source);
    assert.equal(source.match(/^import LocalPhotoCuration$/gm)?.length, 1);
    assert.equal(source.match(/handleEventsForBackgroundURLSession identifier:/g)?.length, 1);
    assert.equal(source.match(/class EchoSceneDelegate:/g)?.length, 1);
    assert.match(source.match(handler)?.[0] ?? '', /if identifier == AlbumTransferQueue\.identifier \{\s+AlbumTransferQueue\.shared\.handleEvents\(completion: completionHandler\)\s+\} else \{\s+super\.application\(application, handleEventsForBackgroundURLSession: identifier, completionHandler: completionHandler\)\s+\}/);
  }
  const conflicting = native.replace('AlbumTransferQueue.identifier', '"another-session"');
  assert.throws(() => migrateAppDelegate(conflicting), /existing background URL session handler/);
});

test('scene migration restores black launch surfaces on existing native projects and is idempotent',()=>{
 const old=fs.readFileSync('ios/app/AppDelegate.swift','utf8')
   .replace('    sceneWindow.backgroundColor = .black\n','')
   .replace('    sceneWindow.rootViewController?.view.backgroundColor = .black\n','');
 const updated=migrateAppDelegate(old);
 assert.match(updated,/sceneWindow.backgroundColor = .black/);
 assert.match(updated,/rootViewController\?\.view.backgroundColor = .black/);
 assert.equal(migrateAppDelegate(updated),updated);
});
test('native launch screen uses explicit black in light and dark appearance without dangling image constraints',()=>{
 const xml=fs.readFileSync('ios/app/SplashScreen.storyboard','utf8');
 assert.match(xml,/<color key="backgroundColor" white="0" alpha="1"/);
 assert.doesNotMatch(xml,/firstItem="EXPO-SplashScreen"/);
 assert.equal(require('../app.json').expo.splash.backgroundColor,'#000000');
 const template=fs.readFileSync('plugins/EchoSceneDelegate.swift','utf8');
 assert.match(template,/sceneWindow.backgroundColor = .black/);
 assert.match(template,/rootViewController\?\.view.backgroundColor = .black/);
});
