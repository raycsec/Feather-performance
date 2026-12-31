"""Check our scratch compiler product, independently of the signing review under test."""
from pathlib import Path
import sys

sys.path.insert(0,str(Path(__file__).resolve().parents[1] / "Integration"))
from macho import inspect

def check(path):
    with path.open("rb") as source:
        images=inspect(source,path.stat().st_size,sections=True)
    if len(images)!=1 or images[0]["cpu"]!=0x0100000c or images[0]["filetype"]!=2:
        raise ValueError("expected one arm64 MH_EXECUTE slice, not an object or host-architecture substitute")
    if images[0]["has_lc_code_signature"] or not images[0]["section_count"]:
        raise ValueError("expected linked sections without LC_CODE_SIGNATURE")
    print("PASS: independent Mach-O reader found one arm64 MH_EXECUTE, real sections and no original code signature")

if __name__=="__main__":
    check(Path(sys.argv[1]))
