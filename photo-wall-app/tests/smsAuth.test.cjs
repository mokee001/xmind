const {test}=require('node:test');const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function load(fetch=async()=>{}){const box={exports:{},Date,Math,Number,AbortController,setTimeout,clearTimeout,fetch,Error,require:n=>({
 '../device/provisioningSession':{provisionApiBase:'https://api.example.com'},'./phoneNumber':{isValidPhone:p=>/^1[3-9]\d{9}$/.test(p)}
})[n]};vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/login/smsAuth.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,box);return box.exports;}
const verified=(phone='13800138000')=>({phone,user_id:'user',access_token:'a'.repeat(43),account_token:'b'.repeat(43),expires_at:Date.now()/1000+86400});
test('any six digits including old demo code must be verified by server',async()=>{
 const mod=load(),calls=[];const auth=mod.createSmsAuth(async(path,data)=>{calls.push({path,data});if(path.endsWith('/send'))return{challenge_id:'challenge',resend_after:60,expires_in:300};throw new mod.LoginError('验证码不正确',400);});
 await auth.send('13800138000');await assert.rejects(auth.verify('13800138000','888888'),/不正确/);assert.equal(calls[1].data.code,'888888');
});
test('60 second resend uses server cooldown and changes request id afterwards',async()=>{
 let now=100000;const calls=[];const auth=load().createSmsAuth(async(path,data)=>{calls.push(data);return{challenge_id:'challenge',resend_after:60,expires_in:300}},()=>now);
 await auth.send('13800138000');await assert.rejects(auth.send('13800138000'),/倒计时/);now+=61000;await auth.send('13800138000');assert.notEqual(calls[0].request_id,calls[1].request_id);
});
test('lost send response reuses request id instead of sending extra SMS',async()=>{
 const ids=[];const auth=load().createSmsAuth(async(path,data)=>{ids.push(data.request_id);throw Error('offline')});
 await assert.rejects(auth.send('13800138000'));await assert.rejects(auth.send('13800138000'));assert.equal(ids[0],ids[1]);
});
test('successful verification consumes challenge and returns actual account session',async()=>{
 const auth=load().createSmsAuth(async path=>path.endsWith('/send')?{challenge_id:'challenge',resend_after:60,expires_in:300}:verified());
 await auth.send('13800138000');const s=await auth.verify('13800138000','137942');assert.equal(s.version,2);assert.equal(s.accountToken,'b'.repeat(43));await assert.rejects(auth.verify('13800138000','137942'),/先获取/);
});
test('malformed response or mismatching verified phone cannot create a local login',async()=>{
 const mod=load();assert.throws(()=>mod.parseLoginSession({phone:'13800138000'},'13800138000'),/不完整/);assert.throws(()=>mod.parseLoginSession(verified('13900139000'),'13800138000'),/不完整/);
});
test('request uses HTTPS POST and keeps OTP and tokens out of URL',async()=>{
 let seen;const mod=load(async(url,options)=>{seen={url,options};return{ok:true,json:async()=>({ok:true})}});
 await mod.authRequest('/api/auth/sms/verify',{phone:'13800138000',code:'137942'},'token');assert.equal(seen.url,'https://api.example.com/api/auth/sms/verify');assert.equal(seen.options.method,'POST');assert.equal(seen.options.headers.Authorization,'Bearer token');
});
test('backend provider failure is surfaced and cannot fall back to demo login',async()=>{
 const mod=load(async()=>({ok:false,status:503,json:async()=>({error:'短信登录尚未配置完成',code:'sms_not_configured'})}));
 await assert.rejects(mod.authRequest('/api/auth/sms/send',{phone:'13800138000'}),e=>e.status===503&&e.code==='sms_not_configured');
});
test('server cooldown survives a failed resend and is isolated by phone',async()=>{
 let now=100000,calls=0;const mod=load();const auth=mod.createSmsAuth(async()=>{calls++;throw new mod.LoginError('稍后重发',429,'sms_rate_limit',60)},()=>now);
 await assert.rejects(auth.send('13800138000'));assert.equal(auth.resendAt('13800138000'),160000);assert.equal(auth.resendAt('13900139000'),0);
 now+=31000;await assert.rejects(auth.send('13800138000'),e=>e.retryAfter===29);assert.equal(calls,1);
 now+=30000;await assert.rejects(auth.send('13800138000'));assert.equal(calls,2);
});
test('concurrent submit and resend never create parallel requests',async()=>{
 let release,calls=0;const gate=new Promise(r=>release=r),mod=load();const auth=mod.createSmsAuth(async path=>{calls++;await gate;return path.endsWith('/send')?{challenge_id:'challenge',resend_after:60,expires_in:300}:verified()});
 const sending=auth.send('13800138000');await assert.rejects(auth.send('13800138000'),/正在发送/);assert.equal(calls,1);release();await sending;
 const verifying=auth.verify('13800138000','137942');await assert.rejects(auth.verify('13800138000','137942'),/正在核验/);await verifying;assert.equal(calls,2);
});
