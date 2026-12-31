"""Observe a real session on public APIs; don't make correctness depend on parallelism being granted."""
import http.server
import socketserver
import subprocess
import sys
import threading
import time

class Origin(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True

class Get(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(self,*args): pass
    def do_GET(self):
        with self.server.lock:
            self.server.paths.append((self.path,self.headers.get('Range')))
            self.server.active+=1
            self.server.peak=max(self.server.peak,self.server.active)
        try:
            assert self.path in ['/0','/1','/2','/3']
            payload=bytes([int(self.path[1:])])*65536
            time.sleep(.10)  # controlled overlap for observation, not a throughput or cellular model
            self.send_response(200)
            self.send_header('Content-Length',str(len(payload)));self.send_header('Connection','close')
            self.end_headers(); self.wfile.write(payload)
        finally:
            with self.server.lock: self.server.active-=1

def run(client):
    for wide in (False,True):
        with Origin(('127.0.0.1',0),Get) as server:
            server.lock=threading.Lock();server.paths=[];server.active=server.peak=0
            t=threading.Thread(target=server.serve_forever,kwargs={'poll_interval':.02},daemon=True);t.start()
            try:
                subprocess.run([client,str(server.server_address[1]),'wide' if wide else 'standard'],timeout=18,check=True)
            finally:
                server.shutdown();t.join()
            with server.lock:
                assert sorted(server.paths)==[(f'/{i}',None) for i in range(4)]
                # Actual request overlap is observed, never promised; no speed/parallelism floor.
                assert 1 <= server.peak <= 4
                print(f'HTTP/1.1 loopback, configured ceiling={4 if wide else 2}, observed concurrent handlers={server.peak}, four bodies, no Range or duplicate')
if __name__=='__main__':run(sys.argv[1])
