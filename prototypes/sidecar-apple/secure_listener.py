#!/usr/bin/env python3
"""Second independent Sidecar laboratory. Standard TLS, certificate pinning, one-time
physical invitation and persistent token authentication. No pupil data."""
import argparse
import contextlib
import fcntl
import hashlib
import hmac
import json
import os
import pathlib
import secrets
import signal
import socket
import socketserver
import ssl
import struct
import subprocess
import threading
import time
import uuid
from attendance_demo import AttendanceStore, start_dashboard, valid_day
from cuaderno_bridge import CuadernoLabBridge

MAX_FRAME=8192
SERVICE_TYPE="_micuaderno._tcp"
ROOT=pathlib.Path.home()/"Library/Application Support/MiCuaderno Sidecar Lab"

def digest(data):
    return hashlib.sha256(data).hexdigest()

def exact(sock, count):
    chunks=bytearray()
    while len(chunks)<count:
        chunk=sock.recv(count-len(chunks))
        if not chunk: raise EOFError("Trama incompleta")
        chunks+=chunk
    return bytes(chunks)

def recv_frame(sock):
    size=struct.unpack("!I",exact(sock,4))[0]
    if not 0<size<=MAX_FRAME: raise ValueError("Tamaño incorrecto")
    obj=json.loads(exact(sock,size).decode("utf-8"))
    if not isinstance(obj,dict): raise ValueError("Petición incorrecta")
    return obj

def send_frame(sock,obj):
    data=json.dumps(obj,ensure_ascii=False,separators=(",",":")).encode()
    if not 0<len(data)<=MAX_FRAME: raise ValueError("Tamaño incorrecto")
    sock.sendall(struct.pack("!I",len(data))+data)

def is_hex(text,length):
    return isinstance(text,str) and len(text)==length and all(c in "0123456789abcdef" for c in text)

def valid_id(value):
    try: return isinstance(value,str) and str(uuid.UUID(value))==value.lower()
    except (ValueError,TypeError,AttributeError): return False

