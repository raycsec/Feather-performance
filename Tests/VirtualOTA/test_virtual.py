#!/usr/bin/env python3
"""Host integration: production C byte source served over test-only loopback HTTP."""
import ctypes as C
import hashlib
import http.client
import http.server
import io
import os
from pathlib import Path
import resource
import shutil
import stat
import subprocess
import tempfile
import threading
import time
import zipfile
import zlib
import random
import json

BASE = Path(__file__).resolve().parents[2]
CANCEL = C.CFUNCTYPE(C.c_int, C.c_void_p)
PROGRESS = C.CFUNCTYPE(None, C.c_void_p, C.c_int64, C.c_int64)

def bind(so):
    lib = C.CDLL(str(so))
    p, u, i = C.c_void_p, C.c_uint64, C.c_int
    specs = {
        'fe_app_tree_open':(i,[C.c_char_p,C.POINTER(p),p,p]),
        'fe_app_tree_close':(None,[p]),
        'fe_vzip_create':(i,[p,p,p,p,C.POINTER(p)]),
        'fe_vzip_create_staged':(i,[p,p,p,p,p,C.POINTER(p)]),
        'fe_vzip_size':(u,[p]),
        'fe_vzip_index_bytes':(u,[p]),
        'fe_vzip_read':(i,[p,u,p,C.c_size_t]),
        'fe_vzip_validate':(i,[p]),
        'fe_vzip_cancel':(None,[p]),
        'fe_vzip_close':(None,[p]),
        'vtest_fault':(None,[i]),
        'vtest_flips':(i,[]),
    }
    for name,(restype,args) in specs.items():
        f=getattr(lib,name); f.restype=restype; f.argtypes=args
    return lib

class Archive:
    def __init__(self, lib, path, stop=None, progress=None, create=True, original=None):
        self.lib=lib; self.tree=C.c_void_p(); self.zip=C.c_void_p()
        rc=lib.fe_app_tree_open(os.fsencode(path),C.byref(self.tree),None,None)
        assert rc==0,rc
        if create:
            start=time.monotonic()
            self.rc=(lib.fe_vzip_create(self.tree,stop,progress,None,C.byref(self.zip)) if original is None else
                     lib.fe_vzip_create_staged(self.tree,original.tree,stop,progress,None,C.byref(self.zip)))
            self.prepare_seconds=time.monotonic()-start
        else:self.rc=None
    def __enter__(self):return self
    def __exit__(self,*_):self.close()
    def close(self):
        if self.zip:
            self.lib.fe_vzip_close(self.zip); self.zip=C.c_void_p()
        if self.tree:
            self.lib.fe_app_tree_close(self.tree);self.tree=C.c_void_p()
    @property
    def size(self):return self.lib.fe_vzip_size(self.zip)
    def raw(self,offset,count):
        buf=C.create_string_buffer(count)
        rc=self.lib.fe_vzip_read(self.zip,offset,buf,count)
        return rc,bytes(buf)
    def read(self,offset,count):
        rc,b=self.raw(offset,count)
        if rc:raise OSError(rc,os.strerror(rc))
        return b

