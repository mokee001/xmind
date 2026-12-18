const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
const exportsObject={};
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/displayFeedback.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,{exports:exportsObject});
const {displayFailureMessage:message,shouldNotifyDisplayFailure:notify}=exportsObject;
test('iOS and fetch network errors are Chinese',()=>{
 for(const error of [new Error('The network connection was lost.'),'the network connect is lost',new Error('Network request failed'),{code:-1009}]) assert.equal(message(error),'网络连接中断，请联网后重试');
});
test('uncertain send must not encourage a duplicate publish',()=>assert.equal(message(new Error('Network request failed'),true),'暂未收到设备回应'));
test('provider invalid output differs from unsuitable pet evidence',()=>{
 assert.equal(message('选片证据不完整'),'宠物照片分析失败，请重试');
 assert.equal(message('宠物照片仍待确认，未生成画面'),'宠物照片暂不满足模板要求，请换一组照片');
});
test('unknown errors never leak English; known actionable Chinese is preserved',()=>{
 assert.equal(message(new Error('Unexpected token at response')),'这次未完成，请重试');
 assert.equal(message('请先开启照片访问权限'),'允许访问照片后继续');
});
test('explicit retry repeats feedback while auto polling deduplicates',()=>{
 assert.equal(notify('pet','错误','错误'),true);
 assert.equal(notify('check','错误','错误'),true);
 assert.equal(notify('auto','错误','错误'),false);
 assert.equal(notify('auto','旧错误','新错误'),true);
});
