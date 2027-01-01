//! Only included in the generated, distinct Sidecar LAB application.
//! The real application never opens this socket or these files.
use super::state_sync::{self,DesktopSave,Document};
use crate::{open_db,sync_normalized};
use rand::{distributions::Alphanumeric,Rng};
use rusqlite::params;
use serde_json::{json,Value};
use std::{fs,io::{Read,Write},net::{TcpListener,TcpStream},path::{Path,PathBuf},sync::{Arc,atomic::{AtomicBool,Ordering}},thread,time::Duration};
use tauri::{AppHandle,Manager};

pub const LAB_ID:&str="es.micuadernodigital.sidecar.integrationlab";
const MAX_FRAME:usize=16384;
const DESCRIPTOR:&str="sidecar-bridge.json";
const FIXTURE:&str=include_str!("lab_fixture.json");

pub fn lab_dir(app:&AppHandle)->Result<PathBuf,String>{
    if app.config().identifier!=LAB_ID{return Err("Identificador de laboratorio incorrecto".into())}
    let path=app.path().app_data_dir().map_err(|e|e.to_string())?;
    if path.file_name().and_then(|s|s.to_str())!=Some(LAB_ID){return Err("Directorio de laboratorio incorrecto".into())}
    fs::create_dir_all(&path).map_err(|e|e.to_string())?;
    if fs::symlink_metadata(&path).map_err(|e|e.to_string())?.file_type().is_symlink(){return Err("Directorio no seguro".into())}
    #[cfg(unix)] { use std::os::unix::fs::PermissionsExt;fs::set_permissions(&path,fs::Permissions::from_mode(0o700)).map_err(|e|e.to_string())?; }
    Ok(path)
}
fn verify_fixture(state:&Value)->Result<(),String>{
    if state["sidecarLab"]!="fictional-v1"{return Err("Se admite solo el cuaderno ficticio de laboratorio".into())}
    let students=state["students"].as_array().ok_or("Faltan alumnos de prueba")?;
    if students.len()!=6{return Err("El laboratorio usa exactamente seis alumnos ficticios".into())}
    for i in 1..=6{
        let id=format!("demo-{i:02}");let name=format!("Alumno/a de prueba {i:02}");
        if students.iter().filter(|s|s["id"].as_str()==Some(id.as_str())&&s["name"].as_str()==Some(name.as_str())).count()!=1{return Err("No se permiten cambios del alumnado ficticio".into())}
    }
    Ok(())
}
fn seed(app:&AppHandle)->Result<(),String>{
    let mut conn=open_db(app)?;
    let tx=conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate).map_err(|e|e.to_string())?;
    let count:i64=tx.query_row("SELECT COUNT(*) FROM app_state",[],|r|r.get(0)).map_err(|e|e.to_string())?;
    if count==0{
        let root:Value=serde_json::from_str(FIXTURE).map_err(|e|e.to_string())?;
        verify_fixture(&root)?;
        sync_normalized(&tx,&root)?;
        tx.execute("INSERT INTO app_state(id,state_json,updated_at) VALUES(1,?1,?2)",params![FIXTURE,chrono::Utc::now().to_rfc3339()]).map_err(|e|e.to_string())?;
    }else{
        let raw:String=tx.query_row("SELECT state_json FROM app_state WHERE id=1",[],|r|r.get(0)).map_err(|e|e.to_string())?;
        verify_fixture(&serde_json::from_str(&raw).map_err(|e|e.to_string())?)?;
    }
    tx.commit().map_err(|e|e.to_string())?;
    state_sync::load(&mut conn)?;
    Ok(())
}
#[tauri::command]
pub fn lab_load_document(app:AppHandle)->Result<Document,String>{
    let mut conn=open_db(&app)?;
    let doc=state_sync::load(&mut conn)?;
    verify_fixture(&doc.state)?;
    Ok(doc)
}
#[tauri::command]
pub fn lab_save_document(app:AppHandle,base:Document,incoming:Value)->Result<DesktopSave,String>{
    verify_fixture(&base.state)?;verify_fixture(&incoming)?;
    let mut conn=open_db(&app)?;
    verify_fixture(&state_sync::load(&mut conn)?.state)?;
    state_sync::save_desktop(&mut conn,&base,&incoming,sync_normalized)
}
#[tauri::command]
pub fn lab_status(app:AppHandle)->Result<String,String>{
    Ok(format!("SQLite · LAB FICTICIO · {}",lab_dir(&app)?.display()))
}

