"""A separate certificate and authorization store for each simulated Mac."""
import pathlib
import tempfile
import uuid
from test_tls import request, serve, stop
from secure_listener import atomic_json

def main():
    with tempfile.TemporaryDirectory() as work:
        roots = [pathlib.Path(work)/name for name in ("imac", "macbook")]
        for root in roots:
            root.mkdir()
        a, pa, aa, ta = serve(roots[0], True)
        b, pb, ab, tb = serve(roots[1], True)
        try:
            assert pa != pb
            da, db = str(uuid.uuid4()), str(uuid.uuid4())
            invite_a = aa.invite
            ca = request(a, pa, {"type":"pair", "device":da, "invite":invite_a})["token"]
            # The invite of one Mac cannot authorize a different Mac.
            assert request(b, pb, {"type":"pair", "device":db, "invite":invite_a})["error"] == "invite_invalid"
            cb = request(b, pb, {"type":"pair", "device":db, "invite":ab.invite})["token"]
            assert ca != cb
            def ping(d, c): return {"type":"ping", "device":d, "token":c}
            assert request(a, pa, ping(da, ca))["message"] == "PONG"
            assert request(b, pb, ping(db, cb))["message"] == "PONG"
            assert request(a, pa, ping(db, cb))["error"] == "unauthorized"
            assert request(b, pb, ping(da, ca))["error"] == "unauthorized"
            try: request(b, pa, ping(da, ca))
            except ValueError: pass
            else: raise AssertionError("Wrong Mac certificate accepted")
        finally:
            stop(a, ta); stop(b, tb)
        # Revoke only the iMac and restart both. MacBook remains authorized.
        atomic_json(roots[0]/"devices.json", {})
        a, pa2, aa, ta = serve(roots[0], False)
        b, pb2, ab, tb = serve(roots[1], False)
        try:
            assert (pa2,pb2) == (pa,pb)
            assert request(a, pa, ping(da, ca))["error"] == "unauthorized"
            assert request(b, pb, ping(db, cb))["message"] == "PONG"
        finally:
            stop(a, ta); stop(b, tb)
    print("OK: independent Mac identities, credentials, pinning and revocation")

if __name__ == "__main__":
    main()
