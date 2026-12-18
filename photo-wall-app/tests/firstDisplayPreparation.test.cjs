const {test}=require('node:test');const assert=require('node:assert/strict');const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function fixture(){
 const files={};const state={granted:true,missing:false,rendered:0,analyzed:0,phase:'active',sampleCount:12,candidates:null,rejected:false,version:1};
 let ticks=0;
 const deps={
 './displayTiming':{timingNow:()=>ticks+=10,newTimingId:()=> 'preparation-trace'},
 'react-native':{Platform:{OS:'ios'},AppState:{get currentState(){return state.phase}}},
 'expo-media-library':{SortBy:{creationTime:'created'},getPermissionsAsync:async()=>({granted:state.granted,accessPrivileges:state.granted?'all':'none'}),getAssetInfoAsync:async id=>{if(state.missing)throw Error('removed');return{localUri:'file:///photo-'+id+'.jpg',modificationTime:state.version}},getAssetsAsync:async()=>({assets:Array.from({length:12},(_,i)=>({id:String(i)})),hasNextPage:false})},
 'expo-file-system/legacy':{cacheDirectory:'file:///cache/',getInfoAsync:async p=>({exists:p in files}),readAsStringAsync:async p=>files[p],writeAsStringAsync:async(p,v)=>files[p]=v,makeDirectoryAsync:async()=>{},deleteAsync:async p=>{for(const k of Object.keys(files))if(k.startsWith(p))delete files[k]},copyAsync:async({to})=>files[to]='image'},
 'expo-asset':{Asset:{fromModule:()=>({localUri:'file:///asset',downloadAsync:async()=>{}})}},
 '../../modules/local-photo-curation':{reviewUploadPhoto:async uri=>({policy:'apple-photo-review-v1',state:state.rejected?'rejected':'passed',categories:['daily'],uri:uri+'.reviewed'}),firstDisplayAssetIds:async()=>Array.from({length:state.sampleCount},(_,i)=>String(i)),curateLocalPhotos:async ids=>{state.analyzed++;return{candidates:state.candidates?state.candidates(ids):Array.from({length:12},(_,i)=>({id:String(i),category:i<6?'people':'nature'}))}},renderFirstDisplay:async ids=>{assert.equal(ids.length,8);assert.equal(new Set(ids).size,8);assert.ok(ids.every(id=>id.includes('reviewed-')));state.rendered++;return'file:///temp.jpg'}}
 };
 deps['./firstDisplaySelection']=require('./loadFirstSelection.cjs');
 deps['../photoReview.cjs']=require('../src/photoReview.cjs');
 const box={exports:{},require:n=>n.startsWith('../../assets/')?{}:deps[n],Map,Set,Date,JSON,Error};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/firstDisplayPreparation.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2020}}).outputText,box);
 return{state,files,run:()=>box.exports.prepareFirstDisplay('test-account'),cancel:()=>box.exports.cancelFirstDisplayPreparation('test-account')};
}
test('prepares a complete image with no device or network credentials and reuses it',async()=>{const h=fixture();const a=await h.run();const b=await h.run();assert.equal(a.uri,b.uri);assert.equal(a.timing.id,b.timing.id);assert.ok(a.timing.selectionMs>0);assert.ok(a.timing.renderMs>0);assert.equal(h.state.rendered,1);assert.equal(h.state.analyzed,1)});
test('concurrent preparation and binding consumer share one render',async()=>{const h=fixture();await Promise.all([h.run(),h.run()]);assert.equal(h.state.rendered,1)});
test('permission denied does not inspect or render',async()=>{const h=fixture();h.state.granted=false;await assert.rejects(h.run(),/权限/);assert.equal(h.state.rendered,0)});
test('cached photo no longer authorized cannot be used',async()=>{const h=fixture();await h.run();h.state.missing=true;await assert.rejects(h.run(),/不足八张/)});
test('inactive app does not begin photo analysis',async()=>{const h=fixture();h.state.phase='background';await assert.rejects(h.run(),/暂停/);assert.equal(h.state.analyzed,0)});
test('rejected photos cannot enter a locally generated first wall',async()=>{const h=fixture();h.state.rejected=true;await assert.rejects(h.run(),/不足八张/);assert.equal(h.state.rendered,0)});
test('editing a cached first-wall source requires a fresh safety review',async()=>{const h=fixture();await h.run();h.state.version=2;await h.run();assert.equal(h.state.rendered,2)});

test('continues past a cat-only batch and mixes later sampled categories',async()=>{
 const h=fixture();h.state.sampleCount=48;
 h.state.candidates=ids=>ids.map(id=>({id,category:Number(id)<24?'animals':['people','food','nature'][Number(id)%3]}));
 const result=await h.run();assert.equal(h.state.analyzed,2);
 assert.equal(result.ids.filter(id=>Number(id)<24).length,2);
});
test('old preparation cache is invalidated after selection policy changes',async()=>{
 const h=fixture();await h.run();const path=Object.keys(h.files).find(p=>p.endsWith('ready.json'));
 const saved=JSON.parse(h.files[path]);saved.version=1;h.files[path]=JSON.stringify(saved);
 await h.run();assert.equal(h.state.rendered,2);
});
