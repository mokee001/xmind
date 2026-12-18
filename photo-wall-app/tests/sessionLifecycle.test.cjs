const {test}=require('node:test');const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function fixture(){let saved={phone:'13800138000',accessToken:'original'},error,gate;let calls=0,clears=0;const exports={};class LoginError extends Error{constructor(status){super('login');this.status=status}}
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/login/sessionLifecycle.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2022}}).outputText,{exports,require:n=>({
 './smsAuth':{LoginError,authRequest:async()=>{calls++;if(gate)await gate;if(error)throw error;return{refreshed:true}},parseLoginSession:(data,phone)=>({...saved,...data,phone})},
 './loginSession':{loadLoginSession:async()=>saved,rememberLogin:async s=>{saved=s},clearLogin:async()=>{saved=null;clears++}}
 })[n]});return{exports,LoginError,get saved(){return saved},set saved(x){saved=x},get clears(){return clears},get calls(){return calls},set error(e){error=e},set gate(g){gate=g}};
}
test('offline refresh retains saved login',async()=>{const f=fixture();f.error=Error('offline');assert.equal(await f.exports.refreshLoginSession(),true);assert.equal(f.saved.accessToken,'original');});
test('explicit server session expiry clears only that session',async()=>{const f=fixture();f.error=new f.LoginError(401);assert.equal(await f.exports.refreshLoginSession(),false);assert.equal(f.saved,null);});
test('late refresh cannot restore session after logout',async()=>{const f=fixture();let release;f.gate=new Promise(r=>release=r);const work=f.exports.refreshLoginSession();while(!f.calls)await new Promise(r=>setImmediate(r));f.saved=null;release();assert.equal(await work,false);assert.equal(f.saved,null);});
test('server rejection for old session never clears a newer account login',async()=>{const f=fixture();let release;f.gate=new Promise(r=>release=r);f.error=new f.LoginError(401);const work=f.exports.refreshLoginSession();while(!f.calls)await new Promise(r=>setImmediate(r));f.saved={phone:'13900139000',accessToken:'new'};release();assert.equal(await work,true);assert.equal(f.saved.accessToken,'new');assert.equal(f.clears,0);});
