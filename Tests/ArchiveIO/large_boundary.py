"""Synthetic stored ZIP64 fixture with a genuine 30 GiB member, sparse on disk."""
import ctypes, ctypes.util, json, os, shutil, struct, time, zipfile, zlib

def _zero_crc(size):
    lib=ctypes.CDLL(ctypes.util.find_library('z'))
    combine=lib.crc32_combine
    # Test runner and supported Apple devices are LP64.
    combine.argtypes=(ctypes.c_ulong,ctypes.c_ulong,ctypes.c_long)
    combine.restype=ctypes.c_ulong
    unit=65536
    crc_pow=zlib.crc32(bytes(unit)); count,rem=divmod(size,unit); crc=0
    while count:
        if count&1: crc=combine(crc,crc_pow,unit)
        count>>=1
        if count: crc_pow=combine(crc_pow,crc_pow,unit);unit*=2
    return combine(crc,zlib.crc32(bytes(rem)),rem) if rem else crc

def create(path,info,size):
    assert _zero_crc(997333)==zlib.crc32(bytes(997333))
    members=[(b'Payload/Virtual.app/Info.plist',len(info),zlib.crc32(info),info),
             (b'Payload/Virtual.app/Large.dat',size,_zero_crc(size),None)]
    central=[]
    with path.open('wb') as f:
        for name,n,crc,data in members:
            pos=f.tell(); large=n>=0xFFFFFFFF
            extra=struct.pack('<HHQQ',1,16,n,n) if large else b''
            field=0xFFFFFFFF if large else n
            need=45 if large else 20
            f.write(struct.pack('<4s5H3I2H',b'PK\x03\x04',need,0,0,0,33,crc,field,field,len(name),len(extra))+name+extra)
            if data is None: f.seek(n,os.SEEK_CUR)
            else: f.write(data)
            central.append(struct.pack('<4s6H3I5H2I',b'PK\x01\x02',(3<<8)|45,need,0,0,0,33,crc,field,field,
                                       len(name),len(extra),0,0,0,0o100644<<16,pos)+name+extra)
        cd=f.tell(); f.write(b''.join(central)); cdlen=f.tell()-cd; eof64=f.tell()
        f.write(struct.pack('<4sQ2H2I4Q',b'PK\x06\x06',44,45,45,0,0,2,2,cdlen,cd))
        f.write(struct.pack('<4sIQI',b'PK\x06\x07',0,eof64,1))
        f.write(struct.pack('<4s4H2IH',b'PK\x05\x06',0,0,2,2,cdlen,0xFFFFFFFF,0))
    return cd

def check(work,run,info):
    path=work/'virtual-30GiB.ipa'; n=(30<<30)+3
    cd=create(path,info,n)
    with zipfile.ZipFile(path) as z:
        assert len(z.infolist())==2 and z.getinfo('Payload/Virtual.app/Large.dat').file_size==n
        assert z.read('Payload/Virtual.app/Info.plist')==info
        with z.open('Payload/Virtual.app/Large.dat') as h: assert h.read(1024)==bytes(1024)
    out=work/'thirty-output';out.mkdir()
    free=shutil.disk_usage(work).free
    # Reserve is an injected budget ONLY on a host that actually has >=30 GiB available.
    reserve=max(64<<20,free-(20<<30)) if free>=n else 64<<20
    run('extract',path,out,env={'FEATHER_TEST_RESERVE_BYTES':str(reserve)},expected=13)
    assert not list(out.iterdir()) and cd>30<<30
    print(json.dumps({'fixture':'sparse_30GiB_stored_member','logical_member_bytes':n,'central_directory_offset':cd,
                      'archive_physical_bytes':path.stat().st_blocks*512,'logical_archive_bytes':path.stat().st_size,
                      'actual_available_bytes':free,'reserve_bytes':reserve,'disk_gate':'preflight_rejected_no_partial_outputs'},sort_keys=True))
    # Optional only; never scheduled in the default workflow. At least 35 GiB
    # free (checked, not mocked) plus an explicit opt-in to read/process 30 GiB.
    if os.getenv('FEATHER_FULL_30G')=='1':
        if free<35<<30: raise RuntimeError('Full 30 GiB test requires >=35 GiB actual free space.')
        t=time.monotonic();v=run('extract',path,out,env={'FEATHER_TEST_RESERVE_BYTES':str(64<<20)})
        rd=time.monotonic()-t; restored=out/'Payload/Virtual.app/Large.dat'
        assert restored.stat().st_size==n and v['done']>=n
        target=work/'30g-deflated.ipa'; t=time.monotonic(); wr=run('write',out/'Payload/Virtual.app',target,1)
        wt=time.monotonic()-t
        with zipfile.ZipFile(target) as z: assert z.testzip() is None and z.getinfo('Payload/Virtual.app/Large.dat').file_size==n
        print(json.dumps({'fixture':'actual_30GiB_optional_full_roundtrip','read_seconds':round(rd,3),'write_seconds':round(wt,3),
                          'logical_bytes':v['done'],'zip_bytes':target.stat().st_size,'read_rss_kib':v['peak_rss_kib'],
                          'write_rss_kib':wr['peak_rss_kib']},sort_keys=True))
