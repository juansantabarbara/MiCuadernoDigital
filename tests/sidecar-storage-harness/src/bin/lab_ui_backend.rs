//! Test-only process: browser exercises real state coordinator and bridge protocol
//! using the exact 0.4.12 normalizer and a private in-memory fictional DB.
use sidecar_storage_harness::state_sync::{self,Document};
use rusqlite::{params,Connection,Transaction};
use serde_json::{json,Value};
use std::io::{BufRead,Write};
#[path="../../../../src-tauri/src/sidecar/lab_protocol.rs"]
mod lab_protocol;
include!(concat!(env!("OUT_DIR"),"/normalizer.rs"));
const FIXTURE:&str=include_str!("../../../../prototypes/sidecar-integration/lab_fixture.json");
fn call(conn:&mut Connection,req:Value)->Result<Value,String>{
 let args=&req["args"];
 match req["cmd"].as_str(){
  Some("lab_load_document")=>serde_json::to_value(state_sync::load(conn)?).map_err(|e|e.to_string()),
  Some("lab_save_document")=>{
   let base:Document=serde_json::from_value(args["base"].clone()).map_err(|e|e.to_string())?;
   serde_json::to_value(state_sync::save_desktop(conn,&base,&args["incoming"],sync_normalized)?).map_err(|e|e.to_string())
  }
  Some("lab_status")=>Ok(json!("SQLite · fixture ficticio en memoria")),
  Some("bridge")=>lab_protocol::dispatch(conn,"test-secret",args.clone(),sync_normalized),
  _=>Err("Command not allowed".into())
 }
}
fn main(){
 let mut conn=Connection::open_in_memory().unwrap();
 conn.execute_batch(include_str!(concat!(env!("OUT_DIR"),"/schema.sql"))).unwrap();
 let fixture:Value=serde_json::from_str(FIXTURE).unwrap();
 let tx=conn.transaction().unwrap();sync_normalized(&tx,&fixture).unwrap();
 tx.execute("INSERT INTO app_state(id,state_json,updated_at) VALUES(1,?1,'lab')",params![FIXTURE]).unwrap();tx.commit().unwrap();
 let stdin=std::io::stdin();let mut stdout=std::io::stdout();
 for line in stdin.lock().lines(){let Ok(line)=line else{break};
  let res=serde_json::from_str(&line).map_err(|e|e.to_string()).and_then(|req|call(&mut conn,req));
  let output=match res{Ok(v)=>json!({"ok":true,"value":v}),Err(e)=>json!({"ok":false,"error":e})};
  writeln!(stdout,"{}",output).unwrap();stdout.flush().unwrap();
 }
}
