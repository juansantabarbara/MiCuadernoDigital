"""Isolated fictional attendance lab. No imports or access to the Cuaderno database."""
import contextlib
import datetime as dt
import http.server
import json
import pathlib
import sqlite3
import threading
import urllib.parse
import uuid

STUDENTS = [(f"demo-{i:02}", f"Alumno/a de prueba {i:02}") for i in range(1, 7)]
IDS = {i for i, _ in STUDENTS}
STATES = {"U", "P", "F", "R"}

def valid_day(value):
    try:
        return isinstance(value, str) and len(value) == 10 and dt.date.fromisoformat(value).isoformat() == value and 2000 <= int(value[:4]) <= 2100
    except (ValueError, TypeError):
        return False

def valid_operation(value):
    try:
        return isinstance(value, str) and str(uuid.UUID(value)) == value
    except (ValueError, TypeError, AttributeError):
        return False

class AttendanceStore:
    def __init__(self, path):
        self.path = pathlib.Path(path)
        # Explicitly limit the laboratory to its own file, not any real app DB.
        if self.path.name != "attendance-fictional.sqlite3" or self.path.is_symlink():
            raise ValueError("Solo se admite la base de datos ficticia del laboratorio")
        with contextlib.closing(self.connect()) as db, db:
            db.executescript("""
              CREATE TABLE IF NOT EXISTS marks(
                day TEXT NOT NULL, student TEXT NOT NULL, state TEXT NOT NULL,
                revision INTEGER NOT NULL, PRIMARY KEY(day,student));
              CREATE TABLE IF NOT EXISTS operations(
                device TEXT NOT NULL, operation TEXT NOT NULL,
                day TEXT NOT NULL, student TEXT NOT NULL, state TEXT NOT NULL,
                expected INTEGER NOT NULL, PRIMARY KEY(device,operation));
            """)
        self.path.chmod(0o600)

    def connect(self):
        db = sqlite3.connect(str(self.path), timeout=5)
        db.execute("PRAGMA synchronous=FULL")
        return db

    @staticmethod
    def _snapshot(db, day):
        rows = {student: (state, revision) for student,state,revision in db.execute(
            "SELECT student,state,revision FROM marks WHERE day=?", (day,))}
        return {"day":day,"students":[{"id":i,"name":name,"state":rows.get(i,("U",0))[0],
                "revision":rows.get(i,("U",0))[1]} for i,name in STUDENTS]}

    def snapshot(self, day):
        if not valid_day(day):
            raise ValueError("Fecha inválida")
        with contextlib.closing(self.connect()) as db:
            return self._snapshot(db, day)

    def change(self, device, req):
        day, student, state, op, expected = (req.get(k) for k in ("day","student","state","operation","expected"))
        if (not valid_day(day) or not isinstance(student,str) or student not in IDS
                or not isinstance(state,str) or state not in STATES or not valid_operation(op)
                or not isinstance(expected,str) or not expected.isascii() or not expected.isdecimal()
                or len(expected)>9):
            return {"ok":False,"error":"bad_request"}
        expected = int(expected)
        with contextlib.closing(self.connect()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            prior = db.execute("SELECT day,student,state,expected FROM operations WHERE device=? AND operation=?",
                               (device,op)).fetchone()
            if prior is not None:
                if prior != (day,student,state,expected):
                    return {"ok":False,"error":"operation_mismatch"}
                return {"ok":True,"message":"ATTENDANCE_SAVED","operation":op,
                        "replayed":True,"attendance":self._snapshot(db,day)}
            row = db.execute("SELECT revision FROM marks WHERE day=? AND student=?",(day,student)).fetchone()
            rev = row[0] if row else 0
            if rev != expected:
                return {"ok":False,"error":"conflict","operation":op,"attendance":self._snapshot(db,day)}
            db.execute("""INSERT INTO marks(day,student,state,revision) VALUES(?,?,?,?)
                          ON CONFLICT(day,student) DO UPDATE SET state=excluded.state,revision=excluded.revision""",
                       (day,student,state,rev+1))
            db.execute("INSERT INTO operations VALUES(?,?,?,?,?,?)",(device,op,day,student,state,expected))
            # The context manager commits both the mark and receipt before returning.
            return {"ok":True,"message":"ATTENDANCE_SAVED","operation":op,
                    "replayed":False,"attendance":self._snapshot(db,day)}

DASHBOARD = """<!doctype html>
<html lang="es"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Sidecar · Asistencia de prueba</title>
<style>
*{box-sizing:border-box}body{font-family:system-ui,-apple-system,sans-serif;background:#f4f6fa;color:#17233a;margin:0}
main{max-width:780px;padding:36px 22px;margin:auto}h1{font-size:clamp(25px,4vw,36px);margin:7px 0}
.eyebrow{font-size:13px;font-weight:650;color:#5f6b80}p{color:#5f6b80;line-height:1.55}
section{background:white;border:1px solid #e0e5ee;border-radius:16px;padding:20px;margin-top:18px}
header{display:flex;align-items:center;gap:12px;justify-content:space-between;flex-wrap:wrap}
input{font:inherit;padding:8px 10px;border:1px solid #ccd4e0;border-radius:8px}
#counts{display:grid;grid-template-columns:repeat(4,1fr);gap:8px;margin:18px 0}
.stat{padding:10px;background:#f4f6fa;border-radius:10px;text-align:center;font-size:12px}
.stat b{font-size:23px;display:block}.row{display:flex;justify-content:space-between;align-items:center;gap:12px;padding:14px 0;border-top:1px solid #edf0f5}.tag{border-radius:8px;padding:6px 10px;font-size:13px;font-weight:650;background:#edf0f5;color:#46556e}.P{background:#e2f5e9;color:#176b3f}.F{background:#fce8e7;color:#9e2924}.R{background:#fff0d6;color:#805700}
#status{font-size:13px;color:#51627a}#status.error{color:#a12727}@media(max-width:480px){main{padding:20px 12px}.stat{font-size:11px}}
</style>
<main><div class="eyebrow">MICUADERNO SIDECAR · LABORATORIO 4</div><h1>Asistencia de prueba</h1>
<p>Marca desde el iPad y observa el resultado guardado en este Mac. Todos los alumnos son ficticios.</p>
<section><header><label>Fecha <input type="date" id="day"></label><span id="status" role="status">Conectando…</span></header>
<div id="counts"></div><div id="rows"></div></section><p>Solo lectura · datos de este ordenador · ningún acceso al cuaderno real.</p>
</main><script>
const day=document.getElementById("day"),status=document.getElementById("status"),rows=document.getElementById("rows"),counts=document.getElementById("counts");
const labels={U:"Sin registrar",P:"Presente",F:"Falta",R:"Retraso"};
const now=new Date();day.value=[now.getFullYear(),String(now.getMonth()+1).padStart(2,"0"),String(now.getDate()).padStart(2,"0")].join("-");
let generation=0;
function render(s){
  const tally={U:0,P:0,F:0,R:0};
  rows.replaceChildren();
  for(const item of s.students){
    tally[item.state]++;
    const row=document.createElement("div");row.className="row";
    const name=document.createElement("strong");name.textContent=item.name;
    const tag=document.createElement("span");tag.className="tag "+item.state;tag.textContent=labels[item.state];
    row.append(name,tag);rows.append(row);
  }
  counts.replaceChildren();
  for(const key of ["P","F","R","U"]){
    const box=document.createElement("div");box.className="stat";
    const n=document.createElement("b");n.textContent=tally[key];box.append(n,labels[key]);counts.append(box);
  }
}
async function refresh(){
  const mine=++generation, requested=day.value;if(!requested)return;
  try{
    const res=await fetch("/snapshot?day="+encodeURIComponent(requested),{cache:"no-store"});
    if(!res.ok)throw Error("No disponible");
    const result=await res.json();
    if(mine!==generation||day.value!==requested)return;
    render(result);status.className="";status.textContent="Actualizado · "+new Date().toLocaleTimeString("es-ES");
  }catch(e){if(mine===generation){status.className="error";status.textContent="Sin conexión · vista anterior";}}
}
day.addEventListener("change",()=>{rows.replaceChildren();counts.replaceChildren();refresh()});
refresh();setInterval(refresh,1200);
</script></html>"""

class DashboardHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        # Loopback only, and reject external Host values (including DNS rebinding).
        if self.headers.get("Host") != f"127.0.0.1:{self.server.server_port}":
            self.send_error(403);return
        parsed = urllib.parse.urlsplit(self.path)
        if parsed.path == "/":
            data, kind = DASHBOARD.encode(), "text/html; charset=utf-8"
        elif parsed.path == "/snapshot":
            day = urllib.parse.parse_qs(parsed.query).get("day",[""])[0]
            if not valid_day(day):
                self.send_error(400);return
            data, kind = json.dumps(self.server.store.snapshot(day)).encode(), "application/json"
        else:
            self.send_error(404);return
        self.send_response(200)
        self.send_header("Content-Type",kind)
        self.send_header("Content-Length",str(len(data)))
        self.send_header("Cache-Control","no-store")
        self.send_header("X-Content-Type-Options","nosniff")
        self.send_header("Content-Security-Policy","default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'")
        self.end_headers();self.wfile.write(data)

def start_dashboard(store):
    server=http.server.ThreadingHTTPServer(("127.0.0.1",0),DashboardHandler)
    server.store=store
    thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
    return server,thread
