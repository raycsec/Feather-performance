"""Compare the whole locally built Release AUT, not timestamps/build-for-testing logs."""
import hashlib
import json
import os
import stat
import sys
from pathlib import Path


def image(root):
    if root.is_symlink() or root.name!='Feather.app' or not (root/'Feather').is_file():
        raise ValueError('missing actual Release product')
    out={}
    def visit(p):
        s=p.lstat(); mode=s.st_mode
        if stat.S_ISLNK(mode): result=[mode,os.readlink(p)]
        elif stat.S_ISREG(mode):
            with p.open('rb') as f: result=[mode,s.st_size,hashlib.file_digest(f,'sha256').hexdigest()]
        elif stat.S_ISDIR(mode):
            result=[mode]
            for child in sorted(p.iterdir()): visit(child)
        else: raise ValueError('unexpected product member')
        out[str(p.relative_to(root))]=result
    visit(root)
    return hashlib.sha256(json.dumps(out,sort_keys=True,separators=(',',':')).encode()).hexdigest()
if __name__=='__main__': print(image(Path(sys.argv[1])))
