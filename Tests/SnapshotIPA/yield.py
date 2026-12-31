"""Live lease on production CAS -> raw DEFLATE -> provisional ZIP; small synthetic inputs only."""
import ctypes as C, errno, hashlib, os, pathlib, random, shutil, stat, sys, threading, uuid, zipfile
lib=C.CDLL(sys.argv[1]); base=pathlib.Path(sys.argv[2]); base.mkdir()
store=base/'store'; app=base/'Yield.app'; app.mkdir()
M=1<<20
class Stats(C.Structure):
    _fields_=[(x,C.c_uint64) for x in ['logical','new','entries','manifest']]+[
        ('seal',C.c_char*65),('name',C.c_char*256),('stored',C.c_uint64)]
assert C.sizeof(Stats)==lib.fs_snapshot_stats_size()
P=C.c_void_p; U=C.c_uint; Path=C.c_char_p
Stop=C.CFUNCTYPE(C.c_int,P); Tick=C.CFUNCTYPE(None,P,C.c_int64,C.c_int64)
Live=C.CFUNCTYPE(U); Wait=C.CFUNCTYPE(C.c_int32,P,C.c_uint64,C.c_uint64)
lib.fs_snapshot.argtypes=[C.c_int,Path,Path,Path,Stop,Tick,P,C.POINTER(Stats)]
lib.FARAcquireCodecBudget.argtypes=[U,U,Live,Wait,P,C.POINTER(P),C.POINTER(U)]
lib.FARReleaseCodecBudget.argtypes=[P];lib.FARReleaseCodecBudget.restype=None
lib.FARWriteSnapshotIPAWithLease.argtypes=[Path,Path,Path,Path,C.c_int,C.c_uint64,P,Stop,Tick,P]
rng=random.Random(446)
data=(rng.randbytes(31203)*42+rng.randbytes(504011)+b'fixture'*64791)*5+b'END'
(app/'data').write_bytes(data);(app/'data').chmod(0o755);os.utime(app/'data',(1700000000,1700000000))
(app/'Info.plist').write_bytes(b'synthetic');gen=str(uuid.uuid4()).encode()
s=Stats();assert lib.fs_snapshot(1,os.fsencode(store),gen,os.fsencode(app),Stop(),Tick(),None,C.byref(s))==0
shutil.rmtree(app);expected=hashlib.sha256(data).digest()
def acquire(wanted,live,wait):
    lease=P();width=U()
    rc=lib.FARAcquireCodecBudget(wanted,6,live,wait,None,C.byref(lease),C.byref(width))
    return rc,lease,width.value
def run(mode):
    active=threading.Event();queued=threading.Event();peer_has=threading.Event();release=threading.Event()
    errors=[];widths=set();done=0;draining=False;peer_rc=[]
    output=base/(mode+'.ipa')
    @Live
    def live():
        nonlocal draining
        if mode in ('pressure','cancel') and done>=M:
            draining=True
            return 1 if mode=='cancel' or done>=5*M else 3
        return 6
    @Stop
    def stop(_):
        return mode=='cancel' and draining
    @Wait
    def waiting(*_):
        queued.set();return 0
    def peer():
        if not active.wait(6):errors.append('writer never reached six live workers');return
        rc,lease,width=acquire(5,Live(),waiting);peer_rc.append((rc,width))
        # No slot becomes available until corresponding workers joined and
        # payload/dictionary/hash/output buffers were freed. The ZIP is still private.
        if lib.test_live_threads()!=1 or lib.test_slot_buffers()!=4 or output.exists():
            errors.append('early grant or publication')
        peer_has.set();release.wait(6)
        if lease:lib.FARReleaseCodecBudget(lease)
    @Tick
    def tick(_,n,total):
        nonlocal done
        done=n;lanes=lib.test_live_threads()
        if n>=M and n<total:widths.add(lanes)
        if mode=='fair' and lanes==6 and n>=M and not active.is_set():
            active.set()
            if not queued.wait(6) or peer_has.is_set():errors.append('peer failed to block')
        if mode=='fair' and lanes==1 and n<total:
            if not peer_has.wait(6):errors.append('peer never admitted mid-member')
    rc,lease,width=acquire(6,live,Wait());assert rc==0 and width==6
    peer_thread=threading.Thread(target=peer,daemon=True) if mode=='fair' else None
    if peer_thread:peer_thread.start()
    try:
        rc=lib.FARWriteSnapshotIPAWithLease(os.fsencode(store),gen,s.seal,os.fsencode(output),-2,4096,lease,stop,tick,None)
        assert lib.test_live_threads()==lib.test_slot_buffers()==0
    finally:
        release.set();lib.FARReleaseCodecBudget(lease)
        if peer_thread:peer_thread.join(8)
    assert not errors,errors
    if mode=='fair':
        assert peer_rc==[(0,5)] and {6,1}<=widths, (peer_rc,widths)
    if mode=='pressure':
        assert {6,3,1}<=widths and draining,widths
    if mode=='cancel':
        assert rc==errno.ECANCELED and draining and not output.exists()
    else:
        assert rc==0
        with zipfile.ZipFile(output) as z:
            item=z.getinfo('Payload/Yield.app/data')
            assert z.testzip() is None and item.compress_type==zipfile.ZIP_DEFLATED
            assert hashlib.sha256(z.read(item)).digest()==expected and z.read('Payload/Yield.app/Info.plist')==b'synthetic'
            assert item.external_attr>>16==stat.S_IFREG|0o755 and item.date_time==(2023,11,14,22,13,20)
        output.unlink()
    assert not list(base.glob('.snapshot-ipa-*'))
    rc,recovered,w=acquire(6,Live(),Wait());assert rc==0 and w==6
    lib.FARReleaseCodecBudget(recovered)
for mode in ['fair','pressure','cancel']:run(mode)
print('PASS: actual leased CAS writer mid-member FIFO handoff (6→1 + peer 5), pressure 6→3→1, joins/free before grant, CRC/SHA/metadata, cancelled drain and full lease recovery')
