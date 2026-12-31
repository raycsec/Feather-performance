"""Seed only a new simulator app's Documents. Never install or launch the device IPA."""
import argparse, hashlib, json, os, pathlib, plistlib, re, shutil, sqlite3, stat, uuid, zipfile
from contextlib import closing


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""): h.update(block)
    return h.hexdigest()


def fixture(dest, names, *, corrupt=False):
    def item(z, path, data, mode):
        info = zipfile.ZipInfo(path)
        info.create_system = 3
        info.external_attr = (stat.S_IFREG | mode) << 16
        z.writestr(info, data)
    marker = b"fixture-unique-data-for-CRC-check"
    with zipfile.ZipFile(dest,"x",compression=zipfile.ZIP_STORED) as z:
        for n, name in enumerate(names):
            base = "Payload/" + name + ".app/"
            info = dict(CFBundleIdentifier="org.example.feather.fixture" + str(n), CFBundleName=name, CFBundleDisplayName=name,
                        CFBundleVersion="1",CFBundleShortVersionString="1.0",CFBundleExecutable="Fixture",CFBundlePackageType="APPL")
            item(z,base+"Info.plist",plistlib.dumps(info),0o644)
            item(z,base+"Fixture",b"Unsigned fixture; never executed.\n",0o755)
            item(z,base+"Resource.txt",marker + bytes(1 << 16),0o644)
    if corrupt:
        data=dest.read_bytes()
        if data.count(marker)!=1: raise ValueError("CRC fixture is not specific")
        dest.write_bytes(data.replace(marker, b"X"+marker[1:]))
    dest.chmod(0o444)