class Server:
    """Small HTTP adapter intentionally independent from production Swift/Vapor."""
    def __init__(self,a):
        self.a=a
        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version='HTTP/1.1'
            def log_message(self,*_):pass
            def do_HEAD(self):self.send_package(False)
            def do_GET(self):self.send_package(True)
            def send_package(self,body):
                if self.path!='/app.ipa':self.send_error(404);return
                size=a.size;start=0;end=size-1
                hdr=self.headers.get('Range')
                if hdr:
                    try:
                        assert hdr.startswith('bytes=')
                        left,right=hdr[6:].split('-')
                        if left:
                            start=int(left);end=min(int(right),end) if right else end
                        else:
                            assert int(right)>0
                            start=max(0,size-int(right))
                        assert 0<=start<=end<size
                    except (ValueError,AssertionError):
                        self.send_response(416);self.send_header('Content-Range',f'bytes */{size}');self.send_header('Content-Length','0');self.end_headers();return
                if a.lib.fe_vzip_validate(a.zip):
                    self.send_error(410); return
                self.send_response(206 if hdr else 200)
                self.send_header('Content-Length',str(end-start+1));self.send_header('Accept-Ranges','bytes')
                if hdr:self.send_header('Content-Range',f'bytes {start}-{end}/{size}')
                self.end_headers()
                if body:
                    try:
                        for off in range(start,end+1,128*1024):
                            self.wfile.write(a.read(off,min(128*1024,end+1-off)))
                        assert a.lib.fe_vzip_validate(a.zip)==0
                    except (OSError,AssertionError):
                        self.close_connection=True
        self.server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler)
        self.thread=threading.Thread(target=self.server.serve_forever,daemon=True)
        self.thread.start()
    def call(self,method='GET',r=None):
        conn=http.client.HTTPConnection('127.0.0.1',self.server.server_port,timeout=10)
        conn.request(method,'/app.ipa',headers={'Range':r} if r else {})
        res=conn.getresponse();result=(res.status,dict(res.getheaders()),res.read());conn.close();return result
    def __enter__(self):return self
    def __exit__(self,*_):self.server.shutdown();self.thread.join();self.server.server_close()

class Remote(io.RawIOBase):
    def __init__(self,s):self.s=s;self.pos=0;self.length=s.a.size
    def seekable(self):return True
    def readable(self):return True
    def tell(self):return self.pos
    def seek(self,offset,whence=0):
        self.pos=offset+([0,self.pos,self.length][whence]);return self.pos
    def read(self,n=-1):
        n=self.length-self.pos if n<0 else min(n,self.length-self.pos)
        if n<=0:return b''
        # Standard zipfile asks only for bounded metadata and selected member chunks.
        status,headers,data=self.s.call(r=f'bytes={self.pos}-{self.pos+n-1}')
        assert status==206 and len(data)==n
        self.pos+=n;return data

