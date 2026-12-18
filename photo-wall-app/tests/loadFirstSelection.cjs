const fs=require('node:fs'),vm=require('node:vm'),ts=require('typescript');
const box={exports:{},Map,Set};
vm.runInNewContext(ts.transpileModule(fs.readFileSync('src/display/firstDisplaySelection.ts','utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2020}}).outputText,box);
module.exports=box.exports;
