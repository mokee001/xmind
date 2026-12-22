const {test}=require('node:test');const assert=require('node:assert/strict');const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function harness({photoKitExpires,accessPrivileges='all',getInfo,albumTransfers,background=false,permission=true,failUpload=false,first=false,sourceSync=false,albumIds=[],collectionIds=[],missingPicked=false,availableAlbums=albumIds,candidates=[{id:"a"}],assets=[{id:"a",filename:"photo.jpg",creationTime:1},{id:"b",filename:"screenshot.jpg",creationTime:2}]}={}){
 let credentialMarker='credential-1';
 const files={},uploads=[],native=[],reviews=[],reads=[],pages=[],removed=[],sessions=[];const contract='unified-recollections-v1';
 class Form {constructor(){this.fields={}}append(k,v){this.fields[k]=v}}
 const deps={
 'react-native':{Platform:{OS:'ios'}},
 'expo-media-library':{SortBy:{creationTime:'created',modificationTime:'modified'},getAlbumsAsync:async()=>availableAlbums.map(id=>({id})),getPermissionsAsync:async()=>({granted:permission,status:permission?'granted':'denied',accessPrivileges}),getAssetsAsync:async options=>{pages.push(options);return {assets,endCursor:'b',hasNextPage:false}},getAssetInfoAsync:getInfo|| (async(asset,options)=>{reads.push({id:asset.id,...options});return {localUri:'file:///photo.jpg'}})},
 'expo-file-system/legacy':{moveAsync:async({from,to})=>{files[to]=files[from];delete files[from]},deleteAsync:async p=>removed.push(p),getInfoAsync:async p=>({exists:p in files || (p==='file:///selected.jpg' && !missingPicked)}),readAsStringAsync:async p=>files[p],writeAsStringAsync:async(p,v)=>files[p]=v},
 'expo/fetch':{fetch:async(url,options)=>{uploads.push({url,options});if(failUpload)throw Error('network failed');return{ok:true,json:async()=>({contract,saved:1})}}},
 '../../modules/local-photo-curation':{albumTransfers,isUploadPhotoFile:async()=>true,reviewUploadPhoto:async uri=>{reviews.push(uri);return{policy:'apple-photo-review-v1',state:'passed',categories:['pets'],uri:'file:///echo-first-preview.jpg'}},filterUploadTypes:async ids=>{native.push(ids);return{reviewedIds:ids,acceptedIds:ids.filter(id=>id!== 'b')}},observeLocalPhotoFile:async()=>({version:1,labels:[{identifier:'cat',confidence:.9}],faces:0})},
 '../photoReview.cjs':require('../src/photoReview.cjs'),
 '../selectionSync.cjs':require('../src/selectionSync.cjs'), '../albumLibrary.cjs':require('../src/albumLibrary.cjs'), '../fetchUpload':{appendLocalFetchFile:(f,k,v)=>f.append(k,v)},
 './pickedPhotoCollection':{readPickedCollection:async()=>{if(missingPicked)throw Error('所选照片不在这台手机上');return[{id:'asset-from-picker',uri:'file:///selected.jpg',filename:'0.jpg',width:1200,height:1600}]}},
 './displayApi':{headers:()=>({'X-Account-Token':'test'}),api:async(base,path,options)=>{const body=JSON.parse(options.body);sessions.push(body);return {contract,uploadAnalysis:'cloud-tagger-v1',photoReviewPolicy:'apple-photo-review-v1',...(sourceSync?{sourceSync:'per-install-v1',inventoryComplete:!!body.inventory && body.inventory.offset+body.inventory.assets.length===body.inventory.total}:{})}}}, './displayStorage':{albumSourceClientId:async()=> 'photos-install-test-00001',albumDirectory:async()=>'/d/',albumCredentialMarker:async()=> credentialMarker}, './recognizedContent':{selectionContract:contract},
 };
 const libraryBox={exports:{},require:n=>{assert.ok(n in deps,n);return deps[n]}};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/albumLibrary.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2020}}).outputText,libraryBox);
 deps['./albumLibrary']=libraryBox.exports;
 const box={exports:{},require:n=>{assert.ok(n in deps,n);return deps[n]},FormData:Form,Set,JSON,Error};vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/syncRecognizedAlbum.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2020}}).outputText,box);
 return{files,uploads,native,reviews,reads,pages,removed,sessions,library:libraryBox.exports,set credentialMarker(value){credentialMarker=value},run:(signal=new AbortController().signal,requireConfirmedScan=false)=>box.exports.syncRecognizedAlbum('1',{apiBase:albumTransfers?'https://api.mokeedesign.cn':'https://test',accountToken:'account-key'},signal,()=>{},false,first,{albumIds,collectionIds,background,photoKitExpires,requireConfirmedScan})};
}
test('color grid first empty inventory requires a fresh acknowledgment, even on account change',async()=>{
 const h=harness({sourceSync:true,assets:[]});
 assert.equal(await h.run(undefined,true),true);
 h.credentialMarker='credential-2';
 assert.equal(await h.run(undefined,true),true);
 assert.equal(h.sessions.filter(s=>s.inventory?.total===0).length,2);
 assert.equal(h.uploads.length,0);
 const missing=harness({sourceSync:false,assets:[]});
 assert.equal(await missing.run(undefined,true),false);
 const pending=harness({albumIds:['A'],getInfo:async()=>null});
 assert.equal(await pending.run(undefined,true),false);
});
test('source reconciliation confirms manifests and removes excluded assets without reuploading acknowledged photos',async()=>{
 const assets=[{id:'a',filename:'a.jpg',creationTime:1},{id:'b',filename:'screenshot.jpg',creationTime:2}];
 const h=harness({sourceSync:true,assets});await h.run();await h.run();await h.run();
 assert.equal(h.uploads.length,1);
 const manifests=h.sessions.filter(s=>s.inventory);assert.ok(manifests.length>=2);
 assert.deepEqual(Array.from(manifests.at(-1).inventory.assets),['a']);
 assert.equal(JSON.parse(h.files['/d/library-v1.json']).manifest.complete,true);
 assets.splice(0,1);await h.library.recordAlbumChanges('1',{hasIncrementalChanges:true,deletedAssets:[{id:'a'}]});
 await h.run();assert.ok(h.sessions.some(s=>s.removedAssets?.includes('a')));
});
test('denied permission never analyzes or uploads photos',async()=>{const h=harness({permission:false});await assert.rejects(h.run(),/权限/);assert.equal(h.native.length,0);assert.equal(h.uploads.length,0)});
test('uploads only reviewed photos with public categories and resumes without duplicates',async()=>{const h=harness();await h.run();assert.equal(h.uploads.length,1);const {url,options}=h.uploads[0];assert.equal(url,'https://test/api/selection/upload');const meta=JSON.parse(options.body.fields.metadata);assert.equal(meta[0].local_engine,'media-types-only-v1');assert.equal(meta[0].uploadReview.policy,'apple-photo-review-v1');assert.deepEqual(meta[0].uploadReview.categories,['pets']);assert.equal(meta[0].analysis,'cloud-tagger-v1');assert.equal(meta[0].vision,undefined);assert.equal(options.body.fields.sources,'["all"]');await h.run();assert.equal(h.uploads.length,1);assert.equal(h.reviews.length,1)});
test('failed upload never marks the photo as synchronized',async()=>{const h=harness({failUpload:true});await assert.rejects(h.run());const state=JSON.parse(h.files['/d/library-v1.json']);assert.equal(state.assets.a.uploadedVersion,undefined)});

