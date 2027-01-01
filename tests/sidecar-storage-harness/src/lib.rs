#[path="../../../src-tauri/src/sidecar/state_sync.rs"]
pub mod state_sync;

#[cfg(test)]
mod tests {
    use super::state_sync::*;
    use rusqlite::{params,Connection,Transaction};
    use serde_json::{json,Value};
    use std::{fs,path::PathBuf,sync::{Arc,Barrier},thread,time::{Duration,SystemTime,UNIX_EPOCH}};
    include!(concat!(env!("OUT_DIR"),"/normalizer.rs"));

    const DAY:&str="2027-01-08";
    const OTHER:&str="2027-01-09";
    const A:&str="aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
    const B:&str="bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb";
    fn fixture()->Value {
        json!({
            "students":[
              {"id":"demo-01","name":"Alumno/a ficticio 01","attendance":100,"status":"Prueba","strengths":[],"difficulties":[]},
              {"id":"demo-02","name":"Alumno/a ficticio 02","attendance":100,"status":"Prueba","strengths":[],"difficulties":[]},
              {"id":"demo-03","name":"Alumno/a ficticio 03","attendance":100,"status":"Prueba","strengths":[],"difficulties":[]}
            ],
            "attendance":{(DAY):{"demo-01":"P"},(OTHER):{"demo-03":"R"}},
            "observations":[{"id":"obs-fake","date":DAY,"studentId":"demo-01","category":"Prueba","text":"Observación ficticia"}],
            "agenda":[{"id":"agenda-fake","date":DAY,"text":"Agenda ficticia","done":false}],
            "settings":{"mode":"diario","test":"preserve"},
            "units":[{"id":"unit-fake","title":"Unidad ficticia","sessions":[{"id":"session-fake","title":"Sesión ficticia","date":DAY}]}],
            "evidenceColumns":[{"id":"fake-col","label":"Evidencia ficticia"}],
            "evidence":{"demo-01":{"fake-col":"A"}},
            "workplansSentinel":{"keep":"do not alter"}
        })
    }
    fn initialize(c:&mut Connection){
        c.execute_batch(include_str!(concat!(env!("OUT_DIR"),"/schema.sql"))).unwrap();
        let state=fixture();
        let tx=c.transaction().unwrap();
        sync_normalized(&tx,&state).unwrap();
        tx.execute("INSERT INTO app_state(id,state_json,updated_at) VALUES(1,?1,'fixture')",params![state.to_string()]).unwrap();
        tx.commit().unwrap();
    }
    fn db()->Connection{let mut c=Connection::open_in_memory().unwrap();initialize(&mut c);c}
    fn op(device:&str,n:u64,day:&str,student:&str,state:&str,expected:i64)->AttendanceChange{
        AttendanceChange{device:device.into(),operation:format!("12345678-0000-0000-0000-{n:012x}"),
            day:day.into(),student:student.into(),state:state.into(),expected}
    }
    fn saved(result:DesktopSave)->Document{match result{DesktopSave::Saved{document}=>document,other=>panic!("expected saved: {other:?}")}}
    fn actual(c:&Connection,day:&str,id:&str)->Option<String>{
        use rusqlite::OptionalExtension;
        c.query_row("SELECT status FROM attendance_entries WHERE date=?1 AND student_id=?2",params![day,id],|r|r.get(0)).optional().unwrap()
    }
    fn assert_consistent(c:&Connection,doc:&Document){
        let mut stmt=c.prepare("SELECT date,student_id,status FROM attendance_entries").unwrap();
        let rows:Vec<(String,String,String)>=stmt.query_map([],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?))).unwrap().map(Result::unwrap).collect();
        let mut count=0;
        for (day,values) in doc.state["attendance"].as_object().unwrap(){
            for (id,state) in values.as_object().unwrap(){
                assert!(rows.contains(&(day.clone(),id.clone(),state.as_str().unwrap().into())));
                count+=1;
            }
        }
        assert_eq!(rows.len(),count);
        let raw:String=c.query_row("SELECT state_json FROM app_state WHERE id=1",[],|r|r.get(0)).unwrap();
        assert_eq!(serde_json::from_str::<Value>(&raw).unwrap(),doc.state);
    }
    #[test]
    fn stale_desktop_save_preserves_remote_and_other_modules(){
        let mut c=db();
        let base=load(&mut c).unwrap();
        let r=apply_attendance(&mut c,&op(A,1,DAY,"demo-01","F",0),sync_normalized).unwrap();
        assert!(matches!(r,AttendanceSave::Saved{replayed:false,..}));
        // Mac has not seen the iPad's F; changes only agenda and student 02.
        let mut incoming=base.state.clone();
        incoming["agenda"][0]["text"]=json!("Agenda editada en Mac");
        incoming["attendance"][DAY]["demo-02"]=json!("R");
        let merged=saved(save_desktop(&mut c,&base,&incoming,sync_normalized).unwrap());
        assert_eq!(merged.state["attendance"][DAY]["demo-01"],"F");
        assert_eq!(merged.state["attendance"][DAY]["demo-02"],"R");
        assert_eq!(merged.state["attendance"][OTHER]["demo-03"],"R");
        assert_eq!(merged.state["students"][0]["attendance"],0);
        assert_eq!(merged.state["students"][1]["attendance"],100);
        assert_eq!(merged.state["agenda"][0]["text"],"Agenda editada en Mac");
        for key in ["units","observations","evidence","evidenceColumns","settings","workplansSentinel"]{
            assert_eq!(merged.state[key],base.state[key],"{key} changed");
        }
        assert_consistent(&c,&merged);
        assert_eq!(actual(&c,DAY,"demo-01").as_deref(),Some("F"));
        assert_eq!(c.query_row("SELECT COUNT(*) FROM grades",[],|r|r.get::<_,i64>(0)).unwrap(),1);
    }
    #[test]
    fn conflicting_edit_never_overwrites_or_partially_commits(){
        let mut c=db();
        let base=load(&mut c).unwrap();
        apply_attendance(&mut c,&op(A,2,DAY,"demo-01","F",0),sync_normalized).unwrap();
        let mut draft=base.state.clone();
        draft["attendance"][DAY]["demo-01"]=json!("R");
        draft["agenda"][0]["text"]=json!("Uncommitted draft");
        let result=save_desktop(&mut c,&base,&draft,sync_normalized).unwrap();
        let DesktopSave::AttendanceConflict{document,conflicts}=result else{panic!("must conflict")};
        assert_eq!(conflicts.len(),1);
        assert_eq!(conflicts[0].current.as_deref(),Some("F"));
        assert_eq!(conflicts[0].proposed.as_deref(),Some("R"));
        assert_eq!(document.state["agenda"][0]["text"],"Agenda ficticia");
        assert_eq!(load(&mut c).unwrap(),document);
        assert_consistent(&c,&document);
    }
    #[test]
    fn desktop_edit_advances_cell_revision_and_remote_conflicts(){
        let mut c=db();let base=load(&mut c).unwrap();
        let mut new=base.state.clone();new["attendance"][DAY]["demo-01"]=json!("R");
        let desktop=saved(save_desktop(&mut c,&base,&new,sync_normalized).unwrap());
        assert!(desktop.attendance_revisions[DAY]["demo-01"]>0);
        let response=apply_attendance(&mut c,&op(A,3,DAY,"demo-01","F",0),sync_normalized).unwrap();
        assert!(matches!(response,AttendanceSave::Conflict{..}));
        assert_eq!(actual(&c,DAY,"demo-01").as_deref(),Some("R"));
    }
    #[test]
    fn lost_receipt_replay_and_clear_are_durable(){
        let mut c=db();
        let first=op(A,4,DAY,"demo-01","F",0);
        let r=apply_attendance(&mut c,&first,sync_normalized).unwrap();
        let AttendanceSave::Saved{attendance,..}=r else{panic!("must save")};
        let rev=attendance.students[0].revision;
        let second=op(B,5,DAY,"demo-01","U",rev);
        let r=apply_attendance(&mut c,&second,sync_normalized).unwrap();
        let AttendanceSave::Saved{attendance,..}=r else{panic!("must clear")};
        assert_eq!(attendance.students[0].state,"U");
        assert!(attendance.students[0].revision>rev);
        let replay=apply_attendance(&mut c,&first,sync_normalized).unwrap();
        assert!(matches!(replay,AttendanceSave::Saved{replayed:true,..}));
        let doc=load(&mut c).unwrap();
        assert!(doc.state["students"][0]["attendance"].is_null());
        assert_eq!(actual(&c,DAY,"demo-01"),None);
        let mut tampered=first.clone();tampered.state="R".into();
        assert_eq!(apply_attendance(&mut c,&tampered,sync_normalized).unwrap(),AttendanceSave::OperationMismatch);
        assert_consistent(&c,&doc);
    }
    #[test]
    fn no_overwrite_other_desktop_data_and_no_orphan_new_mark(){
        let mut c=db();let base=load(&mut c).unwrap();
        let mut first=base.state.clone();first["settings"]["test"]=json!("other desktop");
        saved(save_desktop(&mut c,&base,&first,sync_normalized).unwrap());
        let mut stale=base.state.clone();stale["agenda"][0]["text"]=json!("Stale");
        assert!(matches!(save_desktop(&mut c,&base,&stale,sync_normalized).unwrap(),DesktopSave::StaleDocument{..}));
        assert_eq!(apply_attendance(&mut c,&op(A,6,DAY,"not-in-roster","P",0),sync_normalized).unwrap(),AttendanceSave::UnknownStudent);
        let base=load(&mut c).unwrap();
        apply_attendance(&mut c,&op(A,7,DAY,"demo-02","P",0),sync_normalized).unwrap();
        let mut deleted=base.state.clone();deleted["students"].as_array_mut().unwrap().remove(1);
        assert!(matches!(save_desktop(&mut c,&base,&deleted,sync_normalized).unwrap(),DesktopSave::AttendanceConflict{..}));
    }
    #[test]
    fn transaction_rollback_and_independent_connections(){
        fn broken(tx:&Transaction<'_>,state:&Value)->Result<(),String>{sync_normalized(tx,state)?;Err("injected failure".into())}
        let mut c=db();
        let base=load(&mut c).unwrap();
        let change=op(A,8,DAY,"demo-01","F",0);
        assert!(apply_attendance(&mut c,&change,broken).is_err());
        assert_eq!(load(&mut c).unwrap(),base);
        assert_eq!(c.query_row("SELECT COUNT(*) FROM sidecar_attendance_receipts",[],|r|r.get::<_,i64>(0)).unwrap(),0);
        assert_consistent(&c,&base);
        let path:PathBuf=std::env::temp_dir().join(format!("sidecar-fictional-{}-{}.sqlite3",std::process::id(),SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()));
        {
            let mut first=Connection::open(&path).unwrap();first.busy_timeout(Duration::from_secs(5)).unwrap();
            initialize(&mut first);load(&mut first).unwrap();
            let barrier=Arc::new(Barrier::new(2));
            let threads:Vec<_>=[op(A,9,DAY,"demo-01","F",0),op(B,10,DAY,"demo-01","R",0)].into_iter().map(|change|{
                let p=path.clone();let b=barrier.clone();
                thread::spawn(move||{let mut c=Connection::open(p).unwrap();c.busy_timeout(Duration::from_secs(5)).unwrap();b.wait();apply_attendance(&mut c,&change,sync_normalized).unwrap()})
            }).collect();
            let results:Vec<_>=threads.into_iter().map(|t|t.join().unwrap()).collect();
            assert_eq!(results.iter().filter(|r|matches!(r,AttendanceSave::Saved{..})).count(),1);
            assert_eq!(results.iter().filter(|r|matches!(r,AttendanceSave::Conflict{..})).count(),1);
            drop(first);
            let mut reopened=Connection::open(&path).unwrap();
            let doc=load(&mut reopened).unwrap();assert_consistent(&reopened,&doc);
            assert_eq!(reopened.query_row("SELECT COUNT(*) FROM sidecar_attendance_receipts",[],|r|r.get::<_,i64>(0)).unwrap(),1);
        }
        fs::remove_file(path).unwrap();
    }
    #[test]
    fn return_to_same_value_still_detects_aba_conflict(){
        let mut c=db();let base=load(&mut c).unwrap();
        apply_attendance(&mut c,&op(A,11,DAY,"demo-01","F",0),sync_normalized).unwrap();
        let revision=attendance_day(&mut c,DAY).unwrap().students[0].revision;
        apply_attendance(&mut c,&op(A,12,DAY,"demo-01","P",revision),sync_normalized).unwrap();
        let mut draft=base.state.clone();draft["attendance"][DAY]["demo-01"]=json!("R");
        assert!(matches!(save_desktop(&mut c,&base,&draft,sync_normalized).unwrap(),DesktopSave::AttendanceConflict{..}));
    }
}
