"""Read Mach-O metadata in our own build. Inspection only; never edits/signs a binary."""
import hashlib
import struct

THIN={b'\xcf\xfa\xed\xfe':('<',True),b'\xfe\xed\xfa\xcf':('>',True),
      b'\xce\xfa\xed\xfe':('<',False),b'\xfe\xed\xfa\xce':('>',False)}
FAT={b'\xca\xfe\xba\xbe':('>',False),b'\xbe\xba\xfe\xca':('<',False),
     b'\xca\xfe\xba\xbf':('>',True),b'\xbf\xba\xfe\xca':('<',True)}

def check(ok,why):
    if not ok: raise ValueError(why)

def inspect(f,size,sections=False):
    def get(pos,n):
        check(0<=pos<=size and 0<=n<=size-pos,"invalid Mach-O extent")
        f.seek(pos); b=f.read(n);check(len(b)==n,"short Mach-O");return b
    magic=get(0,min(4,size))
    if magic not in THIN and magic not in FAT:return []
    def thin(base,length,cpu=None):
        m=get(base,4);check(m in THIN,"unexpected universal slice")
        order,wide=THIN[m]; head=32 if wide else 28
        check(length>=head,"truncated Mach-O header")
        arch,sub,kind,n,bytes_=struct.unpack_from(order+'IIIII',get(base,head),4)
        check(cpu is None or (arch,sub)==cpu,"universal architecture mismatch")
        check(n<=65535 and n*8<=bytes_<=min(16*1024*1024,length-head),"invalid load-command table")
        table=get(base+head,bytes_); at=0; signed=False; dig=hashlib.sha256(); section_count=0
        for _ in range(n):
            check(bytes_-at>=8,"truncated load command")
            cmd,s=struct.unpack_from(order+'II',table,at)
            check(s>=8 and s%4==0 and s<=bytes_-at,"invalid load command size")
            if cmd==0x1d:
                check(s==16 and not signed,"malformed/duplicate LC_CODE_SIGNATURE")
                off,sz=struct.unpack_from(order+'II',table,at+8)
                check(off<=length and sz<=length-off,"signature range outside image")
                signed=True
            if sections and cmd in (1,0x19):
                big=(cmd==0x19); seghead=72 if big else 56; sh=80 if big else 68
                check(s>=seghead,"truncated segment")
                count=struct.unpack_from(order+'I',table,at+seghead-8)[0]
                check(count<=(s-seghead)//sh,"section table outside segment")
                for i in range(count):
                    h=at+seghead+i*sh
                    addr,sz,off=struct.unpack_from(order+('QQI' if big else 'III'),table,h+32)
                    flags=struct.unpack_from(order+'I',table,h+(64 if big else 56))[0]
                    if (flags&255) in (1,0xc,0x12):continue  # virtual zero-fill
                    check(off<=length and sz<=length-off,"section outside Mach-O")
                    dig.update(table[h:h+32]); dig.update(struct.pack('>QQI',addr,sz,flags))
                    for j in range(0,sz,1024*1024):dig.update(get(base+off+j,min(1024*1024,sz-j)))
                    section_count+=1
            at+=s
        check(at==bytes_,"incomplete load-command table")
        return dict(cpu=arch,subtype=sub,filetype=kind,has_lc_code_signature=signed,
                    section_count=section_count,section_sha256=dig.hexdigest() if sections else None)
    if magic in THIN:return [thin(0,size)]
    order,wide=FAT[magic]
    count=struct.unpack(order+'I',get(4,4))[0];stride=32 if wide else 20
    check(0<count<=128 and 8+count*stride<=size,"invalid universal image")
    spans=[]; arches=set(); out=[]
    for i in range(count):
        row=get(8+i*stride,stride)
        arch,sub,off,n=struct.unpack_from(order+('IIQQ' if wide else 'IIII'),row)
        check((arch,sub) not in arches and off>=8+count*stride and n>=28 and n<=size-off
              and all(off>=b or off+n<=a for a,b in spans),"invalid universal slice bounds")
        arches.add((arch,sub));spans.append((off,off+n));out.append(thin(off,n,(arch,sub)))
    return out
