const { chromium }=require('playwright');
const assert=require('node:assert/strict');
const fs=require('node:fs'),http=require('node:http'),path=require('node:path');
const {spawn}=require('node:child_process'),readline=require('node:readline');
const backend=spawn(process.argv[2],[],{stdio:['pipe','pipe','inherit']});
const pending=[];
readline.createInterface({input:backend.stdout}).on('line',line=>{
  const item=pending.shift();if(!item)return;
  try{const r=JSON.parse(line);r.ok?item.resolve(r.value):item.reject(Error(r.error))}catch(e){item.reject(e)}
});
backend.on('exit',code=>{while(pending.length)pending.shift().reject(Error('Backend exited '+code));});
function invoke(cmd,args={}){
  return new Promise((resolve,reject)=>{pending.push({resolve,reject});backend.stdin.write(JSON.stringify({cmd,args})+'\n')});
}
let n=0;
const device='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const secret='test-secret';
async function snapshot(day){const r=await invoke('bridge',{secret,action:'snapshot',day});assert(r.ok);return r.attendance}
async function remote(day,student,state){
  const before=await snapshot(day),row=before.students.find(s=>s.id===student);
  return invoke('bridge',{secret,action:'change',change:{device,operation:'12345678-0000-0000-0000-'+String(++n).padStart(12,'0'),day,student,state,expected:row.revision}});
}
async function waitState(page,student,status){
  await page.waitForFunction(({student,status})=>document.querySelector('[data-att-student="'+student+'"][data-att-status="'+status+'"]')?.getAttribute('aria-pressed')==='true',{student,status},{timeout:12000});
}
(async()=>{
  const html=fs.readFileSync(process.argv[3],'utf8');
  assert(html.includes('micuadernodigital_sidecar_lab_v1')&&!html.includes("const STORAGE_KEY='micuadernodigital_v34_data'"));
  const server=http.createServer((req,res)=>{res.writeHead(200,{'Content-Type':'text/html; charset=utf-8'});res.end(html)});
  await new Promise(r=>server.listen(0,'127.0.0.1',r));
  let browser;
  try{
    browser=await chromium.launch();
    const page=await browser.newPage({viewport:{width:1440,height:940}});
    const errors=[];page.on('pageerror',err=>errors.push(String(err)));
    page.on('dialog',d=>d.accept());
    let hook=null;
    await page.exposeFunction('__labInvoke',async(cmd,args)=>{
      if(cmd==='lab_save_document'&&hook){const run=hook;hook=null;await run();}
      return invoke(cmd,args||{});
    });
    await page.addInitScript(()=>{window.__TAURI__={core:{invoke:(cmd,args)=>window.__labInvoke(cmd,args)}}});
    await page.goto('http://127.0.0.1:'+server.address().port);
    await page.waitForFunction(()=>document.querySelectorAll('#attendance-list .attendance-row').length===6);
    await page.waitForFunction(()=>document.querySelector('#asistencia').classList.contains('active'));
    await page.waitForFunction(()=>document.querySelector('#lab-message').textContent.includes('sincronizado')||document.querySelector('#lab-message').textContent.includes('guardado'),{},{timeout:12000});
    const day=await page.locator('#attendance-edit-date').inputValue();
    assert.equal((await snapshot(day)).students.length,6);
    const reject=await invoke('bridge',{secret:'wrong',action:'snapshot',day});
    assert.deepEqual(reject,{ok:false,error:'unauthorized'});
    // Remote mark updates the existing 0.4.12 attendance view automatically.
    assert((await remote(day,'demo-01','F')).ok);
    await waitState(page,'demo-01','F');
    // Inject a remote change between capture and native save, to a different cell.
    hook=async()=>assert((await remote(day,'demo-03','P')).ok);
    await page.locator('[data-att-student="demo-02"][data-att-status="R"]').click();
    await waitState(page,'demo-03','P');
    let live=await snapshot(day);
    assert.deepEqual(live.students.slice(0,3).map(s=>s.state),['F','R','P']);
    // Inject same-cell conflict. Explicit user resolution preserves the iPad's mark.
    hook=async()=>assert((await remote(day,'demo-01','R')).ok);
    await page.locator('[data-att-student="demo-01"][data-att-status="P"]').click();
    await page.locator('#lab-use-remote').waitFor({state:'visible',timeout:12000});
    assert.equal((await snapshot(day)).students[0].state,'R');
    await page.locator('#lab-use-remote').click();
    await waitState(page,'demo-01','R');
    await page.locator('#lab-conflict-actions').waitFor({state:'hidden',timeout:12000});
    // Verify history matches then reload the desktop.
    await page.locator('#attendance-tab-history').click();
    await page.waitForFunction(()=>document.querySelector('#attendance-history-results').textContent.includes('Alumno/a de prueba 01'));
    await page.reload();
    await waitState(page,'demo-01','R');
    await waitState(page,'demo-02','R');
    await waitState(page,'demo-03','P');
    // Simulate a dropped desktop IPC call; draft survives a page reload.
    hook=async()=>{throw Error('Simulated IPC interruption')};
    await page.locator('[data-att-student="demo-04"][data-att-status="F"]').click();
    await page.locator('#lab-retry').waitFor({state:'visible',timeout:12000});
    assert.equal((await snapshot(day)).students[3].state,'U');
    assert(await page.evaluate(()=>!!localStorage.getItem('micuadernodigital_sidecar_lab_pending_v1')));
    await page.reload();
    await waitState(page,'demo-04','F');
    for(let i=0;i<30;i++){live=await snapshot(day);if(live.students[3].state==='F')break;await new Promise(r=>setTimeout(r,200))}
    assert.equal(live.students[3].state,'F');
    assert.equal(live.source,'cuaderno-lab');
    assert(!errors.length,errors.join('\n'));
    console.log('OK: real SQLite coordinator + original attendance UI; remote refresh, concurrent cells, explicit conflict, history, reload, recoverable desktop draft, isolated bridge projection');
  }finally{if(browser)await browser.close();await new Promise(r=>server.close(r));backend.stdin.end();}
})().catch(err=>{console.error(err);backend.kill();process.exitCode=1;});
