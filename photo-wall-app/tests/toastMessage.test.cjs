const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
const out={};
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/feedback/toastMessage.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS}}).outputText,{exports:out});
const {normalizeToastMessage:message,toastDuration}=out;
test('all toast entry points share normalization',()=>{
 const source=fs.readFileSync('src/components/Toast.tsx','utf8');
 assert.match(source,/normalizeToastMessage\(text\)/);
 assert.doesNotMatch(source,/numberOfLines=\{1\}/);
});
test('native network errors, fetch errors and codes are localized',()=>{
 for(const input of ['The network connection was lost.','the network connect is lost','Failed to fetch',{code:-1009}]) assert.equal(message(input),'网络连接中断，请联网后重试');
 assert.equal(message({code:-1001}),'请求超时，请稍后重试');
});
test('contextual Wi-Fi and uncertain display guidance survives normalization',()=>{
 for(const text of ['Wi-Fi 已连接，但设备未能连接云端服务，请检查服务状态和网络后重试','发送结果待确认，请查询上屏结果','设备联网超时，请重新连接','头像已更新']) assert.equal(message(text),text);
});
test('unexpected response bodies and diagnostic URLs are not shown',()=>{
 for(const raw of ['<html>错误</html>','请求失败 https://example.test/?token=secret','{"error":"服务器错误"}']) assert.equal(message(raw),'服务暂时不可用，请稍后重试');
 assert.equal(message('Unexpected token <'),'操作未完成，请重试');
 assert.equal(message(null),'操作未完成，请重试');
});
test('common English HTTP errors have actionable messages',()=>{
 assert.equal(message('Not Found'),'所需数据暂不可用，请刷新后重试');
 assert.equal(message('Unauthorized'),'身份验证未通过，请检查登录或设备绑定');
 assert.equal(message('Forbidden'),'暂无操作权限，请检查授权状态');
 assert.equal(message('Too many requests'),'操作过于频繁，请稍后重试');
 assert.equal(message('AbortError'),'操作已取消');
});
test('long messages stay long enough to read within bounded duration',()=>{
 assert.equal(toastDuration('已保存'),3000);
 assert.equal(toastDuration('字'.repeat(40)),4800);
 assert.equal(toastDuration('字'.repeat(200)),7000);
});
