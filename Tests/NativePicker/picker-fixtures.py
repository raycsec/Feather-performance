"""Strictly this disposable simulator, two known document inputs and two matched receipts."""
import hashlib,importlib.util,json,os,pathlib,plistlib,re,shutil,sqlite3,stat,subprocess,sys,uuid,zipfile
from contextlib import closing

SOURCE="0712d370f740d69ec30161568021c45919ff496d"
METHOD="testNativeFilesPickerImportsBoth"
CASES=(
 ("small","Feather-QA-Small-2ca78d8c2a5e.ZIP","org.example.feather.fixture0",66699,"2ca78d8c2a5e5341e1178d20286b9ceb786c72aef8719a6a336a1db8577c2b1a"),
 ("frozen","Feather-QA-Device-570fdfcb1d43.ZIP","thewonderofyou.Feather",15105940,"570fdfcb1d43cdd1fb21022a042c156453697df36027226a094e344d217fbb01"))
class Stop(Exception):pass
def need(ok,code):
    if not ok:raise Stop(code)
def safe(root,p):
    need(not p.is_symlink() and p.resolve()==root.resolve()/p.relative_to(root),"unexpectedSymlink")
    return p
def checked(root,dev):
    need(str(uuid.UUID(dev)).upper()==dev.upper() and str(uuid.UUID(root.name)).upper()==root.name.upper()
       and root.parts[-8:-1]==("CoreSimulator","Devices",dev,"data","Containers","Data","Application") and root.is_dir() and not root.is_symlink(),"wrongSimulator")
    return root
def digest(p,maximum):
    with os.fdopen(os.open(p,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),"rb") as f:
        st=os.fstat(f.fileno());need(stat.S_ISREG(st.st_mode) and 0<st.st_size<=maximum,"notBoundedRegular")
        return hashlib.file_digest(f,"sha256").hexdigest()
def attest(p,c):
    st=p.lstat()
    need(stat.S_ISREG(st.st_mode) and st.st_nlink==1 and stat.S_IMODE(st.st_mode)==0o444 and st.st_size==c[3] and digest(p,c[3])==c[4],"sourceMismatch")
def prepare(root,ipa):
    doc=safe(root,root/"Documents");need(doc.is_dir(),"documentsUnavailable");out=doc/"Feather-QA";out.mkdir(mode=0o700)
    need(not ipa.is_symlink() and ipa.is_file() and ipa.stat().st_size==CASES[1][3] and digest(ipa,CASES[1][3])==CASES[1][4],"wrongDeviceIPA")
    # Use the original generator, not a new or more permissive package layout.
    mod=importlib.util.spec_from_file_location("frozenSeed",pathlib.Path.cwd()/"Tests/SimulatorUI/seed.py")
    seed=importlib.util.module_from_spec(mod);mod.loader.exec_module(seed)
    seed.fixture(out/CASES[0][1],["CI Local Fixture"])
    with ipa.open("rb") as src,(out/CASES[1][1]).open("xb") as dst:shutil.copyfileobj(src,dst,1<<20);os.fchmod(dst.fileno(),0o444)
    out.chmod(0o555)
    for c in CASES:
        p=out/c[1];attest(p,c);title,bid,_=seed.read_contract(p);need(bid==c[2],"metadataMismatch")
def record(root,c):
    p=safe(root,root/"Documents/Feather-QA"/c[1]);need(p.is_file(),"sourceUnavailable");attest(p,c)
    return stored_record(root,c)
