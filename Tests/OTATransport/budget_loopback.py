"""Lightweight: production C decision + real TCP loopback, not Vapor/TLS/Swift or iOS daemon throughput."""
import ctypes
import hashlib
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
K = 1024
B = 128*K

def run(n=16*1024*1024):
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        (d/'probe.c').write_text('''#include "FOTAWriteBudget.h"
FOTAWriteBudget init(void) { return FOTAInitial(); }
uint32_t nextw(FOTAWriteBudget *b,uint64_t n,int bulk,int wide) { return FOTANext(b,n,bulk,wide); }
void ack(FOTAWriteBudget *b,uint32_t actual,uint64_t ns) { FOTAAcknowledge(b,actual,ns); }
''')
        target=d/'probe'
        subprocess.run([os.environ.get('CC','cc'), '-O2','-Wall','-Werror','-fPIC',
                        '-dynamiclib' if sys.platform == 'darwin' else '-shared',
                        '-I', str(ROOT/'Feather/Backend/Server'), str(d/'probe.c'), '-o',target],check=True)
        lib=ctypes.CDLL(str(target))
        class Budget(ctypes.Structure):
            _fields_=[('bytes',ctypes.c_uint32),('fast',ctypes.c_uint32),('cooldown',ctypes.c_uint32)]
        ptr=ctypes.POINTER(Budget)
        lib.init.restype=Budget
        lib.nextw.argtypes=[ptr,ctypes.c_uint64,ctypes.c_int,ctypes.c_int];lib.nextw.restype=ctypes.c_uint32
        lib.ack.argtypes=[ptr,ctypes.c_uint32,ctypes.c_uint64];lib.ack.restype=None

        # Stable deterministic bounds, independent of the real peer's speed.
        def size(b,remaining=1<<40,bulk=True,wide=True):
            return lib.nextw(ctypes.byref(b),remaining,bulk,wide)
        a=lib.init()
        assert size(a,bulk=False)==B
        for _ in range(6): lib.ack(ctypes.byref(a),size(a),1_000_000)
        assert size(a)==4*B and size(a,13)==13
        lib.ack(ctypes.byref(a),size(a),40_000_000)
        assert size(a)==2*B
        assert size(a,wide=False)==B//2
        for _ in range(8): lib.ack(ctypes.byref(a),size(a),1)
        assert size(a)==B//2
        assert size(lib.init())==B
        source=d/'fixture.ipa'
        # Incompressibility isn't a requirement (no compression on this path). Read
        # from a real immutable regular file and compare the full peer byte sequence.
        block=bytes(range(256))*4096
        with source.open('wb') as f:
            for _ in range(n//len(block)): f.write(block)
        with source.open('rb') as f:
            want=hashlib.sha256()
            while chunk:=f.read(256*K): want.update(chunk)
        trials=[]
        for mode in ['fixed','adaptive','adaptive','fixed','fixed','adaptive']:
            received=[]
            with socket.socket(socket.AF_INET,socket.SOCK_STREAM) as listener:
                listener.settimeout(5);listener.bind(('127.0.0.1',0));listener.listen(1)
                def peer():
                    with listener.accept()[0] as rx:
                        rx.settimeout(5);h=hashlib.sha256();total=0
                        while data:=rx.recv(64*K): h.update(data);total+=len(data)
                        received.append((h.hexdigest(),total))
                t=threading.Thread(target=peer,daemon=True);t.start()
                adaptive=mode=='adaptive'
                state=lib.init();offset=writes=peak=0
                with socket.create_connection(listener.getsockname(),timeout=5) as sender,source.open('rb',buffering=0) as f:
                    # Socket timeout enforces backpressure. No futures/queued writes.
                    begin=time.monotonic_ns()
                    while offset<n:
                        width=size(state,n-offset) if adaptive else min(B,n-offset)
                        chunk=os.pread(f.fileno(),width,offset)
                        assert chunk
                        start=time.monotonic_ns();sender.sendall(chunk);latency=time.monotonic_ns()-start
                        if adaptive: lib.ack(ctypes.byref(state),len(chunk),latency)
                        offset+=len(chunk);writes+=1;peak=max(peak,len(chunk))
                    sender.shutdown(socket.SHUT_WR);t.join(6)
                    ms=(time.monotonic_ns()-begin)/1e6
            assert received==[(want.hexdigest(),n)] and not t.is_alive()
            assert peak<=4*B and (adaptive or writes==n//B)
            trials.append(dict(mode=mode,body_writes=writes,max_bytes=peak,wall_ms=round(ms,3)))
        print(json.dumps(dict(measurement="TCP loopback C policy, Python read/write+peer SHA; no TLS/iOS",
                              bytes=n,sha256=want.hexdigest(),trials=trials),sort_keys=True))
if __name__=='__main__': run()
