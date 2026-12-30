"""Drive the native CLI against one synthetic numeric-loopback server; never log requests."""
import signal
import sys

def note(message):
    print("[inbox] " + message, file=sys.stderr, flush=True)

def startup_timeout(_signum, _frame):
    note("FAIL fixture startup exceeded 90s (exit 62)")
    raise SystemExit(62)

signal.signal(signal.SIGALRM, startup_timeout)
signal.alarm(90)
note("phase=python-initializing")

import http.server
import io
import os
import pathlib
import socketserver
import subprocess
import threading
import zipfile

class LoopbackServer(http.server.HTTPServer):
    def server_bind(self):
        # HTTPServer's default server_bind calls getfqdn() after bind. This fixture
        # already knows its loopback name; no DNS or reverse lookup is necessary.
        socketserver.TCPServer.server_bind(self)
        self.server_name = "localhost"
        self.server_port = self.server_address[1]

    def handle_error(self, request, client_address):
        self.bad_response = True
        note("FAIL fixture could not complete a client response")  # No request or address.

class Handler(http.server.BaseHTTPRequestHandler):
    timeout = 45

    def do_GET(self):
        if self.path not in ("/synthetic", "/retry"):
            self.server.bad_response = True
            self.send_error(404)
            return
        if self.path == "/retry" and not self.server.retried:
            self.server.retried = True
            code, content = 503, b""
        else:
            code, content = 200, self.server.archive
        self.send_response(code)
        if code == 503:
            self.send_header("Retry-After", "11")
            self.send_header("Content-Length", "0")
        else:
            self.send_header("Content-Type", "application/octet-stream")
            # Intentionally omit Content-Length: never replace the unknown-length test.
        self.end_headers()
        self.wfile.write(content)
        self.wfile.flush()
        self.server.responses.append((self.path, code))
        note(f"fixture-response index={len(self.server.responses)} status={code}")

    def log_message(self, *args):
        pass

def main():
    work = pathlib.Path(sys.argv[1]).resolve()
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_STORED) as z:
        z.writestr("Payload/Synthetic.app/synthetic.txt", b"fixture only")
    note("phase=bind-numeric-loopback")
    with LoopbackServer(("127.0.0.1", 0), Handler) as server:
        server.archive = buf.getvalue()
        server.responses = []
        server.bad_response = server.retried = False
        (work / "expected.zip").write_bytes(server.archive)
        (work / "port").write_text(str(server.server_port), encoding="ascii")
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.1}, daemon=True)
        thread.start()
        signal.alarm(0)
        note("phase=loopback-listening; launching native assertions")
        # Don't dump subprocess arguments/environment, response URLs or provider diagnostics.
        try:
            child = subprocess.Popen([str(work / "test-inbox"), str(work)], start_new_session=True)
        except OSError as err:
            note(f"FAIL native launch errno={err.errno} (exit 64)")
            return 64
        try:
            rc = child.wait(timeout=240)
        except subprocess.TimeoutExpired:
            note("FAIL native suite exceeded 240s (exit 65)")
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            child.wait()
            return 65
        finally:
            server.shutdown()
            thread.join(timeout=5)
        if rc:
            note(f"FAIL native suite child-status={rc}")
            return rc if rc > 0 else 128 - rc
        if server.bad_response or server.responses != [("/synthetic", 200), ("/retry", 503), ("/retry", 200)]:
            note(f"FAIL fixture sequence count={len(server.responses)} (exit 66)")
            return 66
        note("phase=verified-three-real-responses")
    return 0

if __name__ == "__main__":
    try:
        sys.exit(main())
    except OSError as err:
        note(f"FAIL fixture setup/IO errno={err.errno} (exit 63)")
        sys.exit(63)
