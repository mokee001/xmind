const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');
function harness(initial = {status: 'undetermined', granted: false}) {
  let permission = initial, cleanup, tick, appChange, mediaChange, resolvePermission;
  let prunes = 0, busy = false, subscriptions = 0, removals = 0, runs = 0, registrations = 0, deferred = false;
  const app = {currentState:'active', addEventListener:(_, callback) => {appChange = callback; return {remove(){}};}};
  const deps = {
    react: {useEffect: callback => {cleanup = callback();}},
    'react-native': {Platform:{OS:'ios'}, AppState:app},
    'expo-media-library': {
      getPermissionsAsync:async()=> deferred ? new Promise(resolve=>{resolvePermission=resolve;}) : permission,
      addListener:callback=> {subscriptions++; mediaChange=callback; return {remove(){removals++;}};},
    },
    './albumMaintenance': {pruneAlbumTransfers:async()=>{prunes++},maintainAlbum:async()=>{runs++;}, pauseAlbumMaintenance:async()=>{}, wakeAlbumMaintenance:()=>{}},
    './albumLibrary': {recordAlbumChanges:async()=>{}},
    './automation': {activateAutomation:async()=>{registrations++;return true;}, isAlbumSyncRunning:()=>busy},
    '../login/loginSession': {DEVICE_LOCAL:'guest'},
  };
  const box={exports:{},require:name=>{assert.ok(name in deps,name);return deps[name];},setInterval:fn=>{tick=fn;return 1;},clearInterval:()=>{}};
  vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/useAlbumMaintenance.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,box);
  return {
    setBusy:()=>{busy=true;},get prunes(){return prunes;},
    start:()=>box.exports.useAlbumMaintenance(null,true),
    flush:()=>new Promise(resolve=>setImmediate(resolve)),
    setPermission:value=>{permission=value;}, tick:()=>tick(), cleanup:()=>cleanup(),
    foreground:()=>{app.currentState='active';appChange('active');}, change:()=>mediaChange({}),
    defer:()=>{deferred=true;}, resolve:value=>resolvePermission(value),
    get subscriptions(){return subscriptions;},get removals(){return removals;},get runs(){return runs;},get registrations(){return registrations;},
  };
}
test('fresh opening never observes or reads album contents before consent',async()=>{
  const h=harness();h.start();await h.flush();h.tick();await h.flush();
  assert.equal(h.subscriptions,0);assert.equal(h.runs,0);assert.equal(h.registrations,0);h.cleanup();
});
for (const permission of [{status:'granted',granted:true,accessPrivileges:'all'},{status:'granted',granted:false,accessPrivileges:'limited'}]) {
  test(`${permission.accessPrivileges} consent starts observation and maintenance without device binding`,async()=>{
    const h=harness();h.start();await h.flush();h.setPermission(permission);h.foreground();await h.flush();
    assert.equal(h.subscriptions,1);assert.equal(h.runs,1);assert.equal(h.registrations,1);
    h.tick();await h.flush();assert.equal(h.subscriptions,1);
    h.change();await h.flush();assert.equal(h.runs,3);h.cleanup();assert.equal(h.removals,1);
  });
}
test('revocation detaches observation but still reconciles removed authorization',async()=>{
  const h=harness({status:'granted',granted:true});h.start();await h.flush();
  h.setPermission({status:'denied',granted:false});h.foreground();await h.flush();
  assert.equal(h.removals,1);assert.equal(h.runs,2);assert.equal(h.registrations,1);h.cleanup();assert.equal(h.removals,1);
});
test('a late permission result cannot register an observer after unmount',async()=>{
  const h=harness();h.defer();h.start();await h.flush();h.cleanup();h.resolve({status:'granted',granted:true});await h.flush();
  assert.equal(h.subscriptions,0);assert.equal(h.runs,0);
});

test('returning to the foreground and changing photo access both prune pending transfers even during display work',async()=>{
 const h=harness({status:'granted',granted:true});h.start();await h.flush();h.setBusy();
 h.change();await h.flush();h.setPermission({status:'denied',granted:false});h.foreground();await h.flush();
 assert.equal(h.prunes,3);assert.equal(h.runs,1);h.cleanup();
});
