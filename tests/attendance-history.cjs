const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const source = fs.readFileSync(path.resolve(__dirname, '../dist/index.html'), 'utf8');
for (const m of source.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/g)) {
  if (m[1].trim()) new Function(m[1]);
}
const start = source.indexOf('  // Las marcas P/F/R');
const end = source.indexOf('  function attendancePrettyDate', start);
assert.ok(start >= 0 && end > start);
const { attendanceRecords, attendanceSummary, attendancePending, attendanceConfirmPending, attendanceCsv } =
  vm.runInNewContext(source.slice(start, end) + ';({attendanceRecords,attendanceSummary,attendancePending,attendanceConfirmPending,attendanceCsv})');
const root = {
  students: [{id:'a',name:'Ana'},{id:'b',name:'Berta'}],
  attendance: {'2026-09-10':{a:'F'},'2026-09-11':{a:'R',b:'P'},'2026-09-12':{},'2026-02-31':{a:'P'},'2026-09-13':{missing:'P'}}
};
const before = JSON.stringify(root);
const saved = attendanceRecords(root);
const filtered = attendanceRecords(root,{student:'a',from:'2026-09-10',to:'2026-09-11',status:'incident'});
assert.equal(saved.length,3); assert.equal(filtered.length,2);
assert.equal(JSON.stringify(attendancePending(root,'2026-09-10').map(x=>x.id)),'["b"]');
assert.equal(before,JSON.stringify(root),'Read cannot modify attendance');
assert.equal(JSON.stringify(attendanceConfirmPending(root,'2026-09-10')),'["b"]');
assert.equal(root.attendance['2026-09-10'].a,'F'); assert.equal(root.attendance['2026-09-10'].b,'P');
assert.equal(attendanceConfirmPending(root,'2026-09-10').length,0);
assert.equal(attendanceSummary(saved).days,2); assert.equal(attendanceSummary(saved).absent,1);
assert.ok(attendanceCsv([{date:'2026-09-10',name:'=1+1',value:'F'}]).includes('"\'=1+1"'));
assert.equal(attendanceRecords(root,{from:'2026-09-11',to:'2026-09-11'}).length,2);
assert.equal(attendanceRecords(root,{status:'P'}).length,2);
assert.equal(attendanceRecords(root,{status:'incident'}).length,2);
console.log('OK: syntax all scripts, dates, filters, exact saved marks, missing records, preserve absence, idempotent confirmation, safe CSV');