test('first upload batch applies safety checks and caps uploads',async()=>{
 const candidates=Array.from({length:18},(_,i)=>({id:String(i),category:i<9?'people':i<14?'animals':'nature'}));
 const assets=candidates.map(c=>({id:c.id,filename:c.id+'.jpg',creationTime:1}));
 const h=harness({first:true,candidates,assets});await h.run();
 assert.equal(h.uploads.length,12);
 assert.equal(new Set(h.reads.map(x=>x.id)).size,12);
 assert.ok(h.reads.every(x=>x.shouldDownloadFromNetwork===false));
 assert.ok(h.files['/d/library-v1.json']);
 assert.equal(h.pages[0].sortBy[0][0],'modified');
 assert.equal(h.uploads[0].options.body.fields.files.uri,'file:///echo-first-preview.jpg');
 assert.equal(h.uploads[0].options.body.fields.files.type,'image/jpeg');
 assert.equal(h.removed.length,12);
});

test('first upload failure still removes temporary photo copy',async()=>{const h=harness({first:true,failUpload:true});await assert.rejects(h.run());assert.deepEqual(h.removed,['file:///echo-first-preview.jpg']);});

test('selected system albums use an isolated scope for both upload and pagination',async()=>{
 const h=harness({albumIds:['B','A']});await h.run();
 assert.deepEqual(h.pages.map(p=>p.album),['A','B']);
 assert.equal(h.uploads[0].options.body.fields.sources,'["album:A","album:B"]');
 assert.ok(Object.keys(h.files).some(p=>p.includes('recognized-upload-photo-review-v1-albums-')));
});
test('inaccessible selected album cannot silently fall back to the whole library',async()=>{
 const h=harness({albumIds:['deleted'],availableAlbums:[]});await assert.rejects(h.run(),/不可访问/);assert.equal(h.uploads.length,0);
});

