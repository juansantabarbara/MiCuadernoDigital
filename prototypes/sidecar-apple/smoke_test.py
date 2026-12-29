"""Integration probe against the standalone Swift macOS listener."""
import re
import selectors
import socket
import subprocess
import sys
import time

def recv_exact(sock, size):
    result = b""
    while len(result) < size:
        chunk = sock.recv(size - len(result))
        if not chunk:
            break
        result += chunk
    return result

def handshake(port, message, expected):
    with socket.create_connection(("127.0.0.1", port), timeout=4) as sock:
        sock.sendall(message)
        if len(message) < 4:
            sock.shutdown(socket.SHUT_WR)
        received = recv_exact(sock, 4)
        assert received == expected, (message, received, expected)

def main(executable):
    proc = subprocess.Popen([executable], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, bufsize=0)
    try:
        selector = selectors.DefaultSelector()
        selector.register(proc.stdout, selectors.EVENT_READ)
        port = None
        deadline = time.monotonic() + 15
        buffer = b""
        while time.monotonic() < deadline:
            if not selector.select(timeout=1):
                continue
            more = proc.stdout.read(4096)
            if not more:
                break
            buffer += more
            match = re.search(rb"Puerto: (\d+)", buffer)
            if match:
                port = int(match.group(1))
                if port:
                    break
        assert port, f"No se anunció puerto: {buffer!r}"
        handshake(port, b"MCD1", b"OK01")
        handshake(port, b"FAIL", b"")
        handshake(port, b"MC", b"")
        for _ in range(3):
            handshake(port, b"MCD1", b"OK01")
        print("OK: 4 pings correctos, trama incorrecta y trama incompleta rechazadas.")
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()

if __name__ == "__main__":
    main(sys.argv[1])
