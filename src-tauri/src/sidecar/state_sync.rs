//! Sidecar integration storage laboratory.
//! All changes go through one SQLite transaction. No network listener and no
//! production command calls this module yet. The CI harness uses the exact
//! schema and normalizer from MiCuadernoDigital 0.4.12 with fictional fixtures.
use chrono::{NaiveDate, Utc};
use rusqlite::{params, Connection, OptionalExtension, Transaction, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, BTreeSet};

type Cell = (String, String); // date, student
type Marks = BTreeMap<Cell, String>;
type SyncNormalized = fn(&Transaction<'_>, &Value) -> Result<(), String>;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Document {
    pub state: Value,
    pub revision: i64,
    pub attendance_revisions: BTreeMap<String, BTreeMap<String, i64>>,
}
impl Document {
    fn cell_revision(&self, cell: &Cell) -> i64 {
        self.attendance_revisions.get(&cell.0).and_then(|d| d.get(&cell.1)).copied().unwrap_or(0)
    }
}
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Conflict {
    pub day: String,
    pub student: String,
    pub base: Option<String>,
    pub current: Option<String>,
    pub proposed: Option<String>,
    pub revision: i64,
}
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "result", rename_all = "snake_case")]
pub enum DesktopSave {
    Saved { document: Document },
    AttendanceConflict { document: Document, conflicts: Vec<Conflict> },
    StaleDocument { document: Document },
}
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AttendanceChange {
    pub device: String,
    pub operation: String,
    pub day: String,
    pub student: String,
    /// P/F/R, or U (remove explicit mark).
    pub state: String,
    pub expected: i64,
}
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct AttendanceRow {
    pub id: String,
    pub name: String,
    pub state: String,
    pub revision: i64,
}
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct AttendanceDay {
    pub day: String,
    pub students: Vec<AttendanceRow>,
}
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "result", rename_all = "snake_case")]
pub enum AttendanceSave {
    Saved { attendance: AttendanceDay, operation: String, replayed: bool },
    Conflict { attendance: AttendanceDay, operation: String },
    OperationMismatch,
    UnknownStudent,
}