def small(lib,tmp):
    p=tmp/'Test.app';p.mkdir();(p/'Resources').mkdir();(p/'Resources'/'empty').mkdir()
    inputs={'Info.plist':b'<?xml version="1.0"?><plist><dict/></plist>', 'Test':b'\x01\x02\x03\x04', 'Resources/data':random.Random(42).randbytes(800003), 'Resources/zero': b'', 'Resources/图像-e\u0301.bin': b'original-key'}
    for n,data in inputs.items():(p/n).write_bytes(data)
    (p/'Test').chmod(0o555)
    listing=set(tmp.rglob('*'));before={x:x.stat().st_mtime_ns for x in listing}
    with Archive(lib,p) as a:
        assert a.rc==0 and a.size>800003
        assert listing==set(tmp.rglob('*'))
        assert all(x.stat().st_mtime_ns==before[x] for x in listing)
        with Server(a) as s:
            status,headers,_=s.call('HEAD')
            assert status==200 and int(headers['Content-Length'])==a.size and headers['Accept-Ranges']=='bytes'
            status,_,data=s.call(); assert status==200 and len(data)==a.size
            materialize_start=time.monotonic();f=tmp/'materialized.ipa';f.write_bytes(data)
            with f.open('rb') as fd: os.fsync(fd.fileno())
            physical=f.stat().st_blocks*512;materialize_seconds=time.monotonic()-materialize_start
            digest=hashlib.sha256(data).hexdigest()
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                assert z.testzip() is None
                for n,b in inputs.items():
                    member='Payload/Test.app/'+n
                    info=z.getinfo(member)
                    assert info.compress_type==zipfile.ZIP_STORED
                    assert info.CRC==zlib.crc32(b)
                    if not n.isascii():assert info.flag_bits & (1<<11)
                    assert hashlib.sha256(z.read(member)).digest()==hashlib.sha256(b).digest()
                assert stat.S_IMODE(z.getinfo('Payload/Test.app/Test').external_attr>>16)==0o555
                assert z.getinfo('Payload/Test.app/Resources/empty/').is_dir()
            rng=random.Random(2)
            for start,end in [(0,0),(a.size-1,a.size-1),(0,123456),(262000,263000)]+[(n,min(a.size-1,n+200000)) for n in [rng.randrange(a.size) for _ in range(8)]]:
                status,headers,part=s.call(r=f'bytes={start}-{end}')
                assert status==206 and headers['Content-Range']==f'bytes {start}-{end}/{a.size}' and part==data[start:end+1]
            assert s.call(r='bytes=-22')[2]==data[-22:]
            assert s.call(r=f'bytes={a.size}-')[0]==416
            with zipfile.ZipFile(Remote(s)) as z:
                assert z.read('Payload/Test.app/Resources/data')==inputs['Resources/data']
        print(json.dumps({'small_archive':a.size,'index_bytes':lib.fe_vzip_index_bytes(a.zip),'virtual_disk_bytes':0,'materialized_allocated':physical,'materialize_write_seconds':materialize_seconds,'prepare_seconds':a.prepare_seconds,'archive_sha256':digest}))
        a.lib.fe_vzip_cancel(a.zip);a.lib.fe_vzip_cancel(a.zip)
        assert a.raw(0,10)[0] and a.lib.fe_vzip_validate(a.zip)
    # Path replacement, same-size mutation with restored mtime, detached grant;
    # all must reject *before offending data ever returns*, and remain poisoned.
    for mode in ('mutate','replace','rename','symlink'):
        q=tmp/(mode+'.app');shutil.copytree(p,q)
        with Archive(lib,q) as a:
            assert a.rc==0
            blob=b''.join(a.read(off,min(a.size-off,1024*1024)) for off in range(0,a.size,1024*1024))
            with zipfile.ZipFile(io.BytesIO(blob)) as z:
                info=z.getinfo('Payload/'+q.name+'/Resources/data')
                data_offset=info.header_offset+30+len(info.filename.encode())+len(info.extra)
            f=q/'Resources'/'data'
            if mode=='mutate':
                old=f.stat();f.write_bytes(b'X'*old.st_size);os.utime(f,ns=(old.st_atime_ns,old.st_mtime_ns))
            elif mode=='replace':
                f.unlink();f.write_bytes(inputs['Resources/data'])
            elif mode=='rename':q.rename(tmp/'detached.app')
            else:f.unlink();f.symlink_to(p/'Resources'/'data')
            rc,failed=a.raw(data_offset,128);assert rc and failed==bytes(128),mode
            assert a.raw(0,10)[0] and a.lib.fe_vzip_validate(a.zip),mode
    # Fault-inject a returned I/O byte after successful manifest creation while
    # file/mtime/ctime/inode remain unchanged. The uncached block must fail SHA.
    with Archive(lib,p) as a:
        assert a.rc==0
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            info=z.getinfo('Payload/Test.app/Resources/data')
            offset=info.header_offset+30+len(info.filename.encode())+len(info.extra)+300000
        identity=(p/'Resources'/'data').stat()
        lib.vtest_fault(1)
        try:
            rc,failed=a.raw(offset,128)
            assert lib.vtest_flips()>0, 'fault wrapper not called'
            assert rc and failed==bytes(128)
        finally:lib.vtest_fault(0)
        after=(p/'Resources'/'data').stat()
        assert (after.st_ino,after.st_mtime_ns,after.st_ctime_ns)==(identity.st_ino,identity.st_mtime_ns,identity.st_ctime_ns)
        assert a.raw(offset,128)[0] and a.lib.fe_vzip_validate(a.zip)
    # A finished private signing stage uses original source mode, not its temporary
    # writable staging permissions. Newly introduced files keep stage mode.
    stage=tmp/'stage';stage.mkdir();staged=stage/p.name;shutil.copytree(p,staged)
    (staged/'Test').chmod(0o755)
    (staged/'Resources'/'signed-marker').write_bytes(b'new-private-result')
    with Archive(lib,p,create=False) as orig, Archive(lib,staged,original=orig) as a:
        assert a.rc==0
        with Server(a) as s:
            with zipfile.ZipFile(Remote(s)) as z:
                assert stat.S_IMODE(z.getinfo('Payload/Test.app/Test').external_attr>>16)==0o555
                assert z.read('Payload/Test.app/Resources/signed-marker')==b'new-private-result'
    assert not (tmp/'materialized.ipa').is_symlink()
    # Cancellation while hashing (not just pre-start).
    flag=[False]
    @CANCEL
    def cancelled(_):return flag[0]
    @PROGRESS
    def progress(_,done,total):
        if done>0:flag[0]=True
    with Archive(lib,p,cancelled,progress) as a:assert a.rc!=0 and not a.zip
    # Reject source links already present at open.
    link=tmp/'Link.app';link.mkdir();(link/'escape').symlink_to(p/'Test')
    tree=C.c_void_p()
    assert lib.fe_app_tree_open(os.fsencode(link),C.byref(tree),None,None)!=0 and not tree

