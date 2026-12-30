const assert=require('node:assert/strict');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require('playwright');
(async()=>{
const browser=await chromium.launch({headless:true,...(process.env.CHROMIUM_PATH?{executablePath:process.env.CHROMIUM_PATH}:{})});
try{
 const page=await browser.newPage({viewport:{width:1440,height:940}});
 const errors=[];page.on('pageerror',e=>errors.push(String(e)));
 await page.route(/^https?:\/\//,r=>r.abort());
 await page.addInitScript(()=>{
  const initial={students:[{id:'pilot-a',name:'Alumno ficticio A',webUserId:101,status:'Estable',strengths:[],difficulties:[],attendance:100,coverage:0,feedbacks:0},{id:'pilot-b',name:'Alumno ficticio B',webUserId:102,status:'Estable',strengths:[],difficulties:[],attendance:100,coverage:0,feedbacks:0}],selectedStudentId:'pilot-a',intelligenceStudentId:'pilot-a',teachingGroups:[{id:'group1',name:'Grupo de prueba',studentIds:['pilot-a','pilot-b']}],attendance:{},instrumentEvidence:[],settings:{sidebarPinned:true}};
  const levels={101:['basico','intermedio','avanzado'],102:['nee','lector','lector']};
  const openAnswers=[{id:'answer-1',capitulo:2,pregunta:'Pregunta abierta ficticia',texto:'Respuesta de ensayo <img src=x onerror=alert(1)>',nivel:'basico'}];
  const observations=[{id:'q-1',area:'lengua',texto:'Pregunta de ensayo',nivel:'basico',origen:'capitulo2',paso:0,intentos:2,pistas:1,acierto:true,pendiente:true,fecha:'2026-12-30T12:00:00Z'}];
  const visits=[];window.__mockCalls=visits;let archived=false;
  window.__TAURI__={core:{invoke:async(cmd,args={})=>{
   if(cmd==='load_state')return JSON.stringify(initial);
   if(cmd==='save_state'){window.__savedState=JSON.parse(args.stateJson);return null;}
   if(cmd==='database_status')return 'SQLite simulada';
   if(cmd==='google_status')return {connected:false,client_id:'',calendar_id:'',calendar_name:'MiCuadernoDigital'};
   if(cmd==='workplans_list'||cmd==='workplans_students')return [];
   if(cmd==='kanto_nivel'){
    visits.push({...args});if(!levels[args.id])throw 'Identificador inesperado';
    if(args.action==='asignar'){levels[args.id]=JSON.parse(args.level);}
    if(args.action==='archivar')archived=true;if(args.action==='reabrir')archived=false;
    const [level,comprension,matematicas]=levels[args.id];
    if(args.id===102)return {ok:true,id:102,alias:'prueba-b',level,comprension,matematicas,seguimiento:{estado:'nuevo'}};
    const block={tipo:'basico-intermedio-2',bien:1,mal:1,ayuda:1,primera:1,revisar:[{ok:false,ayuda:true,texto:'Ensayo'}],areas:{lengua:{bien:1,mal:1,ayuda:1}},vigente:true,fecha:1798632000};
    return {ok:true,id:101,alias:'prueba-a',level,comprension,matematicas,seguimiento:{estado:'ok',archivo:true,marca:'revision-test',fecha:1798632000,leidos:[1,2],consultas:1,vistos:['Especie de ensayo'],capturados:[],retos:archived?[]:[block],revisados:archived?[block]:[],observaciones:observations,abiertas675:openAnswers}};
   }
   return null;
  }}};
 });
 await page.goto(pathToFileURL(path.resolve(__dirname,'../dist/index.html')).href);
 await page.locator('#akc-group option').first().waitFor({state:'attached'});
 await page.waitForFunction(()=>document.body.classList.contains('sidebar-pinned'));
 assert.deepEqual(errors,[],'Startup errors');
 await page.locator('[data-mode="evaluacion"]').click();
 await page.locator('button[data-section="alumnado"]').click();
 await page.locator('#ak-clase > summary').click();
 await page.waitForFunction(()=>document.querySelector('#akc-rows').textContent.includes('2 respuestas'));
 assert.match(await page.locator('#akc-rows').innerText(),/Alumno ficticio A/);
 assert.match(await page.locator('#akc-rows').innerText(),/Sin partida/);
 await page.locator('#akc-rows button[aria-label="Abrir ficha de Alumno ficticio A"]').click();
 await page.waitForFunction(()=>!document.querySelector('#kanto-level').disabled);
 assert.equal(await page.locator('#kanto-level').inputValue(),'basico');
 assert.equal(await page.locator('#kanto-comp').inputValue(),'intermedio');
 await page.locator('#kanto-mat').selectOption('basico');
 page.once('dialog',d=>d.accept());await page.locator('#kanto-write').click();
 await page.waitForFunction(()=>document.querySelector('#kanto-info').textContent.includes('Guardado.'));
 assert.equal(await page.locator('#kanto-mat').inputValue(),'basico');
 await page.locator('#ake-one').click();
 await page.waitForFunction(()=>document.querySelector('#ake-info').textContent.includes('pregunta propuesta'));
 assert.match(await page.locator('#ake-preview').textContent(),/Pregunta de ensayo/);
 assert.match(await page.locator('#ake-abiertas675').textContent(),/Capítulo 2/);
 assert.equal(await page.locator('#ake-abiertas675 img').count(),0,'Text must not render HTML');
 page.once('dialog',d=>d.accept());await page.locator('#ake-add').click();
 await page.waitForFunction(()=>JSON.parse(localStorage.getItem('micuadernodigital_v34_data')).instrumentEvidence.some(e=>e.source==='kanto668'));
 let stored=await page.evaluate(()=>JSON.parse(localStorage.getItem('micuadernodigital_v34_data')));
 assert.equal(stored.instrumentEvidence.filter(e=>e.source==='kanto668').length,1);
 assert.equal(stored.instrumentEvidence.find(e=>e.source==='kanto668').value,null);
 await page.locator('#ake-fetch').click();
 await page.waitForFunction(()=>document.querySelector('#ake-info').textContent.includes('Sin propuestas nuevas'));
 assert.equal(await page.locator('#ake-add').isDisabled(),true);
 await page.locator('button[data-section="perfil"]').click();
 assert.match(await page.locator('#competency-profile-content').innerText(),/Academia Kanto/);
 assert.deepEqual(errors,[]);
 console.log('OK: group, levels, mock network, written response, curricular evidence without grading, deduplication, profile');
} finally {await browser.close()}
})().catch(err=>{console.error(err);process.exit(1)});