fn sql<T>(result: rusqlite::Result<T>) -> Result<T, String> {
    result.map_err(|e| e.to_string())
}
fn encode(v: &Value) -> Result<String, String> {
    serde_json::to_string(v).map_err(|e| e.to_string())
}
fn decode(s: &str) -> Result<Value, String> {
    serde_json::from_str(s).map_err(|e| e.to_string())
}
fn schema(conn: &Connection) -> Result<(), String> {
    sql(conn.execute_batch("
        CREATE TABLE IF NOT EXISTS sidecar_state_revision(
          id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL);
        INSERT OR IGNORE INTO sidecar_state_revision(id,revision) VALUES(1,0);
        CREATE TABLE IF NOT EXISTS sidecar_attendance_revisions(
          date TEXT NOT NULL,student_id TEXT NOT NULL,revision INTEGER NOT NULL,
          PRIMARY KEY(date,student_id));
        CREATE TABLE IF NOT EXISTS sidecar_attendance_receipts(
          device TEXT NOT NULL,operation TEXT NOT NULL,request_json TEXT NOT NULL,
          created_at TEXT NOT NULL, PRIMARY KEY(device,operation));
    "))
}
fn check_day(day: &str) -> bool {
 day.len()==10 &&
 NaiveDate::parse_from_str(day,"%Y-%m-%d").map(|d| d.format("%Y-%m-%d").to_string()==day).unwrap_or(false)
}
fn valid_status(state: &str) -> bool { matches!(state,"P"|"F"|"R") }
fn valid_uuid(s: &str) -> bool {
    s.len()==36 && s.bytes().enumerate().all(|(i,b)| {
        if matches!(i,8|13|18|23) { b==b'-' } else { b.is_ascii_digit() || (b'a'..=b'f').contains(&b) }
    })
}
fn flatten(root: &Value) -> Result<Marks, String> {
    let mut out=Marks::new();
    if let Some(att)=root.get("attendance") {
        let map=att.as_object().ok_or("Malformed attendance object")?;
        for (day, rows) in map {
            let rows=rows.as_object().ok_or("Malformed attendance day")?;
            for (id,status) in rows {
                let state=status.as_str().ok_or("Malformed attendance mark")?;
                out.insert((day.clone(),id.clone()),state.to_owned());
            }
        }
    }
    Ok(out)
}
fn nest(marks: &Marks) -> Value {
    let mut days=Map::new();
    for ((day,student),state) in marks {
        let object=days.entry(day.clone()).or_insert_with(|| Value::Object(Map::new()));
        object.as_object_mut().expect("created as object").insert(student.clone(),json!(state));
    }
    Value::Object(days)
}
fn students(root: &Value) -> Result<BTreeSet<String>,String> {
    let list=root.get("students").and_then(Value::as_array).ok_or("Missing student array")?;
    let mut ids=BTreeSet::new();
    for st in list {
        let id=st.get("id").and_then(Value::as_str).filter(|s|!s.is_empty()).ok_or("Invalid student id")?;
        if !ids.insert(id.to_owned()) {return Err("Duplicate student id".into())}
    }
    Ok(ids)
}
fn stripped(root: &Value) -> Result<Value,String> {
    let mut copy=root.clone();
    copy.as_object_mut().ok_or("Invalid state")?.remove("attendance");
    for student in copy.get_mut("students").and_then(Value::as_array_mut).ok_or("Missing student array")? {
        student.as_object_mut().ok_or("Invalid student")?.remove("attendance");
    }
    Ok(copy)
}
fn changed(before:&Marks, after:&Marks) -> BTreeSet<Cell> {
    before.keys().chain(after.keys()).filter(|k| before.get(*k)!=after.get(*k)).cloned().collect()
}
fn recalc(root:&mut Value, marks:&Marks, affected:&BTreeSet<String>) -> Result<(),String> {
    for st in root.get_mut("students").and_then(Value::as_array_mut).ok_or("Missing student array")? {
        let id=st.get("id").and_then(Value::as_str).ok_or("Invalid student id")?;
        if !affected.contains(id) {continue}
        let (mut total,mut present)=(0i64,0i64);
        for ((_,sid),state) in marks {
            if sid==id && valid_status(state) {total+=1;if state!="F" {present+=1}}
        }
        // Null explicitly means no observed attendance, not a fictional 0% or 100%.
        st.as_object_mut().ok_or("Invalid student")?.insert("attendance".into(),
            if total==0 {Value::Null}else{json!((present*100+total/2)/total)});
    }
    Ok(())
}
fn read_doc(tx:&Transaction<'_>) -> Result<Document,String> {
    let raw:String=sql(tx.query_row("SELECT state_json FROM app_state WHERE id=1",[],|r|r.get(0)))?;
    let revision=sql(tx.query_row("SELECT revision FROM sidecar_state_revision WHERE id=1",[],|r|r.get(0)))?;
    let mut stmt=sql(tx.prepare("SELECT date,student_id,revision FROM sidecar_attendance_revisions"))?;
    let rows=sql(stmt.query_map([],|r|Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,i64>(2)?))))?;
    let mut attendance_revisions=BTreeMap::<String,BTreeMap<String,i64>>::new();
    for row in rows {
        let (day,id,rev)=sql(row)?;
        attendance_revisions.entry(day).or_default().insert(id,rev);
    }
    let state=decode(&raw)?;
    students(&state)?;flatten(&state)?;
    Ok(Document{state,revision,attendance_revisions})
}
fn store_doc(tx:&Transaction<'_>, current:&Document, state:&Value, sync:SyncNormalized) -> Result<Document,String> {
    if current.state==*state {return Ok(current.clone())}
    let delta=changed(&flatten(&current.state)?, &flatten(state)?);
    let next=current.revision.checked_add(1).ok_or("Revision exhausted")?;
    // Use the real 0.4.12 normalizer, not a parallel source of truth.
    sync(tx,state)?;
    sql(tx.execute("UPDATE app_state SET state_json=?1,updated_at=?2 WHERE id=1",params![encode(state)?,Utc::now().to_rfc3339()]))?;
    sql(tx.execute("UPDATE sidecar_state_revision SET revision=?1 WHERE id=1",params![next]))?;
    for (day,id) in delta {
        sql(tx.execute("INSERT INTO sidecar_attendance_revisions(date,student_id,revision) VALUES(?1,?2,?3)
                       ON CONFLICT(date,student_id) DO UPDATE SET revision=excluded.revision",
                       params![day,id,next]))?;
    }
    read_doc(tx)
}