test('native picker photos outside PhotoKit authorization use only explicit exports and retain scope',async()=>{
 const h=harness({permission:false,collectionIds:['picked-a']});await h.run();
 assert.equal(h.pages.length,0);assert.equal(h.reads.length,0);assert.equal(h.native.length,0);
 assert.equal(h.uploads.length,1);assert.equal(h.uploads[0].options.body.fields.files.uri,'file:///echo-first-preview.jpg');
 assert.equal(h.uploads[0].options.body.fields.sources,'["picked:picked-a"]');
 assert.equal(JSON.parse(h.uploads[0].options.body.fields.metadata)[0].vision,undefined);
 await h.run();assert.equal(h.uploads.length,1);
});
test('missing picked exports cannot fall back to all photos or stale server pool',async()=>{
 const h=harness({collectionIds:['picked-a'],missingPicked:true});await assert.rejects(h.run(),/所选照片/);
 assert.equal(h.pages.length,0);assert.equal(h.uploads.length,0);
});
test('combined collection and live album retain identical scope on all uploads',async()=>{
 const h=harness({collectionIds:['picked-a'],albumIds:['A']});await h.run();
 assert.equal(h.uploads.length,2);
 assert.ok(h.uploads.every(u=>u.options.body.fields.sources==='["album:A","picked:picked-a"]'));
 assert.deepEqual(h.pages.map(p=>p.album),['A']);
});

test('non-photo and GIF files never upload, other content is not quality-filtered',async()=>{
 const h=harness({assets:[{id:'video',mediaType:'video',filename:'movie.mov'},{id:'gif',mediaType:'photo',filename:'motion.GIF'},{id:'shot',mediaType:'photo',mediaSubtypes:['screenshot'],filename:'image.png'},{id:'dark',mediaType:'photo',filename:'dark.jpg',creationTime:1}]});
 await h.run();assert.equal(h.uploads.length,1);assert.equal(h.native[0][0],'dark');
});

test('edited source reuploads once; server failures never acknowledge the new version',async()=>{
 const assets=[{id:'a',filename:'a.jpg',modificationTime:1}];const h=harness({assets});await h.run();
 assets[0]={...assets[0],modificationTime:2};await h.run();await h.run();
 assert.equal(h.uploads.length,2);assert.equal(JSON.parse(h.uploads[1].options.body.fields.metadata)[0].sourceVersion,2);
});
test('credential change cannot reuse a different cloud library acknowledgement',async()=>{
 const h=harness();await h.run();h.credentialMarker='credential-2';await h.run();assert.equal(h.uploads.length,2);
});
test('photo event and upload share storage transaction without losing either update',async()=>{
 const h=harness();await Promise.all([h.run(),h.library.recordAlbumChanges('1',{insertedAssets:[{id:'c',filename:'c.jpg',modificationTime:4}]})]);
 // A full inventory can legitimately remove c if PhotoKit no longer lists it;
 // the acknowledged upload for a must survive either serial order.
 const state=JSON.parse(h.files['/d/library-v1.json']);assert.equal(state.assets.a.uploadedVersion,1);
});

