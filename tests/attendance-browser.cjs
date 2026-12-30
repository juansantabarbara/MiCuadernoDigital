const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require('playwright');
(async()=>{
 const browser=await chromium.launch({headless:true});
 try {
  const page=await browser.newPage({viewport:{width:1440,height:940},acceptDownloads:true});
  // The standalone UI test uses a new browser context, only demo data and no external network.
  await page.route(/^https?:\/\//,r=>r.abort());
  const errors=[];
  page.on('pageerror',e=>errors.push(String(e)));
  await page.goto(pathToFileURL(path.resolve(__dirname,'../dist/index.html')).href);
  // Initial demo state is internal to the app; navigate only via public UI.
  await page.locator('#attendance-list [data-att-student]').first().waitFor({state:'attached'});
  await page.locator('nav button[data-section="asistencia"]').click();
  const studentCount=await page.locator('#attendance-list [data-att-status="F"]').count();
  assert.ok(studentCount>0);
  assert.equal(await page.locator('#attendance-today-panel').isVisible(),true);
  assert.ok(await page.locator('#attendance-list .attendance-status').count()>0);
  await page.locator('#attendance-list [data-att-status="F"]').first().click();
  await page.locator('#attendance-tab-history').click();
  assert.equal(await page.locator('#attendance-history-panel').isVisible(),true);
  assert.equal(await page.locator('#attendance-today-panel').isVisible(),false);
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),1);
  await page.locator('#attendance-history-status').selectOption('P');
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),0);
  await page.locator('#attendance-history-status').selectOption('incident');
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),1);
  const download=page.waitForEvent('download');
  await page.locator('#attendance-history-export').click();
  const file=await download;
  const downloaded=await file.path();
  assert.ok(fs.readFileSync(downloaded,'utf8').includes('Falta'));
  await page.locator('[data-attendance-edit]').first().click();
  assert.equal(await page.locator('#attendance-today-panel').isVisible(),true);
  page.once('dialog',dialog=>dialog.accept());
  await page.locator('#attendance-confirm-present').click();
  assert.equal(await page.locator('#attendance-list .attendance-status').count(),0);
  assert.equal(await page.locator('#attendance-list [data-att-status="F"][aria-pressed="true"]').count(),1);
  await page.locator('#attendance-tab-history').click();
  await page.locator('#attendance-history-status').selectOption('');
  assert.equal(await page.locator('#attendance-history-results tbody tr').count(),studentCount);
  assert.deepEqual(errors,[], 'No unhandled browser errors');
  console.log('OK: local UI navigation, actual absence, filters, CSV, historic day, bulk confirmation');
 } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exit(1)});
