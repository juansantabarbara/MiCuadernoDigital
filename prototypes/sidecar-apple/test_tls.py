import concurrent.futures
import hashlib
import pathlib
import socket
import ssl
import tempfile
import threading
import time
import uuid
from secure_listener import AuthStore, Server, identity, recv_frame, send_frame, atomic_json

def request(server, pin, payload):
    context=ssl.create_default_context()
    context.check_hostname=False
    context.verify_mode=ssl.CERT_NONE
    with socket.create_connection(server.server_address,timeout=3) as sock:
        with context.wrap_socket(sock,server_hostname="localhost") as conn:
            actual=hashlib.sha256(conn.getpeercert(binary_form=True)).hexdigest()
            if actual!=pin: raise ValueError("Fingerprint mismatch")
            send_frame(conn,payload)
            return recv_frame(conn)

def serve(root,pair):
    ctx,pin=identity(root)
    auth=AuthStore(root/"devices.json",pair)
    server=Server(("127.0.0.1",0),ctx,auth)
    thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
    return server,pin,auth,thread

def stop(server,thread):
    server.shutdown();server.server_close();thread.join(3)

def main():
    with tempfile.TemporaryDirectory() as work:
        root=pathlib.Path(work)
        server,pin,auth,thread=serve(root,True)
        did=str(uuid.uuid4());other=str(uuid.uuid4())
        try:
            assert request(server,pin,{"type":"ping","device":did,"token":"0"*64})["error"]=="unauthorized"
            assert request(server,pin,{"type":"pair","device":did,"invite":"0"*48})["error"]=="invite_invalid"
            try: request(server,"0"*64,{"type":"pair","device":did,"invite":auth.invite})
            except ValueError: pass
            else: raise AssertionError("Wrong pin accepted")
            invite=auth.invite
            first=request(server,pin,{"type":"pair","device":did,"invite":invite})
            assert first["ok"] and len(first["token"])==64
            assert request(server,pin,{"type":"pair","device":other,"invite":invite})["error"]=="invite_invalid"
            assert request(server,pin,{"type":"ping","device":did,"token":first["token"]})["message"]=="PONG"
            assert request(server,pin,{"type":"ping","device":other,"token":first["token"]})["error"]=="unauthorized"
            assert first["token"] not in (root/"devices.json").read_text()
        finally: stop(server,thread)
        server,pin2,auth,thread=serve(root,False)
        try:
            assert pin2==pin
            assert request(server,pin,{"type":"ping","device":did,"token":first["token"]})["ok"]
            assert request(server,pin,{"type":"pair","device":other,"invite":invite})["error"]=="invite_invalid"
        finally: stop(server,thread)
        atomic_json(root/"devices.json",{})
        server,pin2,auth,thread=serve(root,False)
        try: assert request(server,pin,{"type":"ping","device":did,"token":first["token"]})["error"]=="unauthorized"
        finally: stop(server,thread)
        server,pin2,auth,thread=serve(root,True)
        try:
            expired=auth.invite;auth.expires=time.monotonic()-1
            assert request(server,pin,{"type":"pair","device":did,"invite":expired})["error"]=="invite_invalid"
        finally: stop(server,thread)
    print("OK: handshake TLS, huella incorrecta, invitación incorrecta/caducada/de un uso, credencial persistente, reinicio y revocación.")

if __name__=="__main__": main()
