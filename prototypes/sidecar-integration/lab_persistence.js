  // Only inserted into the generated Sidecar LAB application.
  const LAB_DRAFT_KEY='micuadernodigital_sidecar_lab_pending_v1';
  let nativeSaveTimer=null,nativeSavePromise=Promise.resolve(),googleSyncTimer=null;
  let googleStatusCache={connected:false,client_id:'',calendar_id:'',calendar_name:'',last_sync_at:'',detail:'Desactivado en el laboratorio.'};
  let labBase=null,labDirty=false,labBusy=false,labPolling=false,labConflict=null,labReady=false,labClosing=false;
  const labClone=o=>JSON.parse(JSON.stringify(o));
  function labCanonical(o){
    if(Array.isArray(o))return o.map(labCanonical);
    if(o&&typeof o==='object')return Object.fromEntries(Object.keys(o).sort().filter(k=>o[k]!==undefined).map(k=>[k,labCanonical(o[k])]));
    return o;
  }
  const labEqual=(a,b)=>JSON.stringify(labCanonical(a))===JSON.stringify(labCanonical(b));
  function labWithoutAttendance(root){
    const value=labClone(root);delete value.attendance;
    for(const s of value.students||[])delete s.attendance;
    return value;
  }
  function labCells(root){
    const out=new Map();
    for(const [day,rows] of Object.entries(root.attendance||{}))
      for(const [id,value] of Object.entries(rows||{}))out.set(JSON.stringify([day,id]),value);
    return out;
  }
  // Merge only attendance: a form/agenda edit made on the desktop stays in the draft.
  function labMergeAttendance(base,local,remote,choice=null,forced=[]){
    const a=labCells(base),b=labCells(local),c=labCells(remote);
    const forcedKeys=new Set(forced.map(x=>JSON.stringify([x.day,x.student])));
    const merged=labClone(local),out={},conflicts=[];
    for(const key of new Set([...a.keys(),...b.keys(),...c.keys(),...forcedKeys])){
      const [day,id]=JSON.parse(key),old=a.get(key),mine=b.get(key),theirs=c.get(key);
      const conflict=forcedKeys.has(key)||(mine!==old&&theirs!==old&&mine!==theirs);
      if(conflict&&!choice)conflicts.push({day,student:id,base:old??null,current:theirs??null,proposed:mine??null});
      const v=conflict?(choice==='remote'?theirs:mine):(mine===old?theirs:mine);
      if(v!==undefined){out[day]??={};out[day][id]=v;}
    }
    merged.attendance=out;
    for(const st of merged.students||[]){
      const values=Object.values(out).map(r=>r[st.id]).filter(v=>['P','F','R'].includes(v));
      st.attendance=values.length?Math.round(values.filter(v=>v!=='F').length/values.length*100):null;
    }
    return {state:merged,conflicts};
  }
  function labUpdateNotice(message,kind='normal'){
    const banner=document.querySelector('#lab-banner'),text=document.querySelector('#lab-message');
    if(!banner||!text)return;
    banner.dataset.kind=kind;text.textContent=message;
    document.querySelector('#lab-retry').hidden=kind!=='conflict'||!!labConflict||!labReady;
    document.querySelector('#lab-conflict-actions').hidden=!labConflict;
    document.querySelector('#lab-keep-local').hidden=labConflict?.kind!=='attendance_conflict';
    document.querySelector('#lab-use-remote').hidden=labConflict?.kind!=='attendance_conflict';
    document.querySelector('#lab-reload').hidden=labConflict?.kind!=='stale_document';
  }
  function labRememberDraft(){
    localStorage.setItem(STORAGE_KEY,JSON.stringify(data));
    if(labBase&&labDirty)localStorage.setItem(LAB_DRAFT_KEY,JSON.stringify({base:labConflict?.base||labBase,draft:data}));
    else if(!labConflict)localStorage.removeItem(LAB_DRAFT_KEY);
  }
  function labRefreshAttendance(){
    // Do not call renderAll while a teacher is filling another form.
    if(document.querySelector('#asistencia.active')&&!document.querySelector('#modal-backdrop.show'))renderAttendance();
    if(document.querySelector('#inicio.active'))renderLiveClass();
  }
  function labSchedule(){
    if(!labReady||labConflict)return;
    clearTimeout(nativeSaveTimer);
    nativeSaveTimer=setTimeout(()=>{nativeSaveTimer=null;labQueueSave().catch(()=>{});},120);
  }
  function persistState(){
    if(!nativeMode||!labReady){localStorage.setItem(STORAGE_KEY,JSON.stringify(data));return;}
    labDirty=!labEqual(data,labBase.state);
    labRememberDraft();
    if(!labConflict){labUpdateNotice(labDirty?'Guardando cambios del cuaderno LAB…':'Cuaderno LAB · sincronizado');labSchedule();}
  }
  function labQueueSave(){
    nativeSavePromise=nativeSavePromise.catch(()=>false).then(labFlush);
    return nativeSavePromise;
  }
  function labSetConflict(kind,base,authority,conflicts=[]){
    labConflict={kind,base,authority,conflicts};labDirty=true;labRememberDraft();
    labUpdateNotice(kind==='attendance_conflict'
      ?'Conflicto de asistencia: '+conflicts.length+' marca(s). El borrador del Mac sigue conservado. Elige cómo resolver.'
      :'Se detectó otro cambio del cuaderno. Conservamos el borrador local: descárgalo antes de recargar.','conflict');
  }
  async function labFlush(){
    if(!nativeMode||!labReady||labConflict||labBusy)return false;
    if(!labDirty)return true;
    labBusy=true;
    const base=labClone(labBase),sent=labClone(data);
    try{
      const answer=await nativeInvoke('lab_save_document',{base,incoming:sent});
      if(answer.result!=='saved'){
        labSetConflict(answer.result,base,answer.document,answer.conflicts||[]);
        return false;
      }
      const merged=labMergeAttendance(sent,data,answer.document.state);
      data=merged.state;labBase=answer.document;
      if(merged.conflicts.length){
        labSetConflict('attendance_conflict',{...base,state:sent},answer.document,merged.conflicts);
        labRefreshAttendance();return false;
      }
      labDirty=!labEqual(data,labBase.state);
      labRememberDraft();labRefreshAttendance();
      labUpdateNotice(labDirty?'Cambios locales pendientes…':'Cuaderno LAB · guardado y sincronizado');
      if(labDirty)labSchedule();
      return true;
    }catch(err){
      labDirty=true;labRememberDraft();
      labUpdateNotice('No se pudo guardar. Se conserva el borrador local. '+String(err),'conflict');
      return false;
    }finally{labBusy=false;}
  }
  async function labPoll(){
    if(!labReady||labBusy||labDirty||labPolling||labConflict||nativeSaveTimer!==null)return;
    labPolling=true;
    const captured=labBase.revision;
    try{
      const remote=await nativeInvoke('lab_load_document');
      if(labBusy||labDirty||labConflict||labBase.revision!==captured||remote.revision===captured)return;
      if(!labEqual(labWithoutAttendance(labBase.state),labWithoutAttendance(remote.state))){
        labSetConflict('stale_document',labBase,remote);return;
      }
      // Only merge the changed attendance cells; never redraw other active forms.
      const merged=labMergeAttendance(labBase.state,data,remote.state);
      if(merged.conflicts.length){labSetConflict('attendance_conflict',labBase,remote,merged.conflicts);return;}
      data=merged.state;labBase=remote;
      labDirty=!labEqual(data,labBase.state);
      labRememberDraft();labRefreshAttendance();
      labUpdateNotice('Cuaderno LAB · asistencia actualizada desde iPad');
      if(labDirty)labSchedule();
    }catch(err){labUpdateNotice('Conexión con SQLite LAB interrumpida','conflict');}
    finally{labPolling=false;}
  }
  function labResolve(choice){
    if(!labConflict||labConflict.kind!=='attendance_conflict')return;
    if(!confirm(choice==='local'?'¿Aplicar las marcas del Mac en conflicto?':'¿Conservar las marcas del iPad en conflicto?'))return;
    const conflict=labConflict;
    data=labMergeAttendance(conflict.base.state,data,conflict.authority.state,choice,conflict.conflicts).state;
    labBase=conflict.authority;labConflict=null;labDirty=true;labRememberDraft();
    labRefreshAttendance();labUpdateNotice('Resolviendo conflicto…');labSchedule();
  }
  function labDownloadDraft(){
    const blob=new Blob([JSON.stringify({base:labConflict?.base||labBase,draft:data},null,2)],{type:'application/json'});
    const url=URL.createObjectURL(blob),a=document.createElement('a');a.href=url;a.download='Sidecar-LAB-borrador-ficticio.json';a.click();URL.revokeObjectURL(url);
  }
  function labReloadAuthority(){
    if(labConflict?.kind!=='stale_document'||!confirm('¿Descartar el borrador local y recargar la autoridad? Descárgalo antes si quieres conservarlo.'))return;
    labBase=labConflict.authority;data=labClone(labBase.state);labConflict=null;labDirty=false;labRememberDraft();
    renderAll();labUpdateNotice('Cuaderno LAB · sincronizado');
  }
  async function installSafeClose(){
    if(!nativeMode||!window.__TAURI__?.window?.getCurrentWindow)return;
    const appWindow=window.__TAURI__.window.getCurrentWindow();
    await appWindow.onCloseRequested(async event=>{
      if(labClosing)return;
      event.preventDefault();
      clearTimeout(nativeSaveTimer);nativeSaveTimer=null;
      await nativeSavePromise.catch(()=>false);
      if(labConflict||!(await labFlush())||labDirty){alert('Hay cambios sin confirmar. Resuelve o descarga el borrador antes de cerrar.');return;}
      labClosing=true;await appWindow.close();
    });
  }
  async function hydrateFromDatabase(){
    if(!nativeMode){labUpdateNotice('Vista sin base local · abre la aplicación Sidecar LAB','conflict');return;}
    try{
      labBase=await nativeInvoke('lab_load_document');
      data=labClone(labBase.state);labReady=true;
      const raw=localStorage.getItem(LAB_DRAFT_KEY);
      if(raw){
        const stored=JSON.parse(raw);
        if(stored?.base?.state?.sidecarLab==='fictional-v1'&&stored?.draft?.sidecarLab==='fictional-v1'){
          labBase=stored.base;data=stored.draft;labDirty=true;
          await labFlush();
        }
      }
      if(!labConflict&&!labDirty)labRememberDraft();
      updateDbStatus(true,await nativeInvoke('lab_status'));
      labUpdateNotice(labConflict?'Borrador pendiente de resolución':'Cuaderno LAB · SQLite activo',labConflict?'conflict':'normal');
      setInterval(labPoll,1200);
    }catch(err){labReady=false;labUpdateNotice('No se pudo abrir la base ficticia: '+String(err),'conflict');updateDbStatus(false,String(err));}
  }
