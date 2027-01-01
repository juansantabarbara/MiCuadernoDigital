use std::{env,fs,path::PathBuf};
fn main(){
    let original=PathBuf::from("../../src-tauri/src/lib.rs");
    println!("cargo:rerun-if-changed={}",original.display());
    let source=fs::read_to_string(original).expect("current Cuaderno source");
    // Run against the exact SQL and normalizer in the desktop app, not an
    // approximation. If the source layout changes, fail rather than guess.
    let sql_start=source.find("conn.execute_batch(r#\"").expect("schema start")+"conn.execute_batch(r#\"".len();
    let sql_end=sql_start+source[sql_start..].find("\"#).map_err").expect("schema end");
    let norm_start=source.find("fn sval(v: &Value").expect("normalizer start");
    let norm_end=norm_start+source[norm_start..].find("#[derive(Serialize)]\nstruct GoogleCalendarStatus").expect("normalizer end");
    let out=PathBuf::from(env::var("OUT_DIR").unwrap());
    fs::write(out.join("schema.sql"),&source[sql_start..sql_end]).unwrap();
    fs::write(out.join("normalizer.rs"),&source[norm_start..norm_end]).unwrap();
}
