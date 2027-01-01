"""TLS, durable receipts, conflict handling and loopback dashboard tests."""
import concurrent.futures
import hashlib
import pathlib
import socket
import ssl
import tempfile
import threading
import time
import urllib.request
import urllib.error
import uuid
import json
from attendance_demo import AttendanceStore, start_dashboard
from secure_listener import AuthStore, Server, identity, send_frame
from test_tls import request, stop

DAY="2027-01-08"
OTHER="2027-01-09"

def serve(root,pair,demo=True):
    ctx,pin=identity(root)
    db=AttendanceStore(root/"attendance-fictional.sqlite3") if demo else None
    auth=AuthStore(root/"devices.json",pair,db)
    server=Server(("127.0.0.1",0),ctx,auth)
    thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
    return server,pin,auth,thread,db

def pair(server,pin,auth):
    device=str(uuid.uuid4())
    token=request(server,pin,{"type":"pair","device":device,"invite":auth.invite})["token"]
    return {"device":device,"token":token}

def mark(credentials,student,state,rev,day=DAY,operation=None):
    return dict(credentials,type="attendance_set",day=day,student=student,state=state,
                expected=str(rev),operation=operation or str(uuid.uuid4()))

def fetch(server,pin,credentials,day=DAY):
    return request(server,pin,dict(credentials,type="ping",day=day))

def row(response,i=0):
    return response["attendance"]["students"][i]

def lost_response(server,pin,payload):
    # Send the complete frame and close without reading any reply.
    ctx=ssl.create_default_context();ctx.check_hostname=False;ctx.verify_mode=ssl.CERT_NONE
    with socket.create_connection(server.server_address,timeout=3) as sock:
        with ctx.wrap_socket(sock,server_hostname="localhost") as conn:
            assert hashlib.sha256(conn.getpeercert(binary_form=True)).hexdigest()==pin
            send_frame(conn,payload)

def main():
    with tempfile.TemporaryDirectory() as work:
        root=pathlib.Path(work)/"imac";root.mkdir()
        server,pin,auth,thread,db=serve(root,True)
        a=pair(server,pin,auth)
        bad=dict(a,token="0"*64)
        try:
            assert fetch(server,pin,bad)=={"ok":False,"error":"unauthorized"}
            assert request(server,pin,mark(bad,"demo-01","P",0))=={"ok":False,"error":"unauthorized"}
            snap=fetch(server,pin,a)
            assert len(snap["attendance"]["students"])==6 and row(snap)["state"]=="U"
            assert request(server,pin,mark(a,"real-student","P",0))["error"]=="bad_request"
            assert request(server,pin,mark(a,"demo-01","P",0,"2027-02-31"))["error"]=="bad_request"
            assert request(server,pin,mark(a,"demo-01","bad",0))["error"]=="bad_request"
            first=mark(a,"demo-01","F",0)
            lost_response(server,pin,first)
            for _ in range(40):
                if row(fetch(server,pin,a))["state"]=="F":break
                time.sleep(.025)
            assert row(fetch(server,pin,a))["revision"]==1
        finally: stop(server,thread)
        # Reboot both the server/DB and pair a second iPad. Lost receipt is replayable.
        server,pin2,auth,thread,db=serve(root,True)
        try:
            assert pin==pin2
            replay=request(server,pin,first)
            assert replay["ok"] and replay["replayed"] and row(replay)["revision"]==1
            changed=dict(first,state="R")
            assert request(server,pin,changed)["error"]=="operation_mismatch"
            b=pair(server,pin,auth)
            one,two=mark(a,"demo-01","P",1),mark(b,"demo-01","R",1)
            with concurrent.futures.ThreadPoolExecutor(2) as pool:
                results=list(pool.map(lambda p:request(server,pin,p),[one,two]))
            assert sum(r["ok"] for r in results)==1
            assert next(r for r in results if not r["ok"])["error"]=="conflict"
            winner=row(fetch(server,pin,a))
            assert winner["revision"]==2 and winner["state"] in {"P","R"}
            # A replay of the FIRST op must not revert the newer state.
            assert row(request(server,pin,first))==winner
            # A different day is independent.
            assert row(fetch(server,pin,a,OTHER))["state"]=="U"
            assert request(server,pin,mark(a,"demo-01","P",0,OTHER))["ok"]
            assert row(fetch(server,pin,a))==winner
            # Clear, preserving the monotonically increasing revision.
            cleared=request(server,pin,mark(a,"demo-01","U",2))
            assert row(cleared)["state"]=="U" and row(cleared)["revision"]==3
            # LAN access is authenticated TLS; local browser dashboard is loopback-only read-only.
            dashboard,dt=start_dashboard(db);url=f"http://127.0.0.1:{dashboard.server_port}"
            try:
                assert dashboard.server_address[0]=="127.0.0.1"
                with urllib.request.urlopen(url+"/snapshot?day="+DAY) as res:
                    assert json.load(res)["students"][0]["revision"]==3
                with urllib.request.urlopen(url+"/") as res:
                    assert "Asistencia de prueba" in res.read().decode()
                try: urllib.request.urlopen(urllib.request.Request(url+"/",headers={"Host":"external.invalid"}))
                except urllib.error.HTTPError as e: assert e.code==403
                else: raise AssertionError("Unexpected external Host accepted")
            finally: dashboard.shutdown();dashboard.server_close();dt.join(3)
            # A separately paired Mac has independent DB and rejects the first Mac token.
            other=pathlib.Path(work)/"macbook";other.mkdir()
            s2,p2,a2,t2,db2=serve(other,True)
            try:
                assert fetch(s2,p2,a)["error"]=="unauthorized"
                c=pair(s2,p2,a2)
                assert row(fetch(s2,p2,c))["state"]=="U"
                assert row(request(s2,p2,mark(c,"demo-01","R",0)))["state"]=="R"
                assert row(fetch(server,pin,a))["state"]=="U"
            finally: stop(s2,t2)
        finally: stop(server,thread)
        # No flag: old handshake works, no dataset is sent and no write is allowed.
        server,pin2,auth,thread,db=serve(root,False,False)
        try:
            assert fetch(server,pin,a)=={"ok":True,"message":"PONG"}
            assert request(server,pin,mark(a,"demo-02","P",0))["error"]=="demo_disabled"
        finally: stop(server,thread)
    print("OK: authenticated fictional list, lost receipt, restart, duplicate, conflict, dates, clearing, independent Macs, loopback and opt-in")

if __name__=="__main__": main()
