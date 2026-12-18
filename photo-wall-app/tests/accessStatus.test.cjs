const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'), vm=require('node:vm'), ts=require('typescript');
const scope={exports:{}};
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/permissions/accessStatus.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,scope);
const messages=scope.exports.accessInstructions;
const allowed={bluetooth:'allowed',power:'on',cellular:'allowed',network:'available'};
test('available and initializing states do not claim permission denial',()=>{
 assert.equal(messages(allowed).length,0);
 assert.equal(messages({bluetooth:'unknown',power:'unknown',cellular:'unknown',network:'unknown'}).length,0);
});
test('Bluetooth power and denied authorization give different remedies',()=>{
 assert.match(messages({...allowed,power:'off'})[0],/系统设置 → 蓝牙/);
 assert.match(messages({...allowed,bluetooth:'denied'})[0],/允许本 App/);
});
test('offline does not claim wireless permission was denied',()=>{
 const result=messages({...allowed,network:'unavailable'});
 assert.equal(result.length,1); assert.match(result[0],/网络不可用/);
 assert.doesNotMatch(result[0],/未授权|拒绝/);
});
test('cellular restriction with working Wi-Fi is described specifically',()=>{
 const result=messages({...allowed,cellular:'restricted'});
 assert.equal(result.length,1); assert.match(result[0],/移动数据访问受限/);
 assert.doesNotMatch(result[0],/当前网络不可用/);
});

function lifecycle() {
 let cleanup, listener, tick, reads=0;
 const timeouts=new Map(); let id=0;
 const alerts=[];
 const state={currentState:'active',addEventListener:(_,cb)=>{listener=cb;return {remove(){}};}};
 const exports={};
 const read=async()=>{reads++;return {...allowed,network:'unavailable'};};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/permissions/AppAccessCheck.tsx','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,{
  exports,AbortController,
  setTimeout:cb=>{timeouts.set(++id,cb);return id;},clearTimeout:i=>timeouts.delete(i),
  setInterval:cb=>{tick=cb;return 1;},clearInterval(){},
  fetch:()=>new Promise(()=>{}),
  require:name=>({
   './readAccess':{readAccess:async checkBluetooth=>{assert.equal(checkBluetooth,false);return read();}},
   '../components/AppDialog':{AppAlert:{alert:(...args)=>alerts.push(args)}},
   react:{useEffect:cb=>{cleanup=cb();}},
   'react-native':{Platform:{OS:'ios'},AppState:state,Alert:{alert:(...args)=>alerts.push(args)},Linking:{openSettings:async()=>{}}},
   'expo-modules-core':{requireOptionalNativeModule:()=>({getStatusAsync:read})},
   './accessStatus':{accessInstructions:messages},
   '../device/provisioningSession':{provisionApiBase:'https://example.invalid'}
  })[name]
 });
 exports.AppAccessCheck();
 return {alerts,cleanup,reads:()=>reads,change:s=>{state.currentState=s;listener(s);},tick:async()=>{tick();await new Promise(resolve=>setImmediate(resolve));}};
}
test('foreground checks recur, but dismissing a permission alert does not loop',async()=>{
 const app=lifecycle();await app.tick();assert.equal(app.alerts.length,1);
 app.alerts[0][2][0].onPress();
 app.change('inactive');app.change('active');await app.tick();assert.equal(app.alerts.length,1);
 app.change('background');await app.tick();const reads=app.reads();await app.tick();assert.equal(app.reads(),reads);
 app.change('active');await app.tick();assert.equal(app.alerts.length,2);app.cleanup();
});
