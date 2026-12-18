const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
const session=(phone='13800138000')=>({version:2,phone,userId:'verified-user',accessToken:'a'.repeat(43),accountToken:'b'.repeat(43),apiBase:'https://api.example.com',expiresAt:Date.now()+86400000});
function load(storage, fail=false, albumTransfers) {
 const exports={};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/login/loginSession.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText, {
  exports,Date,Number, require:name=>({
   'react-native':{Platform:{OS:'ios'}},
   '../../modules/local-photo-curation':{albumTransfers},
   '../device/provisioningSession':{provisionApiBase:'https://api.example.com'},
   './phoneNumber':{isValidPhone:p=>/^1[3-9]\d{9}$/.test(p)},
   'expo-secure-store':{deleteItemAsync:async k=>{if(fail)throw Error('locked');delete storage[k]},getItemAsync:async k=>{if(fail)throw Error('locked');return storage[k]},setItemAsync:async(k,v)=>{if(fail)throw Error('full');storage[k]=v}}
  })[name]
 });return exports;
}
test('new launch restores a real unexpired session without requiring device binding',async()=>{
 const disk={};await load(disk).rememberLogin(session());assert.equal(await load(disk).restoreLogin(),'13800138000');
});
test('legacy demo phone record never bypasses real SMS verification',async()=>{
 const disk={'echo.login-session.v1':JSON.stringify({version:1,phone:'13800138000'})};assert.equal(await load(disk).restoreLogin(),null);
});
test('invalid and expired real sessions do not grant local login',async()=>{
 for(const raw of ['bad','null',JSON.stringify({version:2,phone:'13800138000'}),JSON.stringify({...session(),expiresAt:Date.now()-1})])
  assert.equal(await load({'echo.login-session.v2':raw}).restoreLogin(),null);
});
test('temporary storage read failure is surfaced rather than silently logging out',async()=>{await assert.rejects(load({},true).restoreLogin(),/locked/);});
test('write failure prevents reporting login as saved',async()=>{await assert.rejects(load({},true).rememberLogin(session()),/保存失败/);});
test('explicit logout survives relaunch and another verified account can log in',async()=>{
 const disk={};const app=load(disk);await app.rememberLogin(session());await app.clearLogin();assert.equal(await load(disk).restoreLogin(),null);
 await app.rememberLogin(session('13900139000'));assert.equal(await load(disk).restoreLogin(),'13900139000');
});
test('failed local logout does not silently discard saved session',async()=>{
 const disk={};await load(disk).rememberLogin(session());await assert.rejects(load(disk,true).clearLogin(),/locked/);assert.equal(await load(disk).restoreLogin(),'13800138000');
});

test('legacy guest marker cannot bypass mandatory login',async()=>{
 const disk={};const app=load(disk);assert.equal(await app.beginDeviceSession(),'device-local');
 assert.equal(await load(disk).restoreLogin(),null);assert.equal(await app.loadLoginSession(),null);
 await app.clearLogin();assert.equal(await load(disk).restoreLogin(),null);
});
test('existing verified phone identity takes priority over device onboarding marker',async()=>{
 const disk={};const app=load(disk);await app.beginDeviceSession();await app.rememberLogin(session());
 assert.equal(await load(disk).restoreLogin(),'13800138000');
});

function destination(identity) {
 const exports={};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/navigation/sessionEntry.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,{exports,require:()=>({DEVICE_LOCAL:'device-local'})});
 return exports.sessionEntry(identity);
}
test('unauthenticated launch always opens the animation despite a saved intermediate guide page',async()=>{
 const disk={'echo.guide-progress.v1':'Device','echo.guide-completed.v1':true};
 assert.equal(destination(await load(disk).restoreLogin()).screen,'Opening');
 assert.equal(destination('device-local').screen,'Opening');
});
test('verified login restores directly to home even if photo/device guide was unfinished',async()=>{
 const disk={'echo.guide-progress.v1':'Photos','echo.guide-completed.v1':false};
 await load(disk).rememberLogin(session());
 const restored=destination(await load(disk).restoreLogin());
 assert.equal(restored.screen,'Home');assert.equal(restored.phone,'13800138000');
 await load(disk).clearLogin();
 assert.equal(destination(await load(disk).restoreLogin()).screen,'Opening');
});

test('explicit logout cancels pending photo transfers before clearing credentials',async()=>{
 const disk={}, cancelled=[];
 const app=load(disk,false,{cancel:async()=>cancelled.push(!!disk['echo.login-session.v2'])});
 await app.rememberLogin(session()); await app.clearLogin();
 assert.deepEqual(cancelled,[true]); assert.equal(await app.restoreLogin(),null);
});
