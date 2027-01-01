import json, pathlib, socketserver, struct, tempfile, threading, unittest
from cuaderno_bridge import CuadernoLabBridge, LAB_ID, exact

class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        n=struct.unpack("!I",exact(self.request,4))[0]
        request=json.loads(exact(self.request,n))
        self.server.requests.append(request)
        message={"ok":True,"attendance":{"source":"cuaderno-lab","students":[]}}
        raw=json.dumps(message).encode()
        self.request.sendall(struct.pack("!I",len(raw))+raw)

class BridgeTests(unittest.TestCase):
    def test_isolated_bridge(self):
        with tempfile.TemporaryDirectory() as tmp:
            lab=pathlib.Path(tmp)/LAB_ID
            lab.mkdir()
            path=lab/"sidecar-bridge.json"
            bridge=CuadernoLabBridge(path)
            self.assertIsNone(bridge.snapshot("2027-01-01"))
            with socketserver.TCPServer(("127.0.0.1",0),Handler) as serv:
                serv.requests=[]
                thread=threading.Thread(target=serv.serve_forever,daemon=True)
                thread.start()
                try:
                    path.write_text(json.dumps({"mode":"fictional-v1","host":"127.0.0.1","port":serv.server_address[1],"secret":"X"*64}))
                    path.chmod(0o600)
                    self.assertEqual(bridge.snapshot("2027-01-01")["source"],"cuaderno-lab")
                    self.assertTrue(bridge.change("device",{"expected":"1","operation":"operation","day":"2027-01-01","student":"demo-01","state":"P"})["ok"])
                    self.assertEqual(serv.requests[1]["change"]["expected"],1)
                    self.assertEqual(serv.requests[0]["secret"],"X"*64)
                    path.chmod(0o644)
                    self.assertIsNone(bridge.snapshot("2027-01-01"))
                    self.assertEqual(len(serv.requests),2)
                finally:serv.shutdown(); thread.join()
            path.chmod(0o600)
            self.assertIsNone(bridge.snapshot("2027-01-01"))
            self.assertEqual(bridge.change("device",{"expected":"1"})["error"],"demo_disabled")
            self.assertIsNone(CuadernoLabBridge(pathlib.Path(tmp)/"sidecar-bridge.json").snapshot("2027-01-01"))

if __name__=="__main__":unittest.main()
