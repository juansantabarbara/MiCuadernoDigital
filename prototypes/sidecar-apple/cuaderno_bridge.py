"""Loopback-only bridge to the explicitly isolated Tauri Sidecar LAB application."""
import json
import os
import pathlib
import socket
import stat
import struct
from attendance_demo import valid_day

LAB_ID="es.micuadernodigital.sidecar.integrationlab"
DESCRIPTOR=pathlib.Path.home()/"Library/Application Support"/LAB_ID/"sidecar-bridge.json"
MAX_FRAME=16384

def exact(sock,n):
    out=bytearray()
    while len(out)<n:
        part=sock.recv(n-len(out))
        if not part:raise OSError("Respuesta incompleta")
        out.extend(part)
    return bytes(out)

class CuadernoLabBridge:
    def __init__(self,path=DESCRIPTOR):
        self.path=pathlib.Path(path)
    def _descriptor(self):
        # Only the distinct lab identifier. Never search for the real app DB.
        if self.path.name!="sidecar-bridge.json" or self.path.parent.name!=LAB_ID:
            raise OSError("Ruta de laboratorio incorrecta")
        st=self.path.lstat()
        if not stat.S_ISREG(st.st_mode) or st.st_uid!=os.getuid() or st.st_mode & 0o077:
            raise OSError("Descriptor de laboratorio inseguro")
        cfg=json.loads(self.path.read_text())
        if (cfg.get("mode")!="fictional-v1" or cfg.get("host")!="127.0.0.1"
            or type(cfg.get("port")) is not int or not 1<=cfg["port"]<=65535
            or not isinstance(cfg.get("secret"),str) or len(cfg["secret"])!=64):
            raise OSError("Descriptor de laboratorio incorrecto")
        return cfg
    def _call(self,request):
        cfg=self._descriptor()
        raw=json.dumps(dict(request,secret=cfg["secret"]),separators=(",",":")).encode()
        if not 0<len(raw)<=MAX_FRAME:raise OSError("Petición demasiado grande")
        with socket.create_connection(("127.0.0.1",cfg["port"]),timeout=4) as sock:
            sock.sendall(struct.pack("!I",len(raw))+raw)
            size=struct.unpack("!I",exact(sock,4))[0]
            if not 0<size<=MAX_FRAME:raise OSError("Respuesta inválida")
            response=json.loads(exact(sock,size))
        if not isinstance(response,dict):raise OSError("Respuesta inválida")
        return response
    def snapshot(self,day):
        if not valid_day(day):raise ValueError("Fecha inválida")
        try:
            r=self._call({"action":"snapshot","day":day})
            snap=r.get("attendance")
            if r.get("ok") is True and isinstance(snap,dict) and snap.get("source")=="cuaderno-lab":return snap
        except (OSError,ValueError,TypeError):pass
        # The Cuaderno LAB may be closed or just starting; don't fabricate a roster.
        return None
    def change(self,device,request):
        try:
            expected=request.get("expected")
            if not isinstance(expected,str) or not expected.isascii() or not expected.isdecimal() or len(expected)>9:
                return {"ok":False,"error":"bad_request"}
            change=dict(device=device,operation=request.get("operation"),day=request.get("day"),student=request.get("student"),
                        state=request.get("state"),expected=int(expected))
            r=self._call({"action":"change","change":change})
            if r.get("error") in ("storage_unavailable","unauthorized"):return {"ok":False,"error":"demo_disabled"}
            if r.get("ok") or r.get("error")=="conflict":
                if r.get("attendance",{}).get("source")!="cuaderno-lab":return {"ok":False,"error":"demo_disabled"}
            return r
        except (OSError,ValueError,TypeError,AttributeError):
            return {"ok":False,"error":"demo_disabled"}
