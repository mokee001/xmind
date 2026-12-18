const {test}=require('node:test'),assert=require('node:assert/strict');
const {selectFirstPhotos,hasFirstPhotoDiversity}=require('./loadFirstSelection.cjs');
test('recent cats cannot crowd out other available categories',()=>{
 const photos=Array.from({length:24},(_,i)=>({id:`cat${i}`,category:'animals',score:0.95}));
 for(const category of ['people','food','nature'])for(let i=0;i<4;i++)photos.push({id:`${category}${i}`,category,score:0.6});
 const chosen=selectFirstPhotos(photos);
 assert.equal(chosen.length,8);assert.equal(chosen.filter(p=>p.category==='animals').length,2);
 assert.equal(hasFirstPhotoDiversity(photos),true);
 assert.equal(hasFirstPhotoDiversity(photos.slice(0,24)),false);
});
test('near identical images and bursts are excluded across batches/categories',()=>{
 const photos=[{id:'best',category:'animals',score:1,visualHash:'0'.repeat(32)+'1'.repeat(32)},
 {id:'near',category:'other',visualHash:'0'.repeat(31)+'1'.repeat(33)},
 {id:'burst1',category:'people',burstId:'b'},{id:'burst2',category:'people',burstId:'b'},
 {id:'distinct',category:'nature',visualHash:'01'.repeat(32)}];
 const ids=selectFirstPhotos(photos).map(p=>p.id);
 assert.ok(ids.includes('best'));assert.ok(ids.includes('distinct'));assert.ok(!ids.includes('near'));assert.ok(!ids.includes('burst2'));
});
test('few available categories fill slots without inventing categories or repeating photos',()=>{
 const photos=Array.from({length:10},(_,i)=>({id:String(i),category:'animals'}));
 assert.equal(selectFirstPhotos(photos).length,8);
 assert.equal(selectFirstPhotos([photos[0],photos[0]]).length,1);
 assert.equal(hasFirstPhotoDiversity(photos),false);
});
