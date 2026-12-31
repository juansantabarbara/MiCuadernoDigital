const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require('playwright');
(async()=>{
 const browser=await chromium.launch({headless:true,...(process.env.CHROMIUM_PATH?{executablePath:process.env.CHROMIUM_PATH}:{})});
 try {
  const page=await browser.newPage({viewport:{width:1440,height:940},acceptDownloads:true});
  await page.route(/^https?:\/\//,r=>r.abort());
  const errors=[];page.on('pageerror',e=>errors.push(String(e)));
  // Entirely synthetic state. Seed only once so reload tests persistence.
  await page.addInitScript(()=>{
   const key='micuadernodigital_v34_data';
   const date=(n)=>{const d=new Date();d.setDate(d.getDate()-n);return `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`};
   window.__attendanceFixture={today:date(0),historic:date(7),first:date(8)};
   if(localStorage.getItem(key))return;
   const students=['Ana','Berta','Celia'].map((name,i)=>({id:['a','b','c'][i],name:'Prueba '+name,status:'Estable',strengths:[],difficulties:[],attendance:100,coverage:0,feedbacks:0}));
   const attendance={[date(7)]:{a:'F',b:'R'}};
   // More than one page: historical presence records, unrelated to the selected date.
   for(let i=8;i<61;i++)attendance[date(i)]={a:'P'};
   localStorage.setItem(key,JSON.stringify({students,selectedStudentId:'a',intelligenceStudentId:'a',attendance,settings:{sidebarPinned:true},instrumentEvidence:[]}));
  });
  const url=pathToFileURL(path.resolve(__dirname,'../dist/index.html')).href;
  await page.goto(url);
  await page.locator('#attendance-list [data-att-student]').first().waitFor({state:'attached'});
  await page.waitForFunction(()=>document.body.classList.contains('sidebar-pinned'));
  assert.deepEqual(errors,[],'Startup errors');
  const {today,historic}=await page.evaluate(()=>window.__attendanceFixture);
  await page.locator('nav button[data-section="asistencia"]').click();
  assert.equal(await page.locator('#attendance-today-panel').isVisible(),true);
  assert.equal(await page.locator('#attendance-list .attendance-status').count(),3);
  await page.locator('#attendance-list [data-att-student="a"][data-att-status="F"]').click();
  await page.locator('#attendance-tab-history').click();
  assert.equal(await page.locator('#attendance-history-panel').isVisible(),true);
  assert.equal(await page.locator('#attendance-today-panel').isVisible(),false);
  // 53 old presents + 2 historic incidents + 1 current absence.
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),50);
  await page.locator('#attendance-history-next').click();
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),6);
  await page.locator('#attendance-history-prev').click();
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),50);
  await page.locator('#attendance-history-from').fill(historic);
  await page.locator('#attendance-history-to').fill(historic);
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),2);
  await page.locator('#attendance-history-status').selectOption('P');
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),0);
  await page.locator('#attendance-history-status').selectOption('incident');
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),2);
  await page.locator('#attendance-history-student').selectOption('b');
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),1);
  assert.match(await page.locator('#attendance-history-results tbody').innerText(),/Prueba Berta.*Retraso/s);
  const download=page.waitForEvent('download');await page.locator('#attendance-history-export').click();
  const file=await download;const csv=fs.readFileSync(await file.path(),'utf8');
  assert.ok(csv.includes('Prueba Berta')&&csv.includes('Retraso')&&csv.includes(historic));assert.ok(!csv.includes('Prueba Ana'));
  await page.locator('[data-attendance-edit]').first().click();
  assert.equal(await page.locator('#attendance-edit-date').inputValue(),historic);
  assert.equal(await page.locator('#attendance-today-panel').isVisible(),true);
  assert.equal(await page.locator('#attendance-list .attendance-status').count(),1);
  page.once('dialog',dialog=>dialog.dismiss());await page.locator('#attendance-confirm-present').click();
  assert.equal(await page.locator('#attendance-list .attendance-status').count(),1);
  page.once('dialog',dialog=>dialog.accept());await page.locator('#attendance-confirm-present').click();
  assert.equal(await page.locator('#attendance-list .attendance-status').count(),0);
  for(const [id,status] of [['a','F'],['b','R'],['c','P']])assert.equal(await page.locator(`[data-att-student="${id}"][data-att-status="${status}"]`).getAttribute('aria-pressed'),'true');
  assert.equal(await page.locator('#attendance-confirm-present').isDisabled(),true);
  const stored=await page.evaluate(()=>JSON.parse(localStorage.getItem('micuadernodigital_v34_data')));
  assert.deepEqual(stored.attendance[historic],{a:'F',b:'R',c:'P'});
  assert.deepEqual(stored.attendance[today],{a:'F'});
  await page.reload();await page.locator('#attendance-list [data-att-student]').first().waitFor({state:'attached'});
  await page.waitForFunction(()=>document.body.classList.contains('sidebar-pinned'));
  await page.locator('nav button[data-section="asistencia"]').click();
  await page.locator('#attendance-tab-history').click();
  await page.locator('#attendance-history-from').fill(historic);await page.locator('#attendance-history-to').fill(historic);
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),3);
  assert.deepEqual(errors,[], 'No unhandled browser errors');
  console.log('OK: real UI, history pagination, date/student/status filters, CSV, historic day, cancelled and confirmed bulk actions, reload persistence');
 } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exit(1)});