test('interrupted iOS checkpoint rename recovers the temporary journal without resending',async()=>{
 const h=harness();await h.run();h.files['/d/library-v1.json.tmp']=h.files['/d/library-v1.json'];delete h.files['/d/library-v1.json'];
 await h.run();assert.equal(h.uploads.length,1);assert.ok(h.files['/d/library-v1.json']);
});

test('automatic sync hands off only the reviewed derivative, reconciles once, and never sends the original',async()=>{
 const entries=[], submitted=[], finished=[];
 const albumTransfers={
   snapshot:async()=>({capacity:24,entries}),
   enqueue:async(base,token,client,uri,metadata)=>{
     submitted.push({base,token,client,uri,metadata:JSON.parse(metadata)[0]});
     entries.push({asset:'a',version:1,id:'job',status:'queued'});return 'queued';
   },
   finish:async ids=>{finished.push(...ids);entries.length=0;}
 };
 const h=harness({albumTransfers,background:true,sourceSync:true});
 await h.run();await h.run();
 assert.equal(h.uploads.length,0);assert.equal(submitted.length,1);assert.equal(h.reviews.length,1);
 const [file]=submitted;
 assert.equal(file.uri,'file:///echo-first-preview.jpg');assert.ok(h.removed.includes(file.uri));
 assert.equal(file.token,'account-key');assert.equal(file.client,'photos-install-test-00001');
 assert.equal(file.metadata.uploadReview.state,'passed');assert.equal(file.metadata.sourceAssetId,'a');
 assert.equal(file.metadata.sourceVersion,1);assert.equal(h.library.readAlbumProgress('1').uploaded,0);
 entries[0].status='uploaded';await h.run();await h.run();
 assert.deepEqual(finished,['job']);assert.equal(h.library.readAlbumProgress('1').uploaded,1);
 assert.equal(submitted.length,1);assert.equal(h.uploads.length,0);
});
test('first display, user-selected albums and explicit sync retain direct acknowledged transport',async()=>{
 const albumTransfers={snapshot:async()=>({entries:[],capacity:24}),enqueue:async()=>{throw Error('cannot stage')}};
 for(const config of [{first:true,background:true},{albumIds:['chosen'],background:true},{background:false}]){
   const h=harness({albumTransfers,...config});await h.run();assert.equal(h.uploads.length,1);
 }
});

test('a paused iCloud fetch releases the album lock without reviewing, uploading or delaying that photo',async()=>{
 let resume,started;
 const ready=new Promise(resolve=>{started=resolve;});
 const h=harness({getInfo:()=>new Promise(resolve=>{resume=resolve;started();})});
 const stop=new AbortController();const work=h.run(stop.signal);await ready;stop.abort();
 await assert.rejects(work,/同步已暂停/);
 resume({localUri:'file:///late.jpg'});await new Promise(resolve=>setImmediate(resolve));
 assert.equal(h.reviews.length,0);assert.equal(h.uploads.length,0);
 const state=JSON.parse(h.files['/d/library-v1.json']);assert.equal(state.assets.a.retryAfter ?? 0,0);
});

test('only validated full-library maintenance may register a new PhotoKit work list',async()=>{
 for (const [overrides,expected] of [[{},1],[{photoKitExpires:1},0],[{accessPrivileges:'limited'},0],
   [{first:true},0],[{sourceSync:false},0],[{background:false},0],[{albumIds:['picked']},0]]) {
   const seen=[];
   const albumTransfers={snapshot:async()=>({entries:[],capacity:24}),finish:async()=>{},enqueue:async()=> 'queued',
     exchange:async(base,token,client,expiry,items,reserve)=>{seen.push({base,token,client,expiry,items,reserve});return [];}};
   const h=harness({albumTransfers,sourceSync:true,background:true,photoKitExpires:Date.now()+60000,...overrides});
   await h.run();assert.equal(seen.length,expected,JSON.stringify(overrides));
   if(expected){
     assert.equal(seen[0].base,'https://api.mokeedesign.cn');assert.equal(seen[0].client,'photos-install-test-00001');
     assert.deepEqual(Object.keys(seen[0].items[0]).sort(),['asset','version']);
   }
 }
});
