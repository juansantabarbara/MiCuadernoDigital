#!/usr/bin/env python3
"""Generate isolated test app from the pinned 0.4.12 source, in a disposable checkout."""
import hashlib,json,pathlib,re,sys

root=pathlib.Path(sys.argv[1] if len(sys.argv)>1 else ".").resolve()
here=pathlib.Path(__file__).resolve().parent
def read(rel):return (root/rel).read_text()
def replace_once(s,old,new):
    if s.count(old)!=1:raise RuntimeError("Missing or repeated source marker: "+old[:100])
    return s.replace(old,new,1)
def git_sha(p):
    data=p.read_bytes()
    return hashlib.sha1(f"blob {len(data)}\0".encode()+data).hexdigest()
assert git_sha(root/"dist/index.html")=="2a9fa94d57a4c1dc3e010fca43694f6369f44dd7"
assert git_sha(root/"src-tauri/src/lib.rs")=="2d5172e8e0631d212ecb217576c125b9272d2d6a"
LAB_ID="es.micuadernodigital.sidecar.integrationlab"
# Native Rust app: only lab commands registered. No updater, Google, Kanto,
# real credentials, file import or old whole-document save exposed.
p=root/"src-tauri/src/lib.rs";s=p.read_text()
a=s.index("fn db_path(");b=s.index("\nfn open_db",a)
s=s[:a]+'''fn db_path(app: &AppHandle) -> Result<PathBuf, String> {
    Ok(sidecar::lab_runtime::lab_dir(app)?.join("attendance-integration-fictional.sqlite3"))
}
'''+s[b:]
s=replace_once(s,'conn.pragma_update(None, "synchronous", "NORMAL")','conn.pragma_update(None, "synchronous", "FULL")')
a=s.index("#[cfg_attr(mobile, tauri::mobile_entry_point)]\npub fn run()")
s=s[:a]+'''#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .setup(|app| {
            let bridge=sidecar::lab_runtime::start(app.handle().clone()).map_err(std::io::Error::other)?;
            app.manage(bridge);
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            sidecar::lab_runtime::lab_load_document,
            sidecar::lab_runtime::lab_save_document,
            sidecar::lab_runtime::lab_status
        ])
        .run(tauri::generate_context!())
        .expect("error while running MiCuadernoDigital Sidecar LAB");
}
'''
p.write_text(s)
# The test harness extracts source SQL and normalizer; those functions are unchanged.
(root/"src-tauri/src/sidecar/mod.rs").write_text("pub mod state_sync;\npub mod lab_protocol;\npub mod lab_runtime;\n")
for f in ("lab_runtime.rs","lab_fixture.json"):
    (root/"src-tauri/src/sidecar"/f).write_bytes((here/f).read_bytes())
# Generate distinct config. No production updater plugin or endpoint or credentials.
p=root/"src-tauri/tauri.conf.json";cfg=json.loads(p.read_text())
cfg["identifier"]=LAB_ID
cfg["productName"]="MiCuadernoDigital Sidecar LAB"
cfg["app"]["windows"][0]["title"]="MiCuadernoDigital · Sidecar LAB (FICTICIO)"
cfg["app"]["security"]["csp"]="default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; connect-src ipc: http://ipc.localhost 'self'; font-src 'self' data:; object-src 'none'; base-uri 'none'"
cfg["bundle"]["createUpdaterArtifacts"]=False
cfg["bundle"]["targets"]=["app","dmg"]
cfg.pop("plugins",None)
p.write_text(json.dumps(cfg,indent=2))
# No updater or dialog permissions in lab. Keep the core permission for window-close IPC.
for file in (root/"src-tauri/capabilities").glob("*.json"):
    cap=json.loads(file.read_text())
    cap["permissions"]=[x for x in cap.get("permissions",[]) if not (isinstance(x,str) and (x.startswith("updater:") or x.startswith("dialog:")))]
    file.write_text(json.dumps(cap,indent=2))
