"""Seed only a new simulator app's Documents. Never install or launch the device IPA."""
import argparse, hashlib, json, os, pathlib, plistlib, re, shutil, stat, uuid, zipfile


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
        name=pathlib.Path(meta["FEATHER_SMOKE_FROZEN"])
        h=meta["FEATHER_SMOKE_SHA256"]; n=int(meta["FEATHER_SMOKE_BYTES"])
        if name.parent!=docs or name.stat().st_size!=n or digest(name)!=h: raise ValueError("source changed")
        record=a.container/"Library/Application Support/FeatherOriginalImportIndex-v1/records"/(h+"-"+str(n)+".json")
        if record.stat().st_size>65536: raise ValueError("unexpected receipt")
        receipt=json.loads(record.read_bytes())
        if receipt["schema"]!=1 or receipt["original"]!={"byteCount":n,"sha256":h}: raise ValueError("no matching committed receipt for device artifact")
        uuid.UUID(receipt["versionID"])
        if not re.fullmatch("[0-9a-f]{64}",receipt["manifestSHA256"]): raise ValueError("missing sealed import")
        print("Verified unchanged frozen archive and the running app's exact-byte import receipt:", h)
        return
    if a.mode=="synthetic":
        item=docs/"Feather CI Document.ZIP"; fixture(item,["CI Local Fixture"])
        env={"FEATHER_SMOKE_DOCUMENT":str(item)}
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
             "FEATHER_SMOKE_BAD":str(broken),"FEATHER_SMOKE_MULTI":str(ambiguous)}
    a.manifest.write_text(json.dumps(env))


if __name__=="__main__": main()