def large(lib,tmp,gib):
    p=tmp/'Huge.app';p.mkdir()
    f=p/'asset';size=gib*(1<<30)+123
    with f.open('wb') as out:
        out.truncate(size);out.seek(size-4);out.write(b'ENDS')
    actual=f.stat().st_blocks*512
    with Archive(lib,p) as a:
        assert a.rc==0 and a.size>size
        # Python stdlib handles ZIP64 from range source w/o materializing >4GiB.
        with Server(a) as s:
            with zipfile.ZipFile(Remote(s)) as z:
                inf=z.getinfo('Payload/Huge.app/asset')
                assert inf.file_size==size and inf.compress_size==size and inf.extract_version>=45
                # Standard ZIP reader checks header and initial bytes; direct
                # HTTP reads at 64-bit offsets verify content at the tail.
                with z.open(inf) as src:assert src.read(8)==b'\0'*8
                header_offset=inf.header_offset+30+len(inf.filename.encode())+20
                assert s.call(r=f'bytes={header_offset+size-4}-{header_offset+size-1}')[2]==b'ENDS'
                # Compute independent expected CRC of entire logical sparse member.
                crc=0;remaining=size-4;zero=b'\0'*(8<<20)
                while remaining:
                    n=min(remaining,len(zero));crc=zlib.crc32(zero[:n],crc);remaining-=n
                assert inf.CRC==zlib.crc32(b'ENDS',crc)
        assert sorted(x.name for x in p.iterdir())==['asset'] and f.stat().st_blocks*512==actual
        print(json.dumps({'logical_gib':gib,'source_allocated_bytes':actual,'virtual_archive_bytes':a.size,'virtual_disk_bytes':0,'index_bytes':lib.fe_vzip_index_bytes(a.zip),'prepare_seconds':a.prepare_seconds,'physical_store_required_if_nonsparse':a.size,'max_rss_kib_process':resource.getrusage(resource.RUSAGE_SELF).ru_maxrss}))

def main():
    with tempfile.TemporaryDirectory() as d:
        tmp=Path(d);so=tmp/'libvirtual.so'
        subprocess.run(['cc','-Wall','-Wextra','-Werror','-O2','-shared','-fPIC',str(BASE/'Feather/Backend/Server/VirtualStore.c'),str(BASE/'Feather/Utilities/ExternalAppTree/FeatherExternalAppTree.c'),str(BASE/'Tests/VirtualOTA/pread_fault.c'),'-Wl,--wrap=pread','-Wl,--wrap=pread64','-lz','-lcrypto','-pthread','-o',str(so)],check=True)
        lib=bind(so);small(lib,tmp)
        large(lib,tmp,int(os.environ.get('VZIP_GIB','4')))
        print('PASS: production C source via host HTTP; no iOS or Vapor verification')
if __name__=='__main__':main()
