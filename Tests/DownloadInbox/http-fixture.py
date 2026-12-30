"""One loopback URLSession download. No external host, real package or credentials."""
import http.server
import io
import pathlib
import sys
import zipfile

buf = io.BytesIO()
with zipfile.ZipFile(buf, 'w', zipfile.ZIP_STORED) as z:
    z.writestr("Payload/Synthetic.app/synthetic.txt", b"fixture only")
body = buf.getvalue()

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        assert self.path in ("/synthetic","/retry")
        if self.path == "/retry" and not self.server.retried:
            self.server.retried = True
            self.send_response(503)
            self.send_header("Retry-After", "11")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        # No Content-Length: a complete unknown-size HTTP/1.0 representation.
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass

with http.server.HTTPServer(("127.0.0.1", 0), Handler) as server:
    work = pathlib.Path(sys.argv[1])
    (work / "expected.zip").write_bytes(body)
    port = work / "port.tmp"
    port.write_text(str(server.server_port))
    port.rename(work / "port")
    server.timeout = 30
    server.retried=False
    for _ in range(3): server.handle_request()
