const {test}=require('node:test'); const assert=require('node:assert/strict');
const fs=require('node:fs');const vm=require('node:vm');const ts=require(process.cwd()+'/node_modules/typescript');
const out=ts.transpileModule(fs.readFileSync('src/device/provisioningSession.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}});
const feedback={exports:{}};vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/feedback/toastMessage.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,feedback);
const box={exports:{},process,Error,AbortController,setTimeout,clearTimeout,require:(name)=>{if(name==='../feedback/toastMessage')return feedback.exports;throw Error(name)}};vm.runInNewContext(out.outputText,box);
const {ProvisioningSession}=box.exports;
function fixture(){let event,found; const calls=[];const device={deviceId:'real-device',deviceName:'PhotoWall-123'};const network={ssid:'Actual Network',secure:true,signalStrength:-45};const t={
 startDeviceDiscovery:async cb=>{found=cb},stopDeviceDiscovery:async()=>{},cancelProvisioning:async()=>calls.push('cancel'),disconnectProvisioning:async()=>calls.push('disconnect'),
 subscribeProvisionStatus:cb=>{event=cb;return()=>{}},connectProvisioningDevice:async()=>device,scanWifiNetworks:async()=>[network],provisionWifi:async opts=>calls.push(opts)
};const errors=[];const s=new ProvisioningSession(t,()=>{},e=>errors.push(e));return {s,t,calls,errors,device,network,find:(item=device)=>found(item),event:e=>event(e)};}
test('no fabricated devices; real networks; wait for confirmed device result',async()=>{const f=fixture();await f.s.start();assert.equal(f.s.state.devices.length,0);f.find();await f.s.pair();assert.equal(f.s.state.networks[0].ssid,'Actual Network');await f.s.connect(f.network,'test-only-password');assert.equal(f.s.state.stage,'connecting');f.event({status:'connecting',message:'Cloud connecting'});assert.equal(f.s.state.stage,'connecting');f.event({status:'connected',deviceId:'real-device'});assert.equal(f.s.state.stage,'photos');await f.s.cancel();assert.ok(f.calls.includes('disconnect'));f.s.dispose();});
test('wrong password remains retryable and does not authorize photos',async()=>{const f=fixture();await f.s.start();f.find();await f.s.pair();await f.s.connect(f.network,'wrong-test');f.event({status:'wrong_password',message:'Wrong password'});assert.equal(f.s.state.stage,'network');assert.equal(f.errors[0],'Wi-Fi 密码错误，请重新输入');await f.s.cancel();f.s.dispose();});
test('skip during pending pairing cannot advance later',async()=>{const f=fixture();let resolve;f.t.connectProvisioningDevice=()=>new Promise(r=>resolve=r);await f.s.start();f.find();const pairing=f.s.pair();f.s.move('done');resolve(f.device);await pairing;await f.s.cancel();assert.equal(f.s.state.stage,'done');f.event({status:'connected',deviceId:'real-device'});assert.equal(f.s.state.stage,'done');f.s.dispose();});
test('scan failures never fall back to sample networks',async()=>{const f=fixture();f.t.scanWifiNetworks=async()=>{throw Error('Device offline')};await f.s.start();f.find();await f.s.pair();assert.equal(f.s.state.networks.length,0);assert.equal(f.s.state.scanningWifi,false);assert.equal(f.s.state.error,'网络连接中断，请联网后重试');await f.s.cancel();f.s.dispose();});
test('another device success cannot finish this flow',async()=>{const f=fixture();await f.s.start();f.find();await f.s.pair();await f.s.connect(f.network,'test-only');f.event({status:'connected',deviceId:'other-device'});assert.equal(f.s.state.stage,'device');assert.ok(f.s.state.error);await f.s.cancel();f.s.dispose();});

test('repeat advertisements preserve page order and pair the selected device',async()=>{
 const f=fixture();await f.s.start();
 const first={...f.device,signalStrength:-70};
 const second={deviceId:'second-device',deviceName:'Echo second',signalStrength:-80};
 f.find(first);f.find(second);f.s.select(second);
 f.find({...second,signalStrength:-20});f.find({...first,signalStrength:-10});
 assert.equal(f.s.state.devices[0].deviceId,first.deviceId);
 assert.equal(f.s.state.devices[1].deviceId,second.deviceId);
 assert.equal(f.s.state.selected.deviceId,second.deviceId);
 assert.equal(f.s.state.selected.signalStrength,-20);
 let pairedId;f.t.connectProvisioningDevice=async id=>{pairedId=id;return second};
 await f.s.pair();assert.equal(pairedId,second.deviceId);
 await f.s.cancel();f.s.dispose();
});
test('physical confirmation status is available for task-specific guidance',async()=>{
 const f=fixture();await f.s.start();f.find();
 let finish;f.t.connectProvisioningDevice=()=>new Promise(resolve=>finish=resolve);
 const pairing=f.s.pair();f.event({status:'awaiting_confirmation',message:'Hold BOOT'});
 assert.equal(f.s.state.stage,'pairing');assert.equal(f.s.state.status,'awaiting_confirmation');
 finish(f.device);await pairing;await f.s.cancel();f.s.dispose();
});
test('Wi-Fi success must wait for account binding before photo authorization', async()=>{
 const f=fixture();let resolveBinding;let bound;
 const s=new ProvisioningSession(f.t,()=>{},()=>{},(device)=>{bound=device;return new Promise(resolve=>resolveBinding=resolve)});
 await s.start();f.find();await s.pair();await s.connect(f.network,'password');
 f.event({status:'connected',deviceId:f.device.deviceId});assert.equal(s.state.stage,'binding');assert.equal(bound.deviceId,f.device.deviceId);
 resolveBinding();await new Promise(resolve=>setImmediate(resolve));assert.equal(s.state.stage,'photos');s.dispose();
});
test('binding failure does not become a successful device connection', async()=>{
 const f=fixture();const s=new ProvisioningSession(f.t,()=>{},()=>{},async()=>{throw Error('Cloud binding rejected')});
 await s.start();f.find();await s.pair();await s.connect(f.network,'password');f.event({status:'connected',deviceId:f.device.deviceId});
 await new Promise(resolve=>setImmediate(resolve));assert.equal(s.state.stage,'binding');assert.equal(s.state.error,'操作未完成，请重试');s.dispose();
});
test('leaving a pending binding prevents stale completion from reopening onboarding', async()=>{
 const f=fixture();let finish;let signal;const s=new ProvisioningSession(f.t,()=>{},()=>{},(_,sig)=>{signal=sig;return new Promise(r=>finish=r)});
 await s.start();f.find();await s.pair();await s.connect(f.network,'password');f.event({status:'connected',deviceId:f.device.deviceId});s.move('done');
 assert.equal(signal.aborted,true);finish();await new Promise(resolve=>setImmediate(resolve));assert.equal(s.state.stage,'done');s.dispose();
});

test('cloud registration failure ends loading immediately without claiming Wi-Fi success as binding',async()=>{
 const f=fixture();await f.s.start();f.find();await f.s.pair();await f.s.connect(f.network,'test-only');
 f.event({status:'connecting',message:'Wi-Fi 已连接，正在连接 PhotoWall 服务'});
 assert.equal(f.s.state.stage,'connecting');assert.match(f.s.state.message,/Wi-Fi 已连接/);
 f.event({status:'cloud_unreachable',message:'PhotoWall 服务暂时不可用'});
 assert.equal(f.s.state.stage,'network');assert.equal(f.errors.length,1);assert.match(f.errors[0],/Wi-Fi 已连接.*云端/);
 f.event({status:'connected',deviceId:f.device.deviceId});assert.equal(f.s.state.stage,'network');
 await f.s.cancel();f.s.dispose();
});

test('scan expiry ignores late advertisements and does not overwrite permission failures', async () => {
 let expire;
 const box = { exports: {}, require: () => feedback.exports, process, Error, AbortController, setTimeout: cb => { expire = cb; return 1; }, clearTimeout: () => {} };
 vm.runInNewContext(out.outputText, box);
 const f = fixture();
 const session = new box.exports.ProvisioningSession(f.t, () => {}, () => {});
 await session.start();
 expire();
 assert.match(session.state.error, /未发现设备/);
 f.find();
 assert.equal(session.state.stage, 'scanning');
 assert.equal(session.state.devices.length, 0);
 await session.start();
 session.state.error = '请在系统设置中允许 App 使用蓝牙';
 expire();
 assert.match(session.state.error, /允许 App/);
 await session.cancel(); session.dispose();
});

test('a single system-connected frame resumes authenticated pairing and real Wi-Fi scan', async()=>{
 const f=fixture(); f.t.getSystemConnectedDevices=async()=>[f.device];
 let paired=0; f.t.connectProvisioningDevice=async id=>{assert.equal(id,f.device.deviceId);paired++;return f.device};
 await f.s.start();assert.equal(paired,1);assert.equal(f.s.state.stage,'network');assert.equal(f.s.state.networks[0].ssid,f.network.ssid);await f.s.cancel();
});
test('multiple system-connected frames require a user selection', async()=>{
 const f=fixture();f.t.getSystemConnectedDevices=async()=>[f.device,{...f.device,deviceId:'other'}];
 let paired=false;f.t.connectProvisioningDevice=async()=>{paired=true;return f.device};
 await f.s.start();assert.equal(f.s.state.stage,'device');assert.equal(paired,false);assert.equal(f.s.state.devices.length,2);await f.s.cancel();
});
test('system pairing alone never grants access to Wi-Fi without verified provisioning services', async()=>{
 const f=fixture();f.t.getSystemConnectedDevices=async()=>[f.device];f.t.connectProvisioningDevice=async()=>{throw Error('设备安全配对未完成')};
 await f.s.start();assert.equal(f.s.state.stage,'device');assert.equal(f.s.state.networks.length,0);assert.match(f.s.state.error,/安全配对/);await f.s.cancel();
});
test('leaving while retrieving a system connection cannot reopen pairing',async()=>{
 const f=fixture();let resolve;f.t.getSystemConnectedDevices=()=>new Promise(r=>resolve=r);
 const start=f.s.start();while(!resolve) await new Promise(r=>setImmediate(r));f.s.move('done');resolve([f.device]);await start;assert.equal(f.s.state.stage,'done');await f.s.cancel();
});

test('late cloud failure cannot overwrite a confirmed device while binding',async()=>{
 const f=fixture();let resolveBinding;const errors=[];
 const s=new ProvisioningSession(f.t,()=>{},m=>errors.push(m),()=>new Promise(resolve=>resolveBinding=resolve));
 await s.start();f.find();await s.pair();await s.connect(f.network,'test-password');
 f.event({status:'connected',deviceId:f.device.deviceId});
 f.event({status:'cloud_unreachable',message:'stale error'});
 assert.equal(s.state.stage,'binding');assert.equal(errors.length,0);
 resolveBinding();await new Promise(resolve=>setImmediate(resolve));s.dispose();
});

test('help retry invalidates an in-flight pairing before starting a fresh search', async()=>{
 const f=fixture();let finish;let scans=0;
 const discover=f.t.startDeviceDiscovery;
 f.t.startDeviceDiscovery=async(...args)=>{scans++;return discover(...args)};
 f.t.connectProvisioningDevice=()=>new Promise(resolve=>finish=resolve);
 await f.s.start();f.find();const pairing=f.s.pair();
 const retry=f.s.start();
 assert.equal(f.s.state.stage,'scanning');assert.equal(f.s.state.selected,null);
 assert.equal(f.s.state.devices.length,0);
 finish(f.device);await pairing;await retry;
 assert.equal(scans,2);assert.equal(f.s.state.stage,'scanning');
 assert.equal(f.s.state.networks.length,0);
 f.find();assert.equal(f.s.state.stage,'device');
 await f.s.cancel();f.s.dispose();
});
test('help retry clears Wi-Fi state and ignores the old connection result',async()=>{
 const f=fixture();await f.s.start();f.find();await f.s.pair();
 await f.s.connect(f.network,'test-only');
 const oldEvent=f.event;
 // Capture the actual old subscription before start installs its replacement.
 f.t.subscribeProvisionStatus=()=>()=>{};
 await f.s.start();oldEvent({status:'connected',deviceId:f.device.deviceId});
 assert.equal(f.s.state.stage,'scanning');assert.equal(f.s.state.networks.length,0);
 assert.equal(f.s.state.selected,null);assert.equal(f.s.state.error,'');
 assert.equal(f.s.state.scanningWifi,false);
 await f.s.cancel();f.s.dispose();
});

test('network repair remains scoped to the bound device across retry and never scans Wi-Fi on another frame', async()=>{
 const f=fixture();let scans=0;f.t.scanWifiNetworks=async()=>{scans++;return []};
 const checked=[];f.t.connectProvisioningDevice=async(id,expected)=>{checked.push(expected);return {...f.device,deviceId:'wrong-frame'}};
 await f.s.start('bound-frame');f.find();await f.s.pair();
 assert.equal(scans,0);assert.match(f.s.state.error,/当前绑定的设备/);
 await f.s.start();f.find();await f.s.pair();
 assert.deepEqual(checked,['bound-frame','bound-frame']);assert.equal(scans,0);
 await f.s.cancel();f.s.dispose();
});

test('a successful empty Wi-Fi scan gives transient feedback without a persistent error message',async()=>{
 const f=fixture();f.t.scanWifiNetworks=async()=>[];
 await f.s.start();f.find();await f.s.pair();
 assert.equal(f.s.state.stage,'network');assert.equal(f.s.state.networks.length,0);
 assert.equal(f.s.state.error,'');assert.equal(f.s.state.message,'');
 assert.equal(f.errors.length,1);assert.match(f.errors[0],/未发现可用 Wi-Fi/);
 await f.s.cancel();f.s.dispose();
});

test('network change uses confirmed peripheral and enters network directly without discovery',async()=>{
 const f=fixture();const pages=[];let expected;
 f.t.getConfirmedDevice=async id=>{expected=id;return {deviceId:'transport-uuid',deviceName:'EchO',signalStrength:-50}};
 f.t.startDeviceDiscovery=async()=>assert.fail('must not rediscover paired hardware');
 f.t.connectProvisioningDevice=async(id,expectedId)=>{assert.equal(id,'transport-uuid');assert.equal(expectedId,f.device.deviceId);return f.device};
 const s=new ProvisioningSession(f.t,state=>pages.push(state.stage),()=>{});
 await s.startNetwork(f.device.deviceId);assert.equal(expected,f.device.deviceId);
 assert.equal(s.state.stage,'network');assert.equal(s.state.networks[0].ssid,f.network.ssid);
 assert.ok(pages.every(p=>p==='network'));s.dispose();await s.cancel();
});
test('network change requires original hardware identity before scanning',async()=>{
 const f=fixture();let scans=0;
 f.t.getConfirmedDevice=async()=>f.device;
 f.t.connectProvisioningDevice=async()=>({...f.device,deviceId:'other-device'});
 f.t.scanWifiNetworks=async()=>{scans++;return [f.network]};
 await f.s.startNetwork(f.device.deviceId);assert.equal(scans,0);assert.match(f.s.state.error,/不是当前绑定/);
 f.s.dispose();await f.s.cancel();
});
test('network change without a local pairing proof falls back to explicit discovery',async()=>{
 const f=fixture();f.t.getConfirmedDevice=async()=>undefined;
 await f.s.startNetwork(f.device.deviceId);assert.equal(f.s.state.stage,'scanning');
 f.find();await f.s.pair();assert.equal(f.s.state.stage,'network');f.s.dispose();await f.s.cancel();
});

test('changing a bound network does not rebind or reopen photo onboarding',async()=>{
 const f=fixture();f.t.getConfirmedDevice=async()=>f.device;
 const confirmed=[];
 const s=new ProvisioningSession(f.t,()=>{},()=>{},async()=>assert.fail('existing device must not be claimed again'),id=>confirmed.push(id));
 await s.startNetwork(f.device.deviceId);await s.connect(f.network,'test-only-password');
 assert.deepEqual(confirmed,[]);
 f.event({status:'connected',deviceId:f.device.deviceId});assert.equal(s.state.stage,'done');
 f.event({status:'connected',deviceId:f.device.deviceId});assert.deepEqual(confirmed,[f.device.deviceId]);
 await s.cancel();s.dispose();
});
test('network errors, back navigation, stale or other-device confirmations never resume a display',async()=>{
 for (const event of ['cloud_unreachable','wrong_password','timeout','cancel','other']) {
  const f=fixture();f.t.getConfirmedDevice=async()=>f.device;
  const s=new ProvisioningSession(f.t,()=>{},()=>{},undefined,()=>assert.fail('unconfirmed network'));
  await s.startNetwork(f.device.deviceId);await s.connect(f.network,'test-only-password');
  if(event==='cancel') s.move('done');
  else if(event==='other') f.event({status:'connected',deviceId:'other-id'});
  else f.event({status:event,deviceId:f.device.deviceId});
  f.event({status:'connected',deviceId:f.device.deviceId});
  await s.cancel();s.dispose();
 }
});

test('network change intent survives a help retry without claiming the device again',async()=>{
 const f=fixture();f.t.getConfirmedDevice=async()=>f.device;
 const s=new ProvisioningSession(f.t,()=>{},()=>{},async()=>assert.fail('must not rebind after retry'));
 await s.startNetwork(f.device.deviceId);await s.start();f.find();await s.pair();
 await s.connect(f.network,'test-only-password');f.event({status:'connected',deviceId:f.device.deviceId});
 assert.equal(s.state.stage,'done');await s.cancel();s.dispose();
});
