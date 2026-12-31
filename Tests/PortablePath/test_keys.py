"""Differential regression against the independent standard-library Unicode database."""
import ctypes as C
from pathlib import Path
import random, subprocess, tempfile, unicodedata as u

root=Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory() as d:
    d=Path(d); so=d/'key.so'; src=d/'probe.c'
    src.write_text('#include "FPPathKey.h"\nint getkey(const char *p,size_t n,char *out){return fp_key(p,n,out);}\n')
    subprocess.run(['cc','-std=c11','-O2','-Wall','-Wextra','-Werror','-shared','-fPIC',
                    '-I'+str(root/'Feather/Utilities/PortablePath'),str(src),'-o',str(so)],check=True)
    f=C.CDLL(str(so)).getkey;f.argtypes=[C.c_char_p,C.c_size_t,C.c_char_p]
    def key(raw):
        s=raw.encode('utf-8') if isinstance(raw,str) else raw
        buf=C.create_string_buffer(1024)
        return buf.value.decode('utf-8') if f(s,len(s),buf) else None
    def expected(s):return u.normalize('NFD',u.normalize('NFD',s).casefold())
    assert key('合法目录 /图') is None
    invalid_octets = [bytes.fromhex(h) for h in (
        '630064', '7a7f', '7a85', 'c0af', 'eda080', 'f4908080', 'c3',
    )]
    for sample in [b'',b'.',b'..',b'bad.',b'bad ',b'a/b',*invalid_octets,'a\u0085b','\u202e','\ufeff','\uff0f','\uff3c','\u034f','\ufe0f','\u0378','\ue000']:
        assert key(sample) is None,repr(sample)
    samples=['字','写真','音声','맛','𠀀','가','가','ᾈ','\u0345\u0301','ß','\u0130','é','e\u0301','a.é','a\u0315\u0300','a\u0300\u0315',
             'Ångström','İçerik','メイン.app','\u1fc3\u0304','가나다라마바','𝄞','a'*255]
    rng=random.Random(302045)
    alphabet='AbCéÅÅßİΣςﬃ場景ようタン가각'+'\u0301\u0315\u0300\u0345\u0304'
    samples.extend(''.join(rng.choices(alphabet,k=rng.randint(1,12))) for _ in range(6000))
    for s in samples:assert key(s)==expected(s),(repr(s),key(s),expected(s))
    covered=0
    # If CI uses another Unicode release, compare the universally stable corpus
    # above; do not claim that newly assigned codepoints are in the pinned profile.
    if u.unidata_version=='15.0.0':
        for i in range(128,0x110000):
            c=chr(i);category=u.category(c)
            if category[0]=='C' or category in ('Zl','Zp'):continue
            s='A'+c+'x'; k=key(s)
            if k is not None:
                assert k==expected(s),(hex(i),k,expected(s))
                covered+=1
        assert covered>140000
    print(f'PASS: {len(samples)} sequence keys; {covered} assigned Unicode 15 scalar comparisons; UTF-8 and conflict boundaries')