fn read_frame(stream:&mut TcpStream)->Result<Value,String>{
 let mut header=[0u8;4];stream.read_exact(&mut header).map_err(|e|e.to_string())?;
 let size=u32::from_be_bytes(header) as usize;
 if size==0||size>MAX_FRAME{return Err("Trama inválida".into())}
 let mut bytes=vec![0;size];stream.read_exact(&mut bytes).map_err(|e|e.to_string())?;
 serde_json::from_slice(&bytes).map_err(|e|e.to_string())
}
fn send_frame(stream:&mut TcpStream,value:&Value)->Result<(),String>{
 let bytes=serde_json::to_vec(value).map_err(|e|e.to_string())?;
 if bytes.is_empty()||bytes.len()>MAX_FRAME{return Err("Trama inválida".into())}
 stream.write_all(&(bytes.len() as u32).to_be_bytes()).and_then(|_|stream.write_all(&bytes)).map_err(|e|e.to_string())
}
fn dispatch(app:&AppHandle,secret:&str,request:Value)->Result<Value,String>{
 let mut conn=open_db(app)?;
 verify_fixture(&state_sync::load(&mut conn)?.state)?;
 super::lab_protocol::dispatch(&mut conn,secret,request,sync_normalized)
}
pub struct LabBridge{stop:Arc<AtomicBool>,descriptor:PathBuf,secret:String}
impl Drop for LabBridge{
 fn drop(&mut self){
  self.stop.store(true,Ordering::Relaxed);
  if let Ok(raw)=fs::read_to_string(&self.descriptor){
   if serde_json::from_str::<Value>(&raw).ok().and_then(|v|v["secret"].as_str().map(|s|s.to_owned())).as_deref()==Some(self.secret.as_str()){
    let _=fs::remove_file(&self.descriptor);
   }
  }
 }
}
fn private_descriptor(path:&Path,value:&Value)->Result<(),String>{
 let temp=path.with_extension(format!("tmp-{}",rand::thread_rng().sample_iter(&Alphanumeric).take(16).map(char::from).collect::<String>()));
 let mut opts=fs::OpenOptions::new();opts.write(true).create_new(true);
 #[cfg(unix)] { use std::os::unix::fs::OpenOptionsExt;opts.mode(0o600); }
 let result=(||->Result<(),String>{
 let mut f=opts.open(&temp).map_err(|e|e.to_string())?;
 f.write_all(value.to_string().as_bytes()).map_err(|e|e.to_string())?;
 f.sync_all().map_err(|e|e.to_string())?;
 fs::rename(&temp,path).map_err(|e|e.to_string())?;Ok(())})();
 if result.is_err(){let _=fs::remove_file(&temp);}result
}
pub fn start(app:AppHandle)->Result<LabBridge,String>{
 seed(&app)?;
 let dir=lab_dir(&app)?;
 let listener=TcpListener::bind(("127.0.0.1",0)).map_err(|e|e.to_string())?;
 listener.set_nonblocking(true).map_err(|e|e.to_string())?;
 let port=listener.local_addr().map_err(|e|e.to_string())?.port();
 let secret:String=rand::thread_rng().sample_iter(&Alphanumeric).take(64).map(char::from).collect();
 let descriptor=dir.join(DESCRIPTOR);
 private_descriptor(&descriptor,&json!({"mode":"fictional-v1","host":"127.0.0.1","port":port,"secret":secret}))?;
 let stop=Arc::new(AtomicBool::new(false));
 let thread_stop=stop.clone();let thread_secret=secret.clone();
 thread::spawn(move||{
  while !thread_stop.load(Ordering::Relaxed){
   match listener.accept(){
    Ok((mut stream,_))=>{
     let _=stream.set_read_timeout(Some(Duration::from_secs(3)));
     let _=stream.set_write_timeout(Some(Duration::from_secs(3)));
     if let Ok(req)=read_frame(&mut stream){
      let response=dispatch(&app,&thread_secret,req).unwrap_or_else(|_|json!({"ok":false,"error":"storage_unavailable"}));
      let _=send_frame(&mut stream,&response);
     }
    }
    Err(e) if e.kind()==std::io::ErrorKind::WouldBlock=>thread::sleep(Duration::from_millis(40)),
    Err(_)=>break,
   }
  }
 });
 Ok(LabBridge{stop,descriptor,secret})
}
