//! Local JSON protocol for the isolated Cuaderno LAB. No network authority here.
use super::state_sync::{self,AttendanceChange,AttendanceSave};
use serde_json::{json,Value};
fn fixed_eq(a:&str,b:&str)->bool{
 if a.len()!=b.len(){return false}
 a.bytes().zip(b.bytes()).fold(0u8,|acc,(a,b)|acc|(a^b))==0
}
fn projection(day:state_sync::AttendanceDay)->Value{
 let mut value=serde_json::to_value(day).expect("serializable day");value["source"]=json!("cuaderno-lab");value
}
pub fn dispatch(conn:&mut rusqlite::Connection,secret:&str,request:Value,sync:fn(&rusqlite::Transaction<'_>,&Value)->Result<(),String>)->Result<Value,String>{
 if !request["secret"].as_str().map(|s|fixed_eq(s,secret)).unwrap_or(false){return Ok(json!({"ok":false,"error":"unauthorized"}))}
 match request["action"].as_str(){
  Some("snapshot")=>{
    let day=request["day"].as_str().ok_or("Fecha inválida")?;
    let snapshot=state_sync::attendance_day(conn,day)?;
    Ok(json!({"ok":true,"attendance":projection(snapshot)}))
  }
  Some("change")=>{
    let change:AttendanceChange=serde_json::from_value(request["change"].clone()).map_err(|e|e.to_string())?;
    let result=state_sync::apply_attendance(conn,&change,sync)?;
    Ok(match result{
      AttendanceSave::Saved{attendance,operation,replayed}=>json!({"ok":true,"message":"ATTENDANCE_SAVED","attendance":projection(attendance),"operation":operation,"replayed":replayed}),
      AttendanceSave::Conflict{attendance,operation}=>json!({"ok":false,"error":"conflict","attendance":projection(attendance),"operation":operation}),
      AttendanceSave::OperationMismatch=>json!({"ok":false,"error":"operation_mismatch"}),
      AttendanceSave::UnknownStudent=>json!({"ok":false,"error":"bad_request"}),
    })
  }
  _=>Ok(json!({"ok":false,"error":"bad_request"}))
 }
}