def read_contract(asset):
    # Clean ASCII member shape; never use paths in the ZIP as filesystem destinations.
    with zipfile.ZipFile(asset) as z:
        infos=[i for i in z.infolist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist",i.filename)]
        if len(infos)!=1 or not 0<infos[0].file_size<=4<<20: raise ValueError("expected one root app")
        info=plistlib.loads(z.read(infos[0])); root=infos[0].filename[:-len("Info.plist")]
        title=info.get("CFBundleDisplayName") or info["CFBundleName"]
        bid=info["CFBundleIdentifier"]
        if not isinstance(title,str) or not title or not re.fullmatch(r"[A-Za-z0-9.-]{3,255}",bid): raise ValueError("invalid metadata")
        children={i.filename[len(root):].strip("/") for i in z.infolist() if i.filename.startswith(root)}
        children.discard("")
        # Some directories can be implicit; a conservative lower bound for verifying a second page.
        return title,bid,len(children)


def verify_source(container,name,h,n):
    docs=container/"Documents"
    mode=name.lstat().st_mode
    if name.parent!=docs or name.is_symlink() or not stat.S_ISREG(mode) or stat.S_IMODE(mode)!=0o444 or name.stat().st_size!=n or digest(name)!=h:
        raise ValueError("source changed")


def verify_import(container,name,h,n,bid):
    verify_source(container,name,h,n)
    support=container/"Library/Application Support"
    record=support/"FeatherOriginalImportIndex-v1/records"/(h+"-"+str(n)+".json")
    if record.is_symlink() or not record.is_file() or not 0<record.stat().st_size<=65536: raise ValueError("unexpected receipt")
    receipt=json.loads(record.read_bytes())
    if receipt["schema"]!=1 or receipt["original"]!={"byteCount":n,"sha256":h}: raise ValueError("no matching committed receipt")
    version=str(uuid.UUID(receipt["versionID"]));seal=receipt["manifestSHA256"]
    if not re.fullmatch("[0-9a-f]{64}",seal): raise ValueError("missing sealed import")
    expected=hashlib.sha256(f"Feather-Original-IPA/v1\n{h}\n{n}\n{version}\n{seal}".encode()).hexdigest()
    if receipt["checksum"]!=expected: raise ValueError("receipt checksum mismatch")
    generation=support/"FeatherBundleSnapshots-v1"/version
    manifest=generation/"manifest";seal_path=generation/"seal"
    if any(p.is_symlink() or not p.is_file() for p in (manifest,seal_path)) or not 0<manifest.stat().st_size<=32<<20 or seal_path.stat().st_size!=32 or seal_path.read_bytes().hex()!=seal or digest(manifest)!=seal:
        raise ValueError("manifest seal mismatch")
    with manifest.open("rb") as f:
        if f.read(44)!=b"FSOBJ01\0"+version.encode("ascii"):raise ValueError("wrong sealed generation")
    db=support/"Feather.sqlite"
    if db.is_symlink() or not db.is_file(): raise ValueError("missing app database")
    with closing(sqlite3.connect(db.as_uri()+"?mode=ro",uri=True,timeout=3)) as cn:
        cn.execute("pragma query_only=on")
        matched=cn.execute("select count(*) from ZIMPORTED where lower(ZUUID)=? and ZIDENTIFIER=?",(version,bid)).fetchone()[0]
        total=cn.execute("select count(*) from ZIMPORTED").fetchone()[0]
        if matched!=1 or total!=1:raise ValueError("wrong database rows")
    return {"originalSHA256":h,"originalBytes":n,"sourceUnchanged":True,"receiptMatches":True,"sealedGenerationMatches":True,"oneLibraryRowMatches":True}


def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("mode",choices=["synthetic","frozen","verify"])
    ap.add_argument("container",type=pathlib.Path)
    ap.add_argument("manifest",type=pathlib.Path)
    a=ap.parse_args()
    docs=a.container / "Documents"
    if not docs.is_dir(): raise ValueError("missing app Documents")
    if a.mode=="verify":
        meta=json.loads(a.manifest.read_bytes())
        key="FEATHER_SMOKE_FROZEN" if "FEATHER_SMOKE_FROZEN" in meta else "FEATHER_SMOKE_DOCUMENT"
        name=pathlib.Path(meta[key]);h=meta["FEATHER_SMOKE_SHA256"];n=int(meta["FEATHER_SMOKE_BYTES"]);bid=meta["FEATHER_SMOKE_BUNDLE"]
        facts=verify_import(a.container,name,h,n,bid)
        for item in ("BAD","MULTI"):
            if "FEATHER_SMOKE_"+item in meta:
                original=pathlib.Path(meta["FEATHER_SMOKE_"+item])
                verify_source(a.container,original,meta["FEATHER_SMOKE_"+item+"_SHA256"],int(meta["FEATHER_SMOKE_"+item+"_BYTES"]))
                facts[item.lower()+"SourceUnchanged"]=True
        print(json.dumps(facts,sort_keys=True))
        return
    if a.mode=="synthetic":
        item=docs/"Feather CI Document.ZIP"; fixture(item,["CI Local Fixture"])
        env={"FEATHER_SMOKE_DOCUMENT":str(item),"FEATHER_SMOKE_SHA256":digest(item),"FEATHER_SMOKE_BYTES":str(item.stat().st_size),"FEATHER_SMOKE_BUNDLE":"org.example.feather.fixture0"}
    else:
        source=pathlib.Path(os.environ["FEATHER_TEST_UNSIGNED_IPA"])
        h=os.environ["FEATHER_TEST_UNSIGNED_SHA256"]
        if not re.fullmatch("[0-9a-f]{64}",h) or source.is_symlink() or not source.is_file() or digest(source)!=h: raise ValueError("frozen source missing or mismatched")
        # Raw copy with intentionally different suffix. Not passed to simctl install.
        frozen=docs/("Frozen-"+h[:12]+".ZIP")
        with source.open("rb") as f, frozen.open("xb") as g: shutil.copyfileobj(f,g,1<<20)
        frozen.chmod(0o444)
        if digest(frozen)!=h: raise ValueError("fixture transfer hash mismatch")
        title,bid,lower=read_contract(frozen)
        ambiguous=docs/"Two Apps.ipa"; fixture(ambiguous,["CI Ambiguous A","CI Ambiguous B"])
        broken=docs/"Damaged Build.zip"; fixture(broken,["CI Damaged Resource"],corrupt=True)
        env={"FEATHER_SMOKE_FROZEN":str(frozen),"FEATHER_SMOKE_SHA256":h,"FEATHER_SMOKE_BYTES":str(frozen.stat().st_size),
             "FEATHER_SMOKE_NAME":title,"FEATHER_SMOKE_BUNDLE":bid,"FEATHER_SMOKE_MEMBER_MIN":str(lower),
             "FEATHER_SMOKE_BAD":str(broken),"FEATHER_SMOKE_MULTI":str(ambiguous),
             "FEATHER_SMOKE_BAD_SHA256":digest(broken),"FEATHER_SMOKE_BAD_BYTES":str(broken.stat().st_size),
             "FEATHER_SMOKE_MULTI_SHA256":digest(ambiguous),"FEATHER_SMOKE_MULTI_BYTES":str(ambiguous.stat().st_size)}
    a.manifest.write_text(json.dumps(env))


if __name__=="__main__": main()