/// Consistent snapshot for a desktop window; metadata is initialized only on
/// the explicitly selected laboratory DB. Existing marks start at revision 0.
pub fn load(conn:&mut Connection) -> Result<Document,String> {
    schema(conn)?;
    let tx=sql(conn.transaction())?;
    let doc=read_doc(&tx)?;
    sql(tx.commit())?;
    Ok(doc)
}

/// Merge only intentional desktop attendance edits. A full desktop save never
/// copies stale attendance back over the authority. Any real conflict rejects
/// the whole save so the local editor can retain and resolve its unsaved draft.
pub fn save_desktop(conn:&mut Connection, base:&Document, incoming:&Value, sync:SyncNormalized) -> Result<DesktopSave,String> {
    schema(conn)?;
    let tx=sql(conn.transaction_with_behavior(TransactionBehavior::Immediate))?;
    let current=read_doc(&tx)?;
    let base_marks=flatten(&base.state)?;
    let proposed=flatten(incoming)?;
    let current_marks=flatten(&current.state)?;
    let before=students(&base.state)?;
    let after=students(incoming)?;
    // Remote attendance only changes marks + derived student attendance.
    // Refuse to overwrite any concurrent unrelated edit.
    if base.revision>current.revision
        || (base.revision==current.revision && base.state!=current.state)
        || stripped(&base.state)?!=stripped(&current.state)? {
        return Ok(DesktopSave::StaleDocument{document:current});
    }
    let local_delta=changed(&base_marks,&proposed);
    let mut merged=current_marks.clone();
    let mut conflicts=Vec::new();
    // Removing a student must not conceal a newly written remote mark.
    let removed:BTreeSet<_>=before.difference(&after).cloned().collect();
    let mut to_compare=local_delta.clone();
    for cell in current_marks.keys().chain(base_marks.keys()) {
        if removed.contains(&cell.1) {to_compare.insert(cell.clone());}
    }
    for cell in &to_compare {
        let old=base_marks.get(cell);
        let now=current_marks.get(cell);
        let new=proposed.get(cell);
        let real_edit=local_delta.contains(cell);
        if (base.cell_revision(cell)!=current.cell_revision(cell) || old!=now)
            && (removed.contains(&cell.1)||(real_edit && now!=new)) {
            conflicts.push(Conflict{day:cell.0.clone(),student:cell.1.clone(),base:old.cloned(),
                current:now.cloned(),proposed:new.cloned(),revision:current.cell_revision(cell)});
            continue
        }
        if real_edit {
            if let Some(state)=new {
                if !valid_status(state)||!check_day(&cell.0)||!after.contains(&cell.1) {
                    return Err("Invalid new attendance mark".into())
                }
                merged.insert(cell.clone(),state.clone());
            }else{merged.remove(cell);}
        }
    }
    if !conflicts.is_empty(){return Ok(DesktopSave::AttendanceConflict{document:current,conflicts})}
    let mut state=incoming.clone();
    // An untouched mark (including any legacy value) comes from current, not the desktop snapshot.
    state.as_object_mut().ok_or("Invalid state")?.insert("attendance".into(),nest(&merged));
    let mut affected:BTreeSet<String>=changed(&base_marks,&merged).into_iter().chain(local_delta)
        .map(|(_,sid)|sid).collect();
    // A remote P -> F -> P (or mark -> unmark) still changed the authoritative
    // revision even if the resulting visible marks match the desktop baseline.
    for (day,revisions) in &current.attendance_revisions {
        for (id,rev) in revisions {
            if base.cell_revision(&(day.clone(),id.clone()))!=*rev {
                affected.insert(id.clone());
            }
        }
    }
    // Preserve the authority's summary on untouched students, including legacy
    // summary values where the underlying historical records are absent.
    let authoritative_metrics:BTreeMap<String,Value>=current.state["students"].as_array().ok_or("Missing students")?
        .iter().filter_map(|st|Some((st["id"].as_str()?.to_owned(),st.get("attendance")?.clone()))).collect();
    for student in state.get_mut("students").and_then(Value::as_array_mut).ok_or("Missing students")? {
        let id=student["id"].as_str().ok_or("Invalid student id")?.to_owned();
        if !affected.contains(&id) {
            if let Some(metric)=authoritative_metrics.get(&id) {
                student.as_object_mut().ok_or("Invalid student")?.insert("attendance".into(),metric.clone());
            }
        }
    }
    recalc(&mut state,&merged,&affected)?;
    let document=store_doc(&tx,&current,&state,sync)?;
    sql(tx.commit())?;
    Ok(DesktopSave::Saved{document})
}
fn project_day(doc:&Document, day:&str) -> Result<AttendanceDay,String> {
    if !check_day(day){return Err("Invalid date".into())}
    let marks=flatten(&doc.state)?;
    let mut rows=Vec::new();
    for st in doc.state.get("students").and_then(Value::as_array).ok_or("Missing students")? {
        let id=st["id"].as_str().ok_or("Invalid student id")?.to_owned();
        let name=st["name"].as_str().ok_or("Invalid name")?.to_owned();
        let cell=(day.to_owned(),id.clone());
        rows.push(AttendanceRow{id,name,state:marks.get(&cell).filter(|s|valid_status(s)).cloned().unwrap_or_else(||"U".into()),revision:doc.cell_revision(&cell)});
    }
    Ok(AttendanceDay{day:day.into(),students:rows})
}
pub fn attendance_day(conn:&mut Connection,day:&str)->Result<AttendanceDay,String>{
    project_day(&load(conn)?,day)
}

