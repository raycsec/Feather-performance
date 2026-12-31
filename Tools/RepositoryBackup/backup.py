#!/usr/bin/env python3
"""Manual public backup or local restore rehearsal. No detach/push/release-write implementation."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import sys
import tempfile
import zipfile
from history import GuardError, REPO, ORIGIN, OID, DIGEST, audit_source_names, advertised, checksum, deps_at_all_trees, git, lfs_pointers, need, pin_bundle, restore, snapshot_main
from public_api import PublicAPI, gather, safe_text

HERE=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(HERE/"Tests/Integration"))
from verify_ipa import verify as verify_ipa

FIXED_LIMIT=512<<20
P9_VERSION="2.11.0"
def save(path,obj):
    path.parent.mkdir(parents=True,exist_ok=True)
    with path.open("x",encoding="utf-8") as f:json.dump(obj,f,sort_keys=True,ensure_ascii=False,indent=2);f.write("\n")

def hashfile(path):
    with path.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()

def public_name(s):
    return isinstance(s,str) and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.+-]{0,179}",s) is not None

def private_dir(path):
    path=path.absolute()
    need(not path.exists() and not path.is_symlink() and path.parent.resolve()==path.parent,"fresh private directory under a real parent required")
    path.mkdir(mode=0o700);return path

def prove_p9(meta,plan,run_sha,repo=None):
    p=plan["p9"];tag=p["tag"];sha=p["sha"]
    need(p.get("version")==P9_VERSION and OID.fullmatch(sha) and sha==run_sha and tag=="feather-unsigned-"+sha[:12] and DIGEST.fullmatch(p["ipa_sha256"]),"wrong P9 source/tag/digest")
    rows=[r for r in meta["releases"] if r["tag_name"]==tag]
    need(len(rows)==1 and rows[0]["draft"] is False and rows[0]["prerelease"] is True and rows[0]["published_at"],"P9 is not a published prerelease")
    assets=rows[0]["assets"]
    names=[a["name"] for a in assets]
    ipas=[a for a in assets if a["name"].lower().endswith(".ipa")]
    need(len(assets)==2 and "SHA256SUMS" in names and len(ipas)==1 and ipas[0].get("digest")=="sha256:"+p["ipa_sha256"] and all(a["state"]=="uploaded" for a in assets),"P9 assets are not the verified bytes/checksums")
    if repo is not None:need(git("rev-parse","refs/tags/"+tag+"^{commit}",cwd=repo).decode().strip()==sha,"P9 tag is not exact commit")

def preflight(api,plan):
    p=plan["p9"];repo=api.one("")
    need(repo.get("full_name")==REPO and repo.get("private") is False and repo.get("visibility")=="public" and repo.get("fork") is True,
         "wrong or non-public source repository")
    need(type(p["run"]) is int and p["run"]>0 and OID.fullmatch(p["sha"]) and p["tag"]=="feather-unsigned-"+p["sha"][:12],
         "invalid reviewed P9 identity")
    run=api.one("/actions/runs/"+str(p["run"]))
    need(run.get("id")==p["run"] and run.get("status")=="completed" and run.get("head_sha")==p["sha"]
         and run.get("head_branch")=="work/performance-background" and run.get("path")==".github/workflows/feather-performance.yml"
         and run.get("head_repository",{}).get("full_name")==REPO,"P9 run source or status differs")
    rel=api.one("/releases/tags/"+p["tag"])
    r={k:rel.get(k) for k in ("tag_name","draft","prerelease","published_at")}
    r["assets"]=api.pages("/releases/"+str(int(rel["id"]))+"/assets")
    prove_p9({"releases":[r]},plan,p["sha"])
    # gather() checks all public runs before reading other inventories.
    return repo

def stream_local(path):
    fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
    with os.fdopen(fd,"rb") as f:
        need(stat.S_ISREG(os.fstat(f.fileno()).st_mode),"cache item is not regular")
        while block:=f.read(256<<10):yield block

def putdata(iterator,path,sha,size,budget):
    need(DIGEST.fullmatch(sha) and type(size) is int and 0<=size<=FIXED_LIMIT and size<=budget[0],"asset size exceeds approved budget")
    need(shutil.disk_usage(path.parent).free>size+(64<<20),"insufficient free space")
    h=hashlib.sha256();n=0
    with path.open("xb") as f:
        for b in iterator:
            n+=len(b);need(n<=size,"response larger than approved");f.write(b);h.update(b)
    need(n==size and h.hexdigest()==sha,"asset identity changed or truncated")
    budget[0]-=n

def verify_ci_zip(path, linked_product=None):
    with zipfile.ZipFile(path) as z:
        rows=z.infolist();need(0<len(rows)<=1000 and len(rows)==len(set(x.filename for x in rows)),"bad CI archive")
        need(sum(x.file_size for x in rows)<=FIXED_LIMIT,"CI archive budget exceeded")
        ipa_observation=None; manifest=None
        for x in rows:
            n=x.filename
            need(not n.startswith("/") and "\\" not in n and not set(n.rstrip("/").split("/"))&{"..",".",""} and not stat.S_ISLNK(x.external_attr>>16),"unsafe CI evidence member")
            if x.is_dir():continue
            if n=="Feather-unsigned.ipa":
                with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
                    ipa=Path(tmp)/"input.ipa"
                    with ipa.open("xb") as f,z.open(x) as source:shutil.copyfileobj(source,f,256<<10)
                    result=verify_ipa(ipa,unsigned=True)
                    ipa_observation=(hashfile(ipa),ipa.stat().st_size,result["host"],result["widget"],result["version"])
            else:
                need(x.file_size<=4<<20 and (n.endswith(".json") or n=="Feather-unsigned.ipa.sha256"),"unreviewed CI evidence format")
                raw=z.read(x).decode("utf-8");safe_text(raw)
                if n.endswith(".json"):
                    data=json.loads(raw)
                    if n=="Feather-unsigned.verification.json":manifest=data
        need(z.testzip() is None,"corrupt CI archive")
        if linked_product:
            sha,digest,version=linked_product
            need(ipa_observation and manifest and ipa_observation==(digest,manifest.get("ipa_bytes"),"com.raysec.feather","com.raysec.feather.activity",version) and
                 manifest.get("signing")=="unsigned" and manifest.get("source_commit")==sha and manifest.get("sha256")==digest and
                 manifest.get("signed_entitlements_present") is False and manifest.get("apple_signature_display")=="not signed at all",
                 "P9 official CI evidence is not the same unsigned released product")

def run_assets(api,meta,plan,out,cache,gap,budget,metadata_only):
    releases=out/"release-assets";evidence=out/"ci-evidence";releases.mkdir();evidence.mkdir()
    p9_id=plan["p9"]["run"]
    for rel in meta["releases"]:
        names={}; sums=None
        for a in rel["assets"]:
            need(type(a["id"]) is int and a["id"]>0,"invalid release asset id")
            id=str(a["id"]);name=a["name"];review=plan["release_assets"].get(id)
            if not review or review.get("reviewed_public_unsigned") is not True:
                gap("release-asset-not-manually-reviewed:"+id);continue
            need(public_name(name) and name not in names and (name.lower().endswith("-unsigned.ipa") or name=="SHA256SUMS"),"unknown or duplicated public asset type: stop for privacy review")
            need(review["name"]==name and review["bytes"]==a["size"] and a["state"]=="uploaded" and DIGEST.fullmatch(review["sha256"]),"release asset identity or state mismatch")
            if a.get("digest"):need(a["digest"]=="sha256:"+review["sha256"],"server asset digest differs")
            else:gap("server-digest-not-available:"+id)
            p=releases/id
            src=cache/("release-"+id) if cache is not None else None
            data=stream_local(src) if src is not None and src.exists() else api.blob("/releases/assets/"+id)
            with tempfile.TemporaryDirectory(dir=out.parent) as t:
                temporary=Path(t)/"approved-release-data"
                putdata(data,temporary,review["sha256"],a["size"],budget)
                if name=="SHA256SUMS":
                    need(a["size"]<=1<<20,"oversized checksum text");sums=p;safe_text(temporary.read_text(encoding="ascii"))
                else:
                    actual=verify_ipa(temporary,unsigned=True)
                    need(actual.get("signing")=="unsigned","release not unsigned")
                    if rel["tag_name"]==plan["p9"]["tag"]:
                        need(actual.get("host")=="com.raysec.feather" and actual.get("widget")=="com.raysec.feather.activity" and
                             actual.get("version")==plan["p9"]["version"],"unexpected P9 product identity/version")
                need(not p.exists(),"duplicated release asset identity");temporary.replace(p)
            names[name]=review["sha256"]
        if sums:
            need(sums.stat().st_size<=1<<20,"oversized checksum text")
            listed={}
            for line in sums.read_text(encoding="ascii").splitlines():
                m=re.fullmatch(r"([0-9a-f]{64}) [ *]([A-Za-z0-9][A-Za-z0-9_.+-]{0,179})",line)
                need(m and m[2] not in listed,"ambiguous release checksum list");listed[m[2]]=m[1]
            need(listed=={k:v for k,v in names.items() if k!="SHA256SUMS"},"release checksum list does not match captured contents")
        elif names:gap("missing-release-checksum-list:"+str(rel["id"]))
    need(all(type(a["id"]) is int and a["id"]>0 for a in meta["artifacts"]),"invalid CI artifact id")
    available={str(a["id"]):a for a in meta["artifacts"]}
    for item in plan["critical_evidence"]:
        if item not in available:gap("critical-evidence-no-longer-listed:"+item)
    p9names=set()
    for id,a in available.items():
        is_p9=a["run"].get("id")==p9_id
        if is_p9:p9names.add(a["name"])
        entry=plan["critical_evidence"].get(id)
        local=cache/("artifact-"+id+".zip") if cache is not None else None
        cached=local is not None and local.exists()
        if not entry or entry.get("reviewed_public") is not True:
            reason=plan.get("accepted_metadata_only",{}).get(id)
            if not is_p9 and reason in ("superseded-noncritical-output","expired-noncritical-report"):
                metadata_only.append({"id":a["id"],"reason":reason,"expired":a["expired"]})
            else:gap(("p9-evidence-not-approved:" if is_p9 else "unarchived-ci-metadata-only:")+id)
            continue
        need(public_name(a["name"]) and entry["name"]==a["name"] and entry["bytes"]==a["size_in_bytes"] and
             entry["run"]==a["run"]["id"] and entry["sha"]==a["run"]["head_sha"] and DIGEST.fullmatch(entry["sha256"]),"wrong artifact approval")
        if a.get("digest"):need(a["digest"]=="sha256:"+entry["sha256"],"artifact digest disagrees")
        if a["expired"] and not cached:gap("critical-evidence-expired:"+id);continue
        data=stream_local(local) if cached else api.blob("/actions/artifacts/"+id+"/zip")
        p=evidence/(id+".zip")
        with tempfile.TemporaryDirectory(dir=out.parent) as t:
            temporary=Path(t)/"approved-evidence"
            putdata(data,temporary,entry["sha256"],entry["bytes"],budget)
            linked=(plan["p9"]["sha"],plan["p9"]["ipa_sha256"],plan["p9"]["version"]) if is_p9 and a["name"]=="Feather-unsigned" else None
            verify_ci_zip(temporary,linked)
            need(not p.exists(),"duplicated evidence identity");temporary.replace(p)
    need("Feather-unsigned" in p9names,"required P9 unsigned CI entry not visible")

def local_copy(source,destination,expected_sha):
    destination.parent.mkdir(parents=True,exist_ok=True)
    need(shutil.disk_usage(destination.parent).free > source.stat().st_size+(256<<20),"insufficient offline restore copy reserve")
    with source.open("rb") as f,destination.open("xb") as g:shutil.copyfileobj(f,g,256<<10)
    need(hashfile(destination)==expected_sha,"offline restore copy mismatch")

def restore_set(out, dest, index):
    for name,info in index.items():
        need((name=="source" and info["bundle"]=="source.bundle") or
             (DIGEST.fullmatch(name) and info["bundle"]=="dependency-"+name+".bundle"),"bad object inventory")
    need("source" in index and dest.parent.is_dir() and shutil.disk_usage(dest.parent).free >
         sum((out/info["bundle"]).stat().st_size for info in index.values()) + (256<<20),
         "insufficient disk reserve for second independent clone")
    dest.mkdir(mode=0o700,exist_ok=False)
    for name,info in index.items():
        restore(out/info["bundle"],info["state"],dest/(name+".git"))
    # Rebuild a human-usable release tree, not just Git. Numeric directories
    # protect against tag/asset path collisions. No hardlinks to the only backup.
    meta=json.loads((out/"metadata.json").read_bytes())
    report=[]
    for rel in meta["releases"]:
        need(type(rel["id"]) is int and rel["id"]>0,"invalid archived release id")
        tag="refs/tags/"+rel["tag_name"];need(tag in index["source"]["state"]["refs"],"orphan release tag")
        need(git("rev-parse",tag+"^{commit}",cwd=dest/"source.git").decode().strip()==rel["peeled_commit"],"restored release commit disagrees")
        box=dest/"releases"/str(rel["id"]);box.mkdir(parents=True,exist_ok=False)
        if "body" in rel:
            (box/"notes.md").write_text(rel["body"],encoding="utf-8")
            need(hashfile(box/"notes.md")==rel["body_sha256"],"release notes changed")
        save(box/"release.json",rel)
        missing=[]
        for asset in rel["assets"]:
            need(type(asset["id"]) is int and asset["id"]>0,"invalid archived asset id")
            source=out/"release-assets"/str(asset["id"])
            if not source.exists():missing.append(asset["id"]);continue
            base=asset["name"];need(public_name(base) and source.stat().st_size==asset["size"],"invalid archived asset")
            h=hashfile(source);need(not asset.get("digest") or asset["digest"]=="sha256:"+h,"restored asset disagrees")
            local_copy(source,box/"assets"/base,h)
        report.append({"release_id":rel["id"],"peeled_commit":rel["peeled_commit"],"uncaptured_assets":missing})
    for part in ("ci-evidence","lfs"):
        for item in sorted((out/part).glob("*")):
            local_copy(item,dest/part/item.name,hashfile(item))
    external=json.loads((out/"dependency-pins.json").read_bytes())
    missing_pins=[]
    for url,oids in external["dependencies"].items():
        ident=hashlib.sha256(url.encode()).hexdigest();dep=dest/(ident+".git")
        if ident not in index:missing_pins.append(ident);continue
        for oid in oids:
            need(OID.fullmatch(oid) and git("rev-parse","refs/heads/pin-"+oid+"^{commit}",cwd=dep).decode().strip()==oid,
                 "restored dependency pin differs")
    missing_lfs=[]
    for oid,size in external["lfs"].items():
        need(DIGEST.fullmatch(oid),"invalid LFS object id")
        lf=dest/"lfs"/oid
        if not lf.exists():missing_lfs.append(oid);continue
        need(lf.stat().st_size==size and hashfile(lf)==oid,"restored LFS content differs")
    save(dest/"rehearsal.json",{"releases":report,"uncaptured_dependency_ids":missing_pins,"uncaptured_lfs":missing_lfs,
                                "remote_writes":False,"metadata_reference":"source snapshot metadata.json"})


def tree_files(out):
    files={}
    for p in sorted(out.rglob("*")):
        need(not p.is_symlink() and (p.is_dir() or p.is_file()),"non-regular snapshot member")
        if p.is_file() and p!=out/"MANIFEST.json":files[p.relative_to(out).as_posix()]= {"sha256":hashfile(p),"bytes":p.stat().st_size}
    return files

def verify_saved(out,expected,restore_to=None):
    out=out.resolve();manifest=out/"MANIFEST.json"
    need(not manifest.is_symlink() and DIGEST.fullmatch(expected) and hashfile(manifest)==expected,"untrusted manifest digest")
    m=json.loads(manifest.read_bytes());need(m["repo"]==REPO and m["files"]==tree_files(out),"missing/changed/unlisted snapshot files")
    idx=json.loads((out/"git-restore-index.json").read_bytes())
    if restore_to is not None:
        restore_set(out,restore_to,idx)
    else:
        with tempfile.TemporaryDirectory() as t:restore_set(out,Path(t)/"restore",idx)
    return m["disposition"]

def snapshot(api,plan,out,remote,work,cache=None,minimum_free=True):
    need(plan["repository"]==REPO and plan["public_history_and_contributor_metadata_reviewed"] is True and not plan.get("allow_private",False),"no reviewed public repository approval")
    gaps=set()
    preflight(api,plan)
    meta,sha=gather(api,plan["text_approvals"],plan["p9"]["run"],gaps.add)
    need(meta["repository"]["id"]==plan["repository_id"],"repository ID changed")
    prove_p9(meta,plan,sha)
    if minimum_free:
        disk=shutil.disk_usage(out)
        need(meta["repository"].get("size",0)>0 and disk.free>=max(4<<30,meta["repository"]["size"]*1024*5),"insufficient disk reserve")
    if meta["forks"] or meta["repository"].get("forks_count"):gaps.add("child-forks-or-fork-count:check-eligibility")
    if meta["repository"].get("size",0)>=976563:gaps.add("GitHub-self-service-size-threshold:check-eligibility")
    if meta["repository"].get("has_wiki"):
        # The repository setting alone cannot distinguish an empty wiki from a wiki with content.
        if not plan.get("public_wiki_verified_empty",False):gaps.add("wiki-enabled:separate-public-wiki-backup-or-confirm-empty")
    if meta["repository"].get("has_pages"):gaps.add("pages-enabled:hosting-configuration-not-restored")
    state,restored=snapshot_main(remote,work,out,plan["approved_refs_sha256"],
                                 lambda repo:audit_source_names(repo,plan.get("reviewed_public_fixture_blobs",[])))
    need(state["default"]=="refs/heads/"+meta["repository"]["default_branch"],"default branch differs")
    prove_p9(meta,plan,sha,restored)
    for r in meta["releases"]:
        tag=r["tag_name"];need(isinstance(tag,str) and "refs/tags/"+tag in state["refs"],"release tag is unavailable")
        r["peeled_commit"]=git("rev-parse","refs/tags/"+tag+"^{commit}",cwd=restored).decode().strip()
    idx={"source":{"bundle":"source.bundle","state":state}}
    budget=[int(plan.get("download_budget_bytes",2<<30))];need(0<budget[0]<=16<<30,"invalid download budget")
    metadata_only=[]
    run_assets(api,meta,plan,out,cache,gaps.add,budget,metadata_only)
    todo,unknown=deps_at_all_trees(restored);gaps.update(unknown)
    lfs=lfs_pointers(restored);seen={};(out/"lfs").mkdir()
    while todo:
        url,pinned=todo.popitem()
        if set(pinned)<=seen.get(url,set()):continue
        seen.setdefault(url,set()).update(pinned)
        need(len(seen)<=100 and len(seen[url])<=1000,"dependency budget exceeded")
        # If a nested package later adds pins to the same dependency we must
        # rebuild its local-only archive, never just count the first visit.
        key=hashlib.sha256(url.encode()).hexdigest()
        approved=plan["dependencies"].get(url,{})
        if cache is None or not set(seen[url])<=set(approved.get("reviewed_pins",[])):
            gaps.add("missing-reviewed-public-dependency:"+url);continue
        path=cache/("dependency-"+key+".git")
        if not path.is_dir():gaps.add("missing-public-dependency-cache:"+url);continue
        with tempfile.TemporaryDirectory(dir=work) as t:
            tmp=Path(t);name="dependency-"+key+".bundle"
            exp,redo=pin_bundle(path,sorted(seen[url]),tmp/name,tmp,lambda repo:audit_source_names(repo,approved.get("reviewed_public_fixture_blobs",[])))
            (tmp/name).replace(out/name);idx[key]={"bundle":name,"state":exp}
            extra,u=deps_at_all_trees(redo,seen[url]);gaps.update(u);lfs.update(lfs_pointers(redo))
            for dep,pins in extra.items():todo[dep]=sorted(set(todo.get(dep,[]))|set(pins))
    for oid,size in lfs.items():
        path=cache/("lfs-"+oid) if cache else None
        if path is None or not path.is_file() or oid not in plan.get("reviewed_lfs",[]):
            gaps.add("missing-reviewed-lfs:"+oid);continue
        putdata(stream_local(path),out/"lfs"/oid,oid,size,budget)
    # Stop if the repo was replaced/renamed, new activity started, a release/tag
    # changed, or metadata changed while we copied. Never call this atomic.
    final,sha2=gather(api,plan["text_approvals"],plan["p9"]["run"],gaps.add)
    for r in final["releases"]:
        r["peeled_commit"]=git("rev-parse","refs/tags/"+r["tag_name"]+"^{commit}",cwd=restored).decode().strip()
    need(sha2==sha and checksum(meta)==checksum(final) and state==advertised(remote),"public state changed; snapshot is not quiescent")
    save(out/"metadata.json",meta);save(out/"git-restore-index.json",idx)
    save(out/"dependency-pins.json",{"dependencies":{u:sorted(v) for u,v in seen.items()},"lfs":lfs})
    status="BLOCKED_KNOWN_GAPS" if gaps else "RESTORE_REHEARSED_MANUAL_DECISION_REQUIRED"
    save(out/"limitations.json",{"disposition":status,"gaps":sorted(gaps),"explicit_noncritical_inventory_only":metadata_only,"detach_authorized":False,"remote_writes":False,
        "not_restorable_exactly":["GitHub database IDs, release/asset URLs, stars/watchers and fork graph","issue/PR authorship, timestamps, comments/reviews, merges and checks","workflow/check IDs, logs, caches, expired or hidden artifacts","unadvertised Git refs, unreachable objects and unpublished work","private policies/integrations, secrets, deployment state, LFS locks; signed release/upload identities"],
        "scope":"All advertised Git refs/default and public uploaded release assets, not a guarantee of service-level rollback. No real secrets or private APIs are requested. Unreviewed public text is omitted, never silently treated as copied."})
    save(out/"MANIFEST.json",{"schema":1,"repo":REPO,"disposition":status,"files":tree_files(out)})
    sha_manifest=hashfile(out/"MANIFEST.json")
    with tempfile.TemporaryDirectory(dir=work) as t:verify_saved(out,sha_manifest,Path(t)/"recreated")
    return status,sha_manifest

def main():
    p=argparse.ArgumentParser(description=__doc__);sub=p.add_subparsers(dest="cmd",required=True)
    v=sub.add_parser("verify");v.add_argument("snapshot",type=Path);v.add_argument("--expected-manifest",required=True);v.add_argument("--restore-to",type=Path)
    q=sub.add_parser("capture");q.add_argument("--plan",type=Path,required=True);q.add_argument("--output",type=Path,required=True);q.add_argument("--cache",type=Path);q.add_argument("--approved-after-p9-and-quiescence",action="store_true")
    q=sub.add_parser("inventory");q.add_argument("--p9-run",type=int,required=True);q.add_argument("--p9-sha",required=True);q.add_argument("--p9-ipa-sha256",required=True);q.add_argument("--output",type=Path,required=True);q.add_argument("--approved-after-p9-and-quiescence",action="store_true")
    for name in ("capture","inventory"):sub.choices[name].add_argument("--public-rate-wait-seconds",type=int,default=0)
    a=p.parse_args();os.umask(0o077)
    if a.cmd=="verify":
        status=verify_saved(a.snapshot,a.expected_manifest,a.restore_to);print(status)
        if status.startswith("BLOCKED"):raise SystemExit(2)
        return
    need(a.approved_after_p9_and_quiescence,"no authorization for real read-only operation")
    out=private_dir(a.output);api=PublicAPI(a.public_rate_wait_seconds)
    try:
        if a.cmd=="inventory":
            linked={"p9":{"run":a.p9_run,"sha":a.p9_sha,"ipa_sha256":a.p9_ipa_sha256,"tag":"feather-unsigned-"+a.p9_sha[:12],"version":P9_VERSION}}
            preflight(api,linked)
            gaps=set();meta,sha=gather(api,{},a.p9_run,gaps.add);need(sha==a.p9_sha,"P9 changed during inventory")
            tag="feather-unsigned-"+sha[:12];match=[x for x in meta["releases"] if x["tag_name"]==tag and x["prerelease"] and x["published_at"]]
            need(len(match)==1,"verified P9 prerelease is not public")
            refs=advertised();need("refs/tags/"+tag in refs["refs"],"missing P9 tag")
            save(out/"public-inventory.json",meta);save(out/"advertised-refs.json",refs)
            save(out/"review-required.json",{"repository":REPO,"repository_id":meta["repository"]["id"],"public_history_and_contributor_metadata_reviewed":False,"approved_refs_sha256":checksum(refs),"p9":linked["p9"],"text_approvals":{},"release_assets":{},"critical_evidence":{},"accepted_metadata_only":{},"dependencies":{},"reviewed_lfs":[],"reviewed_public_fixture_blobs":[]})
            print("INVENTORY ONLY: not a backup or permission to detach.");return
        plan=json.loads(a.plan.read_bytes())
        cache=None
        if a.cache is not None:
            need(a.cache.absolute()==a.cache.resolve() and a.cache.is_dir(),"approved private staging cache required");cache=a.cache.resolve()
        with tempfile.TemporaryDirectory(dir=out.parent,prefix=".feather-restore-work-") as t:
            status,digest=snapshot(api,plan,out,ORIGIN,Path(t),cache)
        print(status+"\nManifest SHA-256 (keep separately): "+digest)
        if status.startswith("BLOCKED"):raise SystemExit(2)
    except Exception:
        # Do not print API payloads, bearer URLs, local credentials, or unsafe text.
        save(out/"STOPPED.json",{"status":"STOPPED","manual_review_required":True,"do_not_detach":True})
        raise
if __name__=="__main__":
    try:main()
    except Exception as e:sys.exit("STOP: "+(str(e) if isinstance(e,GuardError) else type(e).__name__))
