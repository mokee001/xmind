const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
function load(name,deps={}) {
 const box={exports:{},require:id=>deps[id]};
 vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/'+name+'.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,box);
 return box.exports;
}
const recovery=load('displayRecovery');
const exportsObject=load('displayFeedback',{'./displayRecovery':recovery});
const {displayFailureMessage:message}=exportsObject;
test('five-pet terminal results give the same safe hint with or without a saved task',()=>{
 for(const error of [{code:'pet_analysis',message:'timeout diagnostic'},'选片证据不完整','选片证据无法核验','五宠拼贴分析暂未完成','当前照片的选片条件或抠图结果尚无法确认，请换一组清晰照片后重试']) {
  assert.equal(message(error),'宠物照片分析未完成，请重试');
  assert.equal(recovery.displayIssue(error),'pet_analysis');
 }
 assert.equal(message({code:'pet_no_eligible'}),'没有适合拼贴的宠物照片，请补充清晰的宠物照');
 assert.equal(message({code:'pet_no_eligible'},true),'暂未收到设备回应');
 assert.equal(message('宠物照片仍待确认，未生成画面'),'宠物照片暂不满足模板要求，请换一组照片');
});
