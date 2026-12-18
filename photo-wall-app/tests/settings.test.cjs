const {test}=require('node:test');const assert=require('node:assert/strict');const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function load(path,deps){const box={exports:{},require:n=>deps[n],Date,Math,JSON,Set,Error};vm.runInNewContext(ts.transpileModule(fs.readFileSync(path,'utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2020}}).outputText,box);return box.exports;}
test('preferences are scoped to account and device binding, legacy filters migrate to natural selection',async()=>{
 const store={}; const p=load('src/display/photoPreferences.ts',{'react-native':{Platform:{OS:'ios'}},'expo-secure-store':{setItemAsync:async(k,v)=>store[k]=v,getItemAsync:async k=>store[k]}});
 const binding={deviceId:'a',accountToken:'owner'};
 const value={version:2,selected:[{id:'person-p1',kind:'person',label:'人物1',filters:['p1'],count:3}]};
 await p.savePhotoPreferences('123',value,binding);
 assert.equal((await p.loadPhotoPreferences('123',binding)).selected.length,1);
 assert.equal((await p.loadPhotoPreferences('123',{...binding,accountToken:'new-owner'})).selected.length,0);
 assert.equal((await p.loadPhotoPreferences('456',binding)).selected.length,0);
 assert.equal(p.normalizePreferences({topic:'pet',color:'warm'}).selected.length,0);
 assert.equal(JSON.stringify(p.preferenceFilters(value)),'{"filters":["local_people"]}');
});
function unbindHarness(){let receipt,removed=0,reads=0,fail=true;const calls=[];const binding={deviceId:'a',bindingId:'binding-old',accountToken:'test',apiBase:'https://test'};
 const module=load('src/display/unbindDevice.ts',{
 'expo-secure-store':{getItemAsync:async()=>receipt,setItemAsync:async(k,v)=>receipt=v},
 './displayStorage':{removeBinding:async()=>removed++},
 './displayApi':{headers:()=>({}),readDevice:async()=>{reads++;return{binding_id:'binding-old'}},api:async(base,path,options)=>{if(options.method!=='DELETE')return{devices:[]};calls.push(options);if(fail)throw Error('timeout');return{device_id:'a',removed:true}}},
 });return{run:()=>module.unbindDevice('1',binding),calls,get removed(){return removed},get reads(){return reads},succeed(){fail=false}};
}
test('failed unbind keeps local binding and retries the exact original binding receipt',async()=>{
 const h=unbindHarness();await assert.rejects(h.run(),/timeout/);assert.equal(h.removed,0);h.succeed();await h.run();assert.equal(h.removed,1);assert.equal(h.reads,1);assert.deepEqual(h.calls[0].headers,h.calls[1].headers);assert.equal(h.calls[1].headers['X-Device-Binding'],'binding-old');
});
test('avatar is copied out of picker cache and profile remains account scoped',async()=>{
 const store={},copies=[];const p=load('src/home/profileStorage.ts',{
 'react-native':{Platform:{OS:'ios'}},'expo-secure-store':{getItemAsync:async k=>store[k],setItemAsync:async(k,v)=>store[k]=v},
 'expo-file-system/legacy':{documentDirectory:'file:///documents/',getInfoAsync:async()=>({exists:true}),makeDirectoryAsync:async()=>{},copyAsync:async args=>copies.push(args)}
 });
 const avatar=await p.keepAvatar('file:///picker/temp.jpg');assert.ok(avatar.startsWith('file:///documents/profile-avatars/'));assert.equal(copies[0].from,'file:///picker/temp.jpg');
 await p.saveProfile('123',{nickname:'新昵称',avatar});assert.equal((await p.loadProfile('123')).avatar,avatar);assert.equal(await p.loadProfile('456'),null);
});

test('system album preferences persist stable ids without invented recognition filters',()=>{
 const p=load('src/display/photoPreferences.ts',{'react-native':{Platform:{OS:'ios'}},'expo-secure-store':{}});
 const value={version:2,selected:[{id:'local-album',kind:'album',label:'旅行',filters:[],count:20}]};
 assert.equal(p.normalizePreferences(value).selected.length,1);
 assert.equal(JSON.stringify(p.preferenceSources(value)),'["album:local-album"]');
 assert.equal(JSON.stringify(p.preferenceFilters(value)),'{"filters":[]}');
});

test('picked collections coexist with live albums without falling back to all',()=>{
 const p=load('src/display/photoPreferences.ts',{'react-native':{Platform:{OS:'ios'}},'expo-secure-store':{}});
 const value={version:2,selected:[{id:'picked-a',kind:'collection',label:'系统选择',filters:[],count:12},{id:'favorites',kind:'album',label:'个人收藏',filters:[],count:20}]};
 assert.equal(p.normalizePreferences(value).selected.length,2);
 assert.equal(JSON.stringify(p.preferenceSources(value)),'["album:favorites","picked:picked-a"]');
 assert.equal(JSON.stringify(p.preferenceFilters(value)),'{"filters":[]}');
});

test('missing or relocated avatar restores a valid default without a stale URI',async()=>{
 const store={};let exists=false;
 const p=load('src/home/profileStorage.ts',{'react-native':{Platform:{OS:'ios'}},'expo-secure-store':{getItemAsync:async k=>store[k],setItemAsync:async(k,v)=>store[k]=v},'expo-file-system/legacy':{documentDirectory:'file:///new/',getInfoAsync:async()=>({exists})}});
 await p.saveProfile('123',{nickname:'Test',avatar:'file:///old/profile-avatars/avatar.jpg'});
 assert.equal((await p.loadProfile('123')).avatar,undefined);
 exists=true;assert.equal((await p.loadProfile('123')).avatar,'file:///new/profile-avatars/avatar.jpg');
});