p=root/"dist/index.html";s=p.read_text()
s=replace_once(s,"const STORAGE_KEY='micuadernodigital_v34_data';","const STORAGE_KEY='micuadernodigital_sidecar_lab_v1';")
s=replace_once(s,"const nativeInvoke=window.__TAURI__?.core?.invoke || null;","""const labNative=window.__TAURI__?.core?.invoke || null;
  const nativeInvoke=labNative?((cmd,args)=>['lab_load_document','lab_save_document','lab_status'].includes(cmd)?labNative(cmd,args):Promise.reject('No disponible en Sidecar LAB')):null;""")
a=s.index("  let nativeSaveTimer=null;");b=s.index("  function updateDbStatus",a)
s=s[:a]+(here/"lab_persistence.js").read_text()+s[b:]
a=s.index("  const demo={");b=s.index("\n  function normalizeUnit",a)
s=s[:a]+"  const demo="+(here/"lab_fixture.json").read_text().strip()+";\n"+s[b:]
# Prevent treating unknown attendance as 100%. The display labels are scoped to this lab.
s=replace_once(s,"(st.attendance??100)+'%'","(st.attendance==null?'—':st.attendance+'%')")
# Preserve existing integer summaries used in narrative, but avoid the old fake 100% in lab.
s=replace_once(s,"(data.students.find(x=>x.id===studentId)?.attendance??100)","(data.students.find(x=>x.id===studentId)?.attendance??0)")
# Show persistent status above existing content without replacing the habitual attendance/history UI.
marker='<section id="asistencia" class="section">'
banner='''<div id="lab-banner" style="position:sticky;top:0;z-index:90;background:#fff2ce;color:#513500;border:1px solid #e6bf50;border-radius:12px;padding:12px;margin:12px 0;font:inherit">
<strong>SIDECAR LAB · SOLO DATOS FICTICIOS</strong><div id="lab-message" role="status">Abriendo base de pruebas…</div>
<div id="lab-conflict-actions" hidden style="margin-top:8px"><button class="secondary" id="lab-keep-local">Aplicar marcas del Mac</button> <button class="secondary" id="lab-use-remote">Conservar marcas del iPad</button> <button class="secondary" id="lab-download">Descargar borrador</button> <button class="ghost" id="lab-reload">Recargar autoridad</button></div><button class="secondary" id="lab-retry" hidden>Reintentar guardado</button></div>'''
# Place in main immediately after tag, not inside attendance tab, so conflicts visible everywhere.
match=re.search(r'<main\b[^>]*>',s)
if not match:raise RuntimeError("No main element")
s=s[:match.end()]+banner+s[match.end():]
s=replace_once(s,"  await hydrateFromDatabase();\n  await installSafeClose();\n  syncGroupTimetable();\n  await refreshGoogleStatus();",
"""  document.querySelector('#lab-retry').onclick=()=>labQueueSave();
  document.querySelector('#lab-keep-local').onclick=()=>labResolve('local');
  document.querySelector('#lab-use-remote').onclick=()=>labResolve('remote');
  document.querySelector('#lab-download').onclick=labDownloadDraft;
  document.querySelector('#lab-reload').onclick=labReloadAuthority;
  for(const id of ['google-calendar-card','update-card','importar-datos','archivo-importar','restablecer-datos','exportar-datos','backup-interno','nuevo-alumno','editar-alumno','eliminar-alumno','nuevo-alumno-externo'])document.getElementById(id)?.setAttribute('hidden','');
  // Block imports, destructive roster mutations and remote commands even if invoked by some existing handler.
  await hydrateFromDatabase();
  await installSafeClose();""")
# original .hidden class may be overridden by layout rules; use hard hide for lab-only controls.
style='''<style>[hidden]{display:none!important}#lab-banner[data-kind="conflict"]{background:#ffdfdc;border-color:#cf7c73;color:#771b14} nav button[data-section="trabajo-autonomo"]{display:none!important}</style>'''
s=replace_once(s,"</head>",style+"</head>")
s=replace_once(s,"openSection('inicio');\n  updateDbStatus(nativeMode,nativeMode?'Base de datos local preparada.':'La app empaquetada usará SQLite local.');","openSection('asistencia');\n  updateDbStatus(nativeMode&&labReady,'Base SQLite de laboratorio · no es el cuaderno real.');")
# No direct real Kanto remote requests even from the browser; CSP also blocks external connections.
p.write_text(s)
print("Generated distinct Sidecar LAB; source originals were pinned and checked")
