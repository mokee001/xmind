const {test}=require('node:test'), assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function load(path,deps={}){const box={exports:{},require:n=>deps[n]};vm.runInNewContext(ts.transpileModule(fs.readFileSync(path,'utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,box);return box.exports;}
const recovery=load('src/display/displayRecovery.ts');
const status=load('src/display/displayStatus.ts',{'./displayRecovery':recovery});
const check=load('src/device/deviceCheck.ts');
test('generic server failures do not imply phone offline or device powered off',()=>{
 assert.equal(recovery.displayIssue(new Error('Network request failed')),'service');
 assert.equal(recovery.displayIssue({code:'phone_offline'}),'phone_offline');
 assert.equal(recovery.displayIssue({code:'device_wifi_disconnected'}),'device_network');
 assert.equal(recovery.displayIssue({code:'device_offline'}),'device_unreachable');
});
test('transient recovery has a fixed budget, and no raw diagnostic is shown',()=>{
 const task={state:'active',deadlineAt:600000};
 let patch=recovery.recoveryPatch(task,new Error('500 debug token'),false,1000);
 assert.equal(patch.state,'failed');assert.equal(patch.detail,'这次未完成，请重试');
 patch=recovery.recoveryPatch(task,new Error('Network request failed'),false,1000);assert.equal(patch.state,'active');
 patch=recovery.recoveryPatch({...task,...patch},new Error('Network request failed'),false,47000);assert.equal(patch.state,'failed');
 assert.equal(patch.recoveryUntil,46000);
});
test('all legacy stop states map to a user action, never a query or pause button',()=>{
 for(const state of ['paused','uncertain','failed']) {
  const label=status.displayButtonLabel({phase:'idle',task:{state}});assert.equal(label,'重试投屏');
 }
 for(const phase of ['syncing','generating','sending','refreshing']) assert.doesNotMatch(status.displayButtonLabel({phase}),/暂停|查询|失败/);
});
test('no response is unknown, not proof of Wi-Fi loss or power off',()=>{
 const result=check.deviceCheckResult({network:'available'}, {connected:false,confirmedHere:true});
 assert.equal(result.connection,'暂未连接');assert.equal(result.network,'去连接网络 ›');assert.equal(result.ready,false);
 assert.doesNotMatch(JSON.stringify(result),/已关机|设备离线/);
});
test('live Wi-Fi and cloud reports are separate; online does not require Bluetooth',()=>{
 assert.equal(check.deviceCheckResult({network:'available'}, {connected:true,wifiConnected:false}).network,'Echo未连接网络，去连接 ›');
 assert.equal(check.deviceCheckResult({network:'available'}, {connected:true,wifiConnected:true,cloudConnected:false}).ready,false);
 assert.equal(check.deviceCheckResult({network:'available'}, {connected:false,cloudConnected:true}).ready,true);
 assert.equal(check.deviceCheckResult({network:'available'}, {connected:true,wifiConnected:false,cloudConnected:true}).network,'Echo已连接网络，去更换网络 ›');
});

test('a recent authenticated device poll works without Bluetooth; old and future polls remain unknown',()=>{
 const now=100000;
 const recent=check.deviceCheckResult({network:'available',power:'off'}, undefined, {last_seen:90}, now);
 assert.equal(recent.ready,true);assert.equal(recent.network,'Echo已连接网络，去更换网络 ›');
 for(const last_seen of [0,69,101,NaN,Infinity]) {
  const result=check.deviceCheckResult({network:'available'}, undefined, {last_seen}, now);
  assert.equal(result.ready,false);assert.equal(result.network,'去连接网络 ›');
 }
 assert.equal(check.deviceCheckResult({network:'available'}, {connected:true,wifiConnected:false}, {last_seen:90}, now).ready,false);
});

test('network change is available with Wi-Fi even when cloud is unreachable',()=>{
 const result=check.deviceCheckResult({network:'available'}, {connected:true,wifiConnected:true,cloudConnected:false});
 assert.equal(result.network,'Echo已连接网络，去更换网络 ›');
 assert.equal(result.power,'设备已开机');assert.equal(result.ready,false);
});
test('missing firmware telemetry offers setup without inventing disconnection',()=>{
 const result=check.deviceCheckResult({network:'available'}, {connected:true,confirmedHere:true});
 assert.equal(result.network,'去连接网络 ›');assert.equal(result.power,'设备已开机');
 assert.doesNotMatch(result.network,/未连接|暂未确认/);
});