/// Apply a validated operation from an already-authorized device. Authorization
/// is deliberately a separate layer; this module exposes no network surface.
pub fn apply_attendance(conn:&mut Connection, change:&AttendanceChange, sync:SyncNormalized)->Result<AttendanceSave,String>{
    if !valid_uuid(&change.device)||!valid_uuid(&change.operation)||!check_day(&change.day)
      || !(valid_status(&change.state)||change.state=="U")||change.expected<0||change.student.is_empty(){
        return Err("Invalid attendance request".into())
    }
    schema(conn)?;
    let tx=sql(conn.transaction_with_behavior(TransactionBehavior::Immediate))?;
    let current=read_doc(&tx)?;
    let request_json=serde_json::to_string(change).map_err(|e|e.to_string())?;
    let previous:Option<String>=sql(tx.query_row("SELECT request_json FROM sidecar_attendance_receipts WHERE device=?1 AND operation=?2",
        params![change.device,change.operation],|r|r.get(0)).optional())?;
    if let Some(previous)=previous{
        if previous!=request_json{return Ok(AttendanceSave::OperationMismatch)}
        return Ok(AttendanceSave::Saved{attendance:project_day(&current,&change.day)?,operation:change.operation.clone(),replayed:true});
    }
    if !students(&current.state)?.contains(&change.student){return Ok(AttendanceSave::UnknownStudent)}
    let cell=(change.day.clone(),change.student.clone());
    if current.cell_revision(&cell)!=change.expected{
        return Ok(AttendanceSave::Conflict{attendance:project_day(&current,&change.day)?,operation:change.operation.clone()})
    }
    let mut state=current.state.clone();
    let mut marks=flatten(&state)?;
    if change.state=="U"{marks.remove(&cell);}else{marks.insert(cell,change.state.clone());}
    state.as_object_mut().ok_or("Invalid state")?.insert("attendance".into(),nest(&marks));
    recalc(&mut state,&marks,&BTreeSet::from([change.student.clone()]))?;
    let document=store_doc(&tx,&current,&state,sync)?;
    sql(tx.execute("INSERT INTO sidecar_attendance_receipts(device,operation,request_json,created_at) VALUES(?1,?2,?3,?4)",
        params![change.device,change.operation,request_json,Utc::now().to_rfc3339()]))?;
    let attendance=project_day(&document,&change.day)?;
    sql(tx.commit())?;
    Ok(AttendanceSave::Saved{attendance,operation:change.operation.clone(),replayed:false})
}
