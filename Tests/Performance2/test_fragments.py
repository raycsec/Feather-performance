#!/usr/bin/env python3
"""Drive the same native worker pool and independently decode the full raw stream."""
import ctypes as C,os,pathlib,random,subprocess,tempfile,unittest,zlib
ROOT=pathlib.Path(__file__).resolve().parents[2]
SRC=r'''
#include <errno.h>
#include "FARDeflatePool.h"
size_t explicit_lane_bytes(void) {
    return FDP_BLOCK + FDP_HEAD + FDP_DICT + FBP_EXPORT_BUCKETS*sizeof(uint64_t);
}
/* Bypass the content heuristic only in this test to force both zlib paths
 * on worst-case expanding input. Input is copied exactly as the pool does. */
int probe_spans(const unsigned char *src,size_t n,int huffman,unsigned char *dst,size_t cap,
                size_t *written,size_t *body,size_t *spill){
    if(n>FDP_BLOCK)return EINVAL;
    FDPSlot s={0};s.data=malloc(FDP_BLOCK);s.out=malloc(FDP_HEAD);s.len=n;
    if(!s.data||!s.out){free(s.data);free(s.out);return ENOMEM;}
    memcpy(s.data,src,n);int e=fdp_encode(&s,huffman?Z_HUFFMAN_ONLY:Z_DEFAULT_STRATEGY);
    *body=s.bodyLen;*spill=s.spillLen;size_t total=s.headLen+s.bodyLen+s.spillLen;
    if(!e&&total+2>cap)e=ENOSPC;
    if(!e){
        memcpy(dst,s.out,s.headLen);memcpy(dst+s.headLen,s.data,s.bodyLen);
        if(s.spillLen)memcpy(dst+s.headLen+s.bodyLen,s.spill,s.spillLen);
        dst[total]=3;dst[total+1]=0;*written=total+2;
    }
    free(s.spill);free(s.out);free(s.data);return e;
}
typedef struct {unsigned char *p;size_t cap,used,fail;} Output;
static int output(void *ctx,const unsigned char *p,size_t n){
    Output *o=ctx;if(o->used>=o->fail)return ECANCELED;
    if(o->cap-o->used<n)return ENOSPC;
    memcpy(o->p+o->used,p,n);o->used+=n;return 0;
}
int pack(const unsigned char *src,size_t len,unsigned lanes,size_t feed,
         size_t fail,unsigned char *dst,size_t cap,size_t *written,unsigned long *crc,
         unsigned *actual,unsigned cycles,size_t shrinkAt,unsigned keep){
    FDPool *p=calloc(1,sizeof(*p));if(!p)return ENOMEM;
    int e=0;
    for(unsigned j=0;j<cycles;j++){
        Output o={dst,cap,0,fail};if(!fdp_open(p,lanes)){e=EAGAIN;break;}
        *actual=p->count;
        for(size_t off=0;off<len&&!e;){size_t take=len-off;if(take>feed)take=feed;
            e=fdp_feed(p,src+off,take,output,&o);off+=take;
            if(!e && keep && off>=shrinkAt && p->count>keep) {
                e=fdp_shrink(p,keep,output,&o);*actual=p->count;
            }}
        if(!e)e=fdp_finish(p,output,&o);
        if(!e&&p->size!=len)e=EIO;
        *written=o.used;*crc=p->crc;
        if(e)break;
    }
    fdp_destroy(p);free(p);return e;
}
'''
class Fragments(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp=tempfile.TemporaryDirectory();p=pathlib.Path(cls.tmp.name)
        (p/'probe.c').write_text(SRC);name=p/'probe.so'
        subprocess.run([os.environ.get('CC','cc'),'-std=gnu11','-shared','-fPIC','-O2','-Wall','-Wextra','-Werror','-I',ROOT/'Feather/Utilities/ArchiveIO',p/'probe.c','-pthread','-lz','-o',name],check=True)
        cls.lib=C.CDLL(str(name));cls.fn=cls.lib.pack
        cls.fn.argtypes=[C.c_void_p,C.c_size_t,C.c_uint,C.c_size_t,C.c_size_t,C.c_void_p,C.c_size_t,C.POINTER(C.c_size_t),C.POINTER(C.c_ulong),C.POINTER(C.c_uint),C.c_uint,C.c_size_t,C.c_uint]
    @classmethod
    def tearDownClass(cls):cls.tmp.cleanup()
    def run_case(self,src,l=4,feed=8191,fail=None,cycles=1,shrinkAt=0,keep=0):
        out=C.create_string_buffer(len(src)+len(src)//12+256);written=C.c_size_t();crc=C.c_ulong();actual=C.c_uint()
        status=self.fn(src,len(src),l,feed,fail if fail is not None else C.c_size_t(-1),out,len(out),C.byref(written),C.byref(crc),C.byref(actual),cycles,shrinkAt,keep)
        return status,out.raw[:written.value],crc.value,actual.value
    def good(self,data,**kw):
        rc,encoded,crc,lanes=self.run_case(data,**kw);self.assertEqual(rc,0)
        self.assertLessEqual(lanes,6)
        d=zlib.decompressobj(-15);raw=d.decompress(encoded)+d.flush()
        self.assertEqual(raw,data);self.assertTrue(d.eof);self.assertFalse(d.unused_data or d.unconsumed_tail)
        self.assertEqual(crc,zlib.crc32(data));return len(encoded)
    def test_boundaries_and_pool_reuse(self):
        r=random.Random(441)
        for n in [0,1,131071,131072,131073,262143,262144,262145,4*262144,4*262144+17]:
            self.good(r.randbytes(n),feed=65536,cycles=2)
    def test_mixed_sections_and_dictionary(self):
        r=random.Random(973);seed=r.randbytes(31323)
        data=(seed*12+b'ABCD'*98304+r.randbytes(700000))*2
        self.assertLess(self.good(data,l=9),len(data)*.8)
    def test_narrow_alphabet_and_zeroes(self):
        r=random.Random(11);mat=bytes(i%16 for i in range(256));data=r.randbytes(900000).translate(mat)
        self.assertLess(self.good(data),len(data)*.64)
        self.assertLess(self.good(bytes(940000)),12000)
    def test_unprofitable_data(self):
        data=random.Random(922).randbytes(2*1024**2+7)
        self.assertLess(self.good(data,feed=131071),len(data)*1.015)
    def test_private_input_survives_mixed_encodings_and_short_tails(self):
        # One dictionary-dependent medium-entropy fragment, one stored and
        # a cheap Huffman fragment alternate on the same lanes for two cycles.
        rng=random.Random(192173)
        narrow=rng.randbytes(256*1024).translate(bytes(i%32 for i in range(256)))
        repeated=rng.randbytes(28037)*12
        src=(rng.randbytes(256*1024-11)+narrow+repeated)*3+b'end'
        before=zlib.crc32(src)
        self.good(src,l=6,feed=11237,cycles=2)
        self.assertEqual(zlib.crc32(src),before)

    def test_forced_expanding_zlib_never_overwrites_unconsumed_input(self):
        fn=self.lib.probe_spans;size=C.POINTER(C.c_size_t)
        fn.argtypes=[C.c_void_p,C.c_size_t,C.c_int,C.c_void_p,C.c_size_t,size,size,size]
        for huffman in (0,1):
            for n in (32767,32768,32769,65537,131073,262144):
                src=random.Random(n).randbytes(n);buf=C.create_string_buffer(n+8192)
                written=C.c_size_t();body=C.c_size_t();spill=C.c_size_t()
                self.assertEqual(fn(src,n,huffman,buf,len(buf),C.byref(written),C.byref(body),C.byref(spill)),0)
                self.assertEqual(zlib.decompress(buf.raw[:written.value],-15),src)
                if n>=65537:self.assertGreater(body.value,0)

    def test_writer_cancellation_with_live_workers(self):
        import errno
        self.assertEqual(self.run_case(random.Random(461).randbytes(3*1024**2),fail=0)[0],errno.ECANCELED)
    def test_shrink_partial_ring(self):
        # Full pending fragments + live, not-yet-submitted tail at a nonzero
        # write index. Preserve ordered raw stream/CRC for each cut.
        data=(random.Random(23).randbytes(21503)*108)+b"tail"
        for at in [1001,262144+37,3*262144+3,5*262144+65531]:
            with self.subTest(at=at):
                self.good(data,feed=13711,l=6,shrinkAt=at,keep=1)
        import errno
        self.assertEqual(self.run_case(data,l=6,feed=13711,shrinkAt=3*262144,keep=1,fail=0)[0],errno.ECANCELED)
    def test_encoder_lane_memory_bound(self):
        # Does not count zlib, threads, allocator overhead, or whole-process RSS.
        # Those need corroboration from a fresh native process, not a Python host.
        self.lib.explicit_lane_bytes.restype=C.c_size_t
        self.assertLessEqual(self.lib.explicit_lane_bytes(),336*1024)

    def test_unaligned_repeat_survives_anchored_sampling(self):
        rng=random.Random(92711)
        for n in (31051,31317,32003):
            period=rng.randbytes(n)
            src=rng.randbytes(423)+period*23
            self.assertLess(self.good(src,l=4,feed=131069),len(src)*0.20)

    def test_pressure_budget(self):
        self.assertNotEqual(self.run_case(b'abc',l=1)[0],0)
if __name__=='__main__':unittest.main()