def atomic_json(path,value):
    temp=path.with_name(path.name+".tmp-"+secrets.token_hex(8))
    fd=os.open(temp,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
    try:
        with os.fdopen(fd,"w") as f:
            json.dump(value,f,ensure_ascii=False)
            f.flush();os.fsync(f.fileno())
        os.replace(temp,path)
    finally:
        with contextlib.suppress(FileNotFoundError): temp.unlink()

class AuthStore:
    def __init__(self,path,allow_pair=False,attendance=None):
        self.path=path
        self.attendance=attendance
        self.lock=threading.Lock()
        self.devices=json.loads(path.read_text()) if path.exists() else {}
        if not isinstance(self.devices,dict): raise ValueError("Registro de dispositivos no válido")
        self.invite=secrets.token_hex(24) if allow_pair else None
        self.expires=time.monotonic()+300
    def handle(self,req):
        kind=req.get("type")
        sid=req.get("device")
        if not valid_id(sid): return {"ok":False,"error":"bad_request"}
        sid=sid.lower()
        with self.lock:
            if kind=="pair":
                supplied=req.get("invite")
                if not self.invite or time.monotonic()>self.expires or not is_hex(supplied,48) or not hmac.compare_digest(supplied,self.invite):
                    return {"ok":False,"error":"invite_invalid"}
                token=secrets.token_hex(32)
                replacement=dict(self.devices)
                replacement[sid]={"token_hash":digest(token.encode()),"paired_at":int(time.time())}
                atomic_json(self.path,replacement)
                self.devices=replacement
                self.invite=None
                print("[EMPAREJADO] iPad autorizado; la invitación ha caducado",flush=True)
                return {"ok":True,"token":token}
            if kind in ("ping","attendance_set"):
                token=req.get("token")
                record=self.devices.get(sid,{})
                saved=record.get("token_hash","") if isinstance(record,dict) else ""
                if not is_hex(token,64) or not is_hex(saved,64) or not hmac.compare_digest(digest(token.encode()),saved):
                    return {"ok":False,"error":"unauthorized"}
                if kind=="attendance_set":
                    if self.attendance is None: return {"ok":False,"error":"demo_disabled"}
                    return self.attendance.change(sid,req)
                response={"ok":True,"message":"PONG"}
                if self.attendance is not None and "day" in req:
                    if not valid_day(req["day"]): return {"ok":False,"error":"bad_request"}
                    snapshot=self.attendance.snapshot(req["day"])
                    if snapshot is not None: response["attendance"]=snapshot
                return response
            return {"ok":False,"error":"bad_request"}

def identity(root):
    root.mkdir(mode=0o700,parents=True,exist_ok=True)
    if root.is_symlink() or root.stat().st_uid!=os.getuid(): raise RuntimeError("Directorio de laboratorio no seguro")
    os.chmod(root,0o700)
    cert=root/"server.crt";key=root/"server.key"
    if cert.exists()!=key.exists(): raise RuntimeError("Identidad incompleta. No se regenerará automáticamente.")
    if not cert.exists():
        subprocess.run(["/usr/bin/openssl","req","-x509","-newkey","rsa:2048","-nodes","-sha256","-days","1825","-subj","/CN=MiCuaderno Sidecar Lab", "-keyout",str(key),"-out",str(cert)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    if key.is_symlink() or cert.is_symlink(): raise RuntimeError("Identidad no segura")
    os.chmod(key,0o600);os.chmod(cert,0o600)
    fingerprint=digest(ssl.PEM_cert_to_DER_cert(cert.read_text()))
    ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version=ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(cert,key)
    return ctx,fingerprint

class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            self.request.settimeout(8)
            with self.server.tls.wrap_socket(self.request,server_side=True) as tls:
                req=recv_frame(tls)
                resp=self.server.auth.handle(req)
                send_frame(tls,resp)
                if req.get("type")=="ping" and resp.get("ok"):
                    print("[PING TLS OK]",time.strftime("%H:%M:%S"),flush=True)
                if req.get("type")=="attendance_set" and resp.get("ok"):
                    print("[ASISTENCIA FICTICIA GUARDADA]",req["day"],req["student"],req["state"],"(reintento)" if resp.get("replayed") else "",flush=True)
        except (OSError,ValueError,EOFError,ssl.SSLError):
            pass

class Server(socketserver.ThreadingMixIn,socketserver.TCPServer):
    daemon_threads=True
    allow_reuse_address=True
    def __init__(self,addr,tls,auth):
        self.tls=tls;self.auth=auth
        self.slots=threading.BoundedSemaphore(16)
        super().__init__(addr,Handler)
    def process_request(self,request,address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request);return
        try: super().process_request(request,address)
        except BaseException: self.slots.release();raise
    def process_request_thread(self,request,address):
        try: super().process_request_thread(request,address)
        finally: self.slots.release()

def show_invite(fingerprint,invite):
    token="MCD2:"+fingerprint+":"+invite
    print("\nInvitación de un solo uso (5 minutos). No compartas la captura.\n"+token+"\n",flush=True)
    qr=pathlib.Path(__file__).with_name("qr_display.swift")
    if qr.is_file():
        try: subprocess.run(["/usr/bin/xcrun","swift",str(qr)],input=token,text=True,check=True)
        except (OSError,subprocess.CalledProcessError): print("QR no disponible. Usa el código manual.")

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("--pair",action="store_true",help="Abrir una invitación de emparejamiento de un solo uso")
    parser.add_argument("--revoke-all",action="store_true",help="Quitar todos los dispositivos autorizados")
    mode=parser.add_mutually_exclusive_group()
    mode.add_argument("--attendance-demo",action="store_true",help="Activar asistencia ficticia y panel local de solo lectura")
    mode.add_argument("--cuaderno-lab",action="store_true",help="Conectar solamente con la aplicación aislada MiCuadernoDigital Sidecar LAB")
    args=parser.parse_args()
    if args.pair and args.revoke_all: parser.error("Acciones incompatibles")
    os.umask(0o077)
    ROOT.mkdir(mode=0o700,parents=True,exist_ok=True)
    if ROOT.is_symlink() or ROOT.stat().st_uid!=os.getuid(): raise RuntimeError("Directorio no seguro")
    os.chmod(ROOT,0o700)
    with (ROOT/"listener.lock").open("a") as lockfile:
        try: fcntl.flock(lockfile,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError: raise SystemExit("Detén antes el laboratorio que está funcionando (Ctrl+C).")
        store=ROOT/"devices.json"
        if args.revoke_all:
            atomic_json(store,{})
            print("Dispositivos revocados. Inicia --pair para autorizar uno nuevo.")
            return
        tls,fingerprint=identity(ROOT)
        attendance=CuadernoLabBridge() if args.cuaderno_lab else (AttendanceStore(ROOT/"attendance-fictional.sqlite3") if args.attendance_demo else None)
        auth=AuthStore(store,args.pair,attendance)
        name="MiCuadernoDigital Seguro "+fingerprint[:8]
        with Server(("0.0.0.0",0),tls,auth) as server:
            port=server.server_address[1]
            # IPv4 same-LAN lab. Apple's DNS-SD resolves the local address.
            advertisement=subprocess.Popen(["/usr/bin/dns-sd","-R",name,SERVICE_TYPE,"local.",str(port),"protocol=2"],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            dashboard=None
            try:
                time.sleep(0.3)
                if advertisement.poll() is not None: raise RuntimeError("No se pudo anunciar Bonjour")
                print("[LISTO]",name,"· TLS · puerto",port,flush=True)
                if auth.invite: show_invite(fingerprint,auth.invite)
                else: print("Solo se aceptan iPads autorizados anteriormente.",flush=True)
                if args.cuaderno_lab:
                    print("[CUADERNO LAB] Abre MiCuadernoDigital Sidecar LAB en este Mac; no se usa el cuaderno normal.",flush=True)
                elif attendance is not None:
                    dashboard,_=start_dashboard(attendance)
                    print(f"[PANEL FICTICIO] Abre http://127.0.0.1:{dashboard.server_port} en el navegador de este Mac.",flush=True)
                server.serve_forever(poll_interval=0.25)
            except KeyboardInterrupt: print("\n[DETENIDO]")
            finally:
                if dashboard is not None: dashboard.shutdown(); dashboard.server_close()
                advertisement.terminate()
                with contextlib.suppress(subprocess.TimeoutExpired): advertisement.wait(timeout=3)
                if advertisement.poll() is None: advertisement.kill()

if __name__=="__main__":
    main()