def stored_record(root,c):
    # Caller independently attests the file in its actual owning provider's container.
    support=root/"Library/Application Support"
    r=safe(root,support/"FeatherOriginalImportIndex-v1/records"/(c[4]+"-"+str(c[3])+".json"))
    need(r.is_file() and 0<r.stat().st_size<=65536,"receiptUnavailable")
    j=json.loads(r.read_bytes());need(j.get("schema")==1 and j.get("original")=={"sha256":c[4],"byteCount":c[3]},"receiptMismatch")
    version=str(uuid.UUID(j["versionID"]));seal=j["manifestSHA256"];need(re.fullmatch("[a-f0-9]{64}",seal),"invalidSeal")
    payload="Feather-Original-IPA/v1\n"+c[4]+"\n"+str(c[3])+"\n"+version+"\n"+seal
    need(j.get("checksum")==hashlib.sha256(payload.encode("ascii")).hexdigest(),"receiptChecksum")
    v=support/"FeatherBundleSnapshots-v1"/version
    m=safe(root,v/"manifest");s=safe(root,v/"seal")
    need(s.is_file() and s.stat().st_size==32 and s.read_bytes().hex()==seal and digest(m,32<<20)==seal,"manifestMismatch")
    with m.open("rb") as f:need(f.read(44)==b"FSOBJ01\0"+version.encode("ascii"),"manifestVersionMismatch")
    db=safe(root,support/"Feather.sqlite");need(db.is_file(),"libraryIndexUnavailable")
    for suffix in ("-wal","-shm"):
        safe(root,support/("Feather.sqlite"+suffix))
    with closing(sqlite3.connect(db.as_uri()+"?mode=ro",uri=True,timeout=3)) as cn:
        cn.execute("pragma query_only=on")
        n=cn.execute("select count(*) from ZIMPORTED where lower(ZUUID)=? and ZIDENTIFIER=?",(version,c[2])).fetchone()[0]
        need(n==1,"libraryRecordMismatch")
    return dict(kind=c[0],sha256=c[4],bytes=c[3],readOnly=True,receiptMatches=True,sealedManifestMatches=True,libraryRecordMatches=True)
def result_ok(result):
    def get(what):return json.loads(subprocess.check_output(["xcrun","xcresulttool","get","test-results",what,"--path",result],timeout=45))
    summary=get("summary")
    need(summary.get("passedTests")==1 and summary.get("failedTests")==0 and summary.get("skippedTests")==0,"unexpectedTestCounts")
    def walk(nodes):
        for node in nodes:
            if node.get("nodeType")=="Test Case":
                ident=node.get("nodeIdentifier") or node.get("name","")
                yield ident,str(node.get("result","")).lower()
            else:yield from walk(node.get("children",[]))
    rows=list(walk(get("tests").get("testNodes",[])))
    need(len(rows)==1 and rows[0][1]=="passed" and re.search(r"(?:^|[/ .])"+METHOD+r"(?:\(\))?$",rows[0][0]),"unexpectedTestMethod")
def main():
    op,dev,p,*args=sys.argv[1:];root=checked(pathlib.Path(p),dev)
    if op=="prepare":prepare(root,pathlib.Path(args[0]));return
    need(op in ("verify","inspect"),"badMode");facts=[]
    for c in CASES:
        try:
            facts.append(record(root,c));print("NATIVE_PICKER_AUDIT "+c[0]+".receiptSealAndRowMatched")
        except Exception as e:
            reason=e.args[0] if isinstance(e,Stop) else "sourceReceiptOrStoreUnavailable"
            print("NATIVE_PICKER_AUDIT "+c[0]+"."+reason)
            if op=="verify":raise
    if op=="verify":
        result_ok(pathlib.Path(args[0]))
        evidence=dict(schema=1,gate="nativeFilesPicker",source=SOURCE,method=METHOD,passed=True,files=facts)
        # Create the requested fresh JSON only after every check, no partial output.
        dest=pathlib.Path(args[1]);out=dest.with_name("."+dest.name+"-"+uuid.uuid4().hex)
        try:
            with out.open("x") as f:json.dump(evidence,f,sort_keys=True);f.write("\n")
            os.link(out,dest)
        finally:out.unlink(missing_ok=True)
if __name__=="__main__":
    try:main()
    except Stop as e:print("NATIVE_PICKER_HOST "+str(e));raise SystemExit(1)
    except Exception:print("NATIVE_PICKER_HOST sourceResultOrReceiptUnavailable");raise SystemExit(1)
