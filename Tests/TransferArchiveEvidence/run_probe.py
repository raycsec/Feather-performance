"""Read only explicitly chosen, independently owned fixtures. No external HTTP, no installs or UI claims."""
import argparse, hashlib, http.server, json, os, pathlib, shutil, socketserver, subprocess, tempfile, threading, uuid, zipfile
P=pathlib.Path
def digest(path):
    with path.open('rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()
class Server(http.server.ThreadingHTTPServer):
    def server_bind(self):
        socketserver.TCPServer.server_bind(self); self.server_name='localhost';self.server_port=self.server_address[1]
class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(self,*_):pass
    def do_GET(self):
        if self.path in ('/redirect','/redirect307'):
            self.send_response(307 if self.path.endswith('307') else 302);self.send_header('Location','/archive');self.send_header('Content-Length','0');self.end_headers();return
        if self.path in ('/html','/mislabeled-text'):
            body=(b'<!doctype html><html><body>Original inert download-page control, not a ZIP.</body></html>'
                  if self.path=='/html' else b'plain non-HTML data, invalid ZIP signature')
            self.send_response(200);self.send_header('Content-Length',str(len(body)));self.send_header('Content-Type','text/html');self.end_headers();self.wfile.write(body);return
        if self.path not in ('/archive','/unknown','/chunked','/range','/bad-tail','/mislabeled-zip'):self.send_error(404);return
        if self.path=='/range' and self.headers.get('Range')!='bytes=0-':self.send_error(400);return
        src=self.server.test_file
        n=src.stat().st_size - (22 if self.path=='/bad-tail' else 0)
        self.send_response(206 if self.path=='/range' else 200)
        if self.path=='/chunked': self.send_header('Transfer-Encoding','chunked')
        elif self.path!='/unknown': self.send_header('Content-Length',str(n))
        else: self.send_header('Connection','close');self.close_connection=True
        if self.path=='/range': self.send_header('Content-Range',f'bytes 0-{n-1}/{n}')
        self.send_header('Content-Type','text/html' if self.path=='/mislabeled-zip' else 'application/octet-stream');self.end_headers()
        with src.open('rb') as f:
            left=n
            while left:
                part=f.read(min(left,256*1024));assert part
                if self.path=='/chunked':self.wfile.write(f'{len(part):x}\r\n'.encode()+part+b'\r\n')
                else:self.wfile.write(part)
                left-=len(part)
            if self.path=='/chunked':self.wfile.write(b'0\r\n\r\n')
def verify_tree(path, stage):
    # These are explicitly chosen fixtures only; never derive output names from the archive.
    with zipfile.ZipFile(path) as z:
        assert z.testzip() is None
        members={e.filename for e in z.infolist() if not e.is_dir() and e.filename.startswith('Payload/')}
        actual={p.relative_to(stage).as_posix() for p in stage.rglob('*') if p.is_file() and not p.is_symlink()}
        assert members==actual
        for n in sorted(members):
            assert '..' not in P(n).parts and n.startswith('Payload/')
            with z.open(n) as src:assert hashlib.file_digest(src,'sha256').hexdigest()==digest(stage/n)
        return len(members)
def native(exe,path,work,stager):
    store=work/'objects';store.mkdir();job=str(uuid.uuid4())
    def run(op,source):
        r=subprocess.run([str(exe),op,str(source),str(store),job],env={**os.environ,'FAR_HASH':'1','FAR_ENCODING':'2'},capture_output=True,text=True,timeout=120,check=True)
        return json.loads(r.stdout)
    d=run('capture',path);out={k:d[k] for k in ('r','sink','commit','hashed','done','total','entries','app','seal')}
    if d['r']==15: # The production route handles this result with a staging fallback.
        stage=work/'stage';stage.mkdir()
        rd=subprocess.run([str(stager),'extract-pinned',str(path),str(stage)],capture_output=True,text=True,timeout=120)
        out['stagingFallbackResult']=json.loads(rd.stdout)['result']
        if rd.returncode==0:out['stagedFilesCompared']=verify_tree(path,stage)
    elif d['r']==0:
        assert run('validate',path)['seal']==d['seal']
        stage=work/'restored';dest=stage/'Payload';dest.mkdir(parents=True)
        assert run('restore',dest)['errno']==0
        out['restoredFilesCompared']=verify_tree(path,stage)
    return out
def main():
    ap=argparse.ArgumentParser();ap.add_argument('--collector',required=True,type=P);ap.add_argument('--native',required=True,type=P);ap.add_argument('--result',required=True,type=P);ap.add_argument('--stager',required=True,type=P)
    ap.add_argument('--legacy-html-diagnostic',action='store_true',help='Old inbox rejected all non-PK bodies under one cause')
    ap.add_argument('--allow-observed-source-failure',action='store_true',help='Explicit diagnostic mode only; no claim of a passing source import.')
    ap.add_argument('files',nargs='+',type=P);args=ap.parse_args()
    if args.result.exists():raise SystemExit('refuse to overwrite report')
    package_rows=[]
    for src in args.files:
        if not src.is_file() or src.is_symlink():raise SystemExit('expected explicitly selected regular fixture')
        src=src.resolve(); before=digest(src);size=src.stat().st_size
        with tempfile.TemporaryDirectory(prefix='feather-transport-controls-') as td, Server(('127.0.0.1',0),Handler) as httpd:
            httpd.test_file=src;worker=threading.Thread(target=httpd.serve_forever,daemon=True);worker.start()
            root=P(td)
            with tempfile.TemporaryDirectory(dir=root,prefix='source-') as ref:
                baseline=native(args.native.resolve(),src,P(ref),args.stager.resolve())
            if not args.allow_observed_source_failure:
                assert baseline.get('restoredFilesCompared',0)>0 or baseline.get('stagedFilesCompared',0)>0, baseline
            runs={}
            try:
                for route in ['archive','redirect','redirect307','unknown','chunked','range','mislabeled-zip','html','mislabeled-text','bad-tail']:
                    with tempfile.TemporaryDirectory(dir=root,prefix=route+'-') as yy:
                        tmp=P(yy)
                        res=subprocess.run([str(args.collector.resolve()),str(httpd.server_port),route,str(tmp)],capture_output=True,text=True,timeout=105,check=True)
                        receipt=json.loads(res.stdout)
                        if route in ('html','mislabeled-text'):
                            assert receipt['observedHTML']==(route=='html' and not args.legacy_html_diagnostic)
                            assert receipt['rejectedByInbox'] and receipt['http']==200 and receipt['declared']>22
                            runs[route]=receipt;continue
                        private=P(receipt.pop('privatePayload'))
                        assert private.is_relative_to(tmp) and not private.is_symlink() and private.is_file()
                        h=digest(private);check=native(args.native.resolve(),private,tmp,args.stager.resolve())
                        if route!='bad-tail':
                            assert (receipt['http'],receipt['declared'],receipt['receiptBytes'],receipt['redirects'])==(206 if route=='range' else 200, -1 if route in ('unknown','chunked') else size,size,route.startswith('redirect'))
                            # Every new capture SHA is checked against its OWN immutable receipt and
                            # bytes. Generation UUIDs vary; their manifest hashes need not match.
                            assert h==before and {k:v for k,v in check.items() if k!='seal'}=={k:v for k,v in baseline.items() if k!='seal'},(check,baseline)
                        else:
                            assert 0<receipt['receiptBytes']==receipt['declared']==size-22 and h!=before and check['r']!=0
                        runs[route]={**receipt,'bodyDigest':h,'native':check}
            finally:httpd.shutdown();worker.join(5)
        assert digest(src)==before and src.stat().st_size==size
        package_rows.append({'file':src.name,'bytes':size,'originalDigest':before,'sourceUnchanged':True,'localFileNative':baseline,'realLoopback':runs})
    args.result.write_text(json.dumps({'syntheticOrExplicitlySuppliedTestFilesOnly':True,'physicalDevice':False,'iOSFilesPickerOrBackgroundDaemonTested':False,'hostTransport':'Foundation URLSession ephemeral download delegate -> production DownloadInbox.receive/claim -> independent hash and production FARCaptureOriginal','packages':package_rows},indent=2)+'\n')
if __name__=='__main__':main()
