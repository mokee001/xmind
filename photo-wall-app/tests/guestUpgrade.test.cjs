const {test}=require('node:test'),assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function fixture({token='guest',device='E590',networkError=false,consent=false,mergeError=false}={}) {
 const files={'source/history.json':JSON.stringify({records:[{id:'one',uri:'source/image.jpg'}]}),'source/image.jpg':'photo','source/automation.json':'{"completed":1,"draft":{"uri":"source/image.jpg"}}','source/recognized.json':'{"seen":{"a":1}}'};
 let deleted=0,merged=0,requests=0,cleared=0; const secure={};
 const binding={deviceId:'E590',accountToken:'guest',apiBase:'https://test'};
 const deps={
 'expo-secure-store':{getItemAsync:async k=>secure[k]||null,deleteItemAsync:async k=>{delete secure[k]},setItemAsync:async(k,v)=>{secure[k]=v}},
 './smsAuth':{authRequest:async()=>{requests++;if(mergeError)throw Error('offline');return {merged:true}}},
 '../display/automation':{isAlbumSyncRunning:()=>false},
 '../display/albumMaintenance':{pauseAlbumMaintenance:async()=>{}},
 'expo-file-system/legacy':{readDirectoryAsync:async dir=>Object.keys(files).filter(k=>k.startsWith(dir)).map(k=>k.slice(dir.length)),getInfoAsync:async p=>({exists:p in files}),copyAsync:async({from,to})=>files[to]=files[from],readAsStringAsync:async p=>files[p],writeAsStringAsync:async(p,v)=>files[p]=v},
 './loginSession':{DEVICE_LOCAL:'device-local'},
 '../display/displayStorage':{loadAccountCredential:async()=>binding,loadBinding:async()=>binding,saveBinding:async()=>{},ledgerDirectory:async p=>p==='device-local'?'source/':'target/',loadLedger:async dir=>files[dir+'history.json']?JSON.parse(files[dir+'history.json']):{records:[]},removeBinding:async()=>deleted++,removeAccountCredential:async()=>deleted++},
 '../display/restoreBinding':{restoreCloudBinding:async()=>{if(networkError)throw Error('offline');return {...binding,deviceId:device}}},
 '../home/localHistory':{mergeGuestHistory:async()=>merged++,clearGuestHistory:async()=>cleared++}
 };
 const box={exports:{},require:n=>deps[n],Error,JSON};vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/login/guestUpgrade.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2020}}).outputText,box);
 return {files,secure,get requests(){return requests},get cleared(){return cleared},get deleted(){return deleted},get merged(){return merged},run:()=>box.exports.completeGuestUpgrade({phone:'new',accountToken:token,apiBase:'https://test',userId:'member'},consent)};
}
test('verified ownership keeps upload journal and rewrites local preview paths',async()=>{const f=fixture();assert.equal(await f.run(),true);assert.equal(JSON.parse(f.files['target/history.json']).records[0].uri,'target/image.jpg');assert.equal(JSON.parse(f.files['target/automation.json']).draft.uri,'target/image.jpg');assert.equal(f.files['target/recognized.json'],'{"seen":{"a":1}}');assert.equal(f.deleted,2);assert.equal(f.merged,1)});
test('different accounts never transfer local credentials or photos',async()=>{const f=fixture({token:'other'});assert.equal(await f.run(),false);assert.equal(f.deleted,0);assert.equal(f.merged,0);assert.equal(f.files['target/image.jpg'],undefined)});
for(const options of [{networkError:true},{device:'OTHER'}])test('unconfirmed ownership preserves guest state '+JSON.stringify(options),async()=>{const f=fixture(options);await assert.rejects(f.run());assert.equal(f.deleted,0);assert.equal(f.merged,0)});

test('explicit consent links existing account then clears guest ownership',async()=>{const f=fixture({token:'member',consent:true});assert.equal(await f.run(),true);assert.equal(f.requests,1);assert.equal(f.deleted,2);assert.equal(f.cleared,1);assert.deepEqual(f.secure,{})});
test('failed cloud merge retains consent for retry and all guest state',async()=>{const f=fixture({token:'member',consent:true,mergeError:true});await assert.rejects(f.run());assert.equal(f.requests,1);assert.equal(f.deleted,0);assert.equal(f.cleared,0);assert.equal(f.secure['echo.guest-upgrade.member'],'guest')});
