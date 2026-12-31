#!/usr/bin/env python3
"""Opt-in physically allocated high-entropy directory + full loopback readback.
No user input other than the benchmark workspace or output JSON; no credentials."""
import argparse,hashlib,http.client,json,os,pathlib,platform,resource,shutil,stat,struct,subprocess,tempfile,time,zipfile,zlib
from test_virtual import BASE,Archive,Server,Remote,bind
MIB=1<<20;GIB=1<<30
def sample_bytes(i,n):return hashlib.shake_256(f"Feather-host-dense-v1/{i}".encode('ascii')).digest(n)
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--work-parent',type=pathlib.Path,required=True)
 p.add_argument('--gib',type=int,choices=[1,5,20,30],required=True);p.add_argument('--allow-dense',action='store_true');p.add_argument('--out',type=pathlib.Path,required=True);a=p.parse_args()
 if not a.allow_dense:raise SystemExit('Explicit --allow-dense is required.')
 if platform.system()!='Linux':raise SystemExit('Host benchmark currently uses Linux linker wrappers only.')
 work=a.work_parent.resolve(strict=True);size=a.gib*GIB+123;reserve=max(8*GIB,shutil.disk_usage(work).total//4)
 if not work.is_dir() or shutil.disk_usage(work).free<size+reserve:raise SystemExit('Not enough safe headroom; no fixture created.')
 if a.out.exists():raise SystemExit('Refusing to replace an existing report.')
 with tempfile.TemporaryDirectory(dir=work,prefix='feather-owned-dense-') as name:
  root=pathlib.Path(name);app=root/'Bench.app';app.mkdir();asset=app/'fixture.bin';so=root/'probe.so'
  subprocess.run(['cc','-Wall','-Wextra','-Werror','-O2','-shared','-fPIC',BASE/'Feather/Backend/Server/VirtualStore.c',BASE/'Feather/Utilities/ExternalAppTree/FeatherExternalAppTree.c',BASE/'Tests/VirtualOTA/pread_fault.c','-Wl,--wrap=pread','-Wl,--wrap=pread64','-lz','-lcrypto','-pthread','-o',so],check=True)
  lib=bind(so);want=hashlib.sha256();wantcrc=0;samples=[];start=time.monotonic()
  with asset.open('xb',buffering=0) as f:
   for i,pos in enumerate(range(0,size,MIB)):
    if i%64==0 and shutil.disk_usage(root).free < (size-pos)+reserve:raise RuntimeError('Volume headroom changed; stopped without consuming reserve.')
    block=sample_bytes(i,min(size-pos,MIB));f.write(block);want.update(block);wantcrc=zlib.crc32(block,wantcrc)
    if i in (0,a.gib*512,a.gib*1024-1):samples.append(len(zlib.compress(block[:65536],1))/65536)
   os.fsync(f.fileno())
   if hasattr(os,'posix_fadvise'):os.posix_fadvise(f.fileno(),0,0,os.POSIX_FADV_DONTNEED)
  generate_s=time.monotonic()-start;asset.chmod(0o444)
  before=asset.stat();allocated=before.st_blocks*512
  if allocated<0.95*size:raise RuntimeError('Not a dense on-disk source on this filesystem.')
  (app/'Info.plist').write_text('<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>example.feather.dense</string></dict></plist>')
  (app/'Info.plist').chmod(0o444);app.chmod(0o555)
  try:
   with Archive(lib,app) as archive:
    if archive.rc:raise OSError(archive.rc,os.strerror(archive.rc))
    with Server(archive) as server:
     status,headers,empty=server.call('HEAD');assert status==200 and not empty and int(headers['Content-Length'])==archive.size
     with zipfile.ZipFile(Remote(server)) as z:
      info=z.getinfo('Payload/Bench.app/fixture.bin');assert info.CRC==wantcrc and info.file_size==size and info.compress_size==size and info.compress_type==zipfile.ZIP_STORED and stat.S_IMODE(info.external_attr>>16)==0o444
      assert (size<=0xffffffff or info.extract_version>=45)
      st,_,header=server.call(r=f'bytes={info.header_offset}-{info.header_offset+29}');assert st==206 and header[:4]==b'PK\x03\x04'
      fn,extra=struct.unpack_from('<HH',header,26);start_of_data=info.header_offset+30+fn+extra
      assert z.read('Payload/Bench.app/Info.plist')==(app/'Info.plist').read_bytes()
     # GET the ENTIRE logical IPA in one actual response; discard each verified
     # buffer, never create a second source-sized file.
     then=time.monotonic();c=http.client.HTTPConnection('127.0.0.1',server.server.server_port,timeout=60);c.request('GET','/app.ipa');res=c.getresponse()
     assert res.status==200 and int(res.getheader('Content-Length'))==archive.size
     pos=actualcrc=0;body=hashlib.sha256();whole=hashlib.sha256()
     while block:=res.read(2*MIB):
      whole.update(block);lo=max(pos,start_of_data);hi=min(pos+len(block),start_of_data+size)
      if hi>lo:
       part=memoryview(block)[lo-pos:hi-pos];body.update(part);actualcrc=zlib.crc32(part,actualcrc);del part
      pos+=len(block)
     c.close();get_s=time.monotonic()-then
     assert pos==archive.size and body.digest()==want.digest() and actualcrc==wantcrc
     # Second full pass via stdlib ZipExtFile verifies the independent CRC at EOF
     # and exercises many bounded offset/length requests rather than one socket.
     then=time.monotonic();reads=0;checked=hashlib.sha256();n=0
     with zipfile.ZipFile(Remote(server)) as z, z.open('Payload/Bench.app/fixture.bin') as f:
      while block:=f.read(4*MIB):checked.update(block);n+=len(block);reads+=1
     range_s=time.monotonic()-then;assert n==size and checked.digest()==want.digest()
     assert not any(root.rglob('*.ipa')) and not any(root.rglob('*.zip'))
     after=asset.stat();assert (before.st_dev,before.st_ino,before.st_size,before.st_mtime_ns,allocated)==(after.st_dev,after.st_ino,after.st_size,after.st_mtime_ns,after.st_blocks*512)
     result={'commit':subprocess.check_output(['git','-C',BASE,'rev-parse','HEAD'],text=True).strip(),'host':platform.platform(),'workload':'original, deterministic, high-entropy, fully allocated data, not a signed installable app','size':size,'source_allocated':allocated,'sample_deflate_ratio':samples,'source_sha256':want.hexdigest(),'source_crc32':f'{wantcrc:08x}','virtual_zip_bytes':archive.size,'virtual_zip_sha256':whole.hexdigest(),'archive_files_written':0,'index_and_verifier_bytes':lib.fe_vzip_index_bytes(archive.zip),'generate_seconds':generate_s,'seal_seconds':archive.prepare_seconds,'full_http_get_seconds':get_s,'full_stdlib_zip_read_across_ranges_seconds':range_s,'range_reader_chunks':reads,'process_peak_rss_kib':resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,'reserve_bytes':reserve,'source_still_readonly':True,'scope':'Production C read/ZIP path, Python test HTTP adapter + real loopback client; no Vapor, TLS, device, signing, lock-screen or OS installation.'}
  finally:app.chmod(0o700)
 with a.out.open('x') as out:json.dump(result,out,indent=2);out.write('\n')
 print(json.dumps(result))
if __name__=='__main__':main()
