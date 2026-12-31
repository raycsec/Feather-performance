"""Bare Git only. No checkout, recursive fetch, hooks or remote writes."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

REPO = "raycsec/Feather-performance"
ORIGIN = "https://github.com/" + REPO + ".git"
OID = re.compile(r"[0-9a-f]{40}")
DIGEST = re.compile(r"[0-9a-f]{64}")
REMOTE = re.compile(r"https://github\.com/[\w.-]+/[\w.-]+(?:\.git)?/?", re.ASCII)

class GuardError(ValueError):
    """Only fixed project-owned reasons, never raw provider payloads."""

def need(x, msg):
    if not x: raise GuardError(msg)

def canon(x):
    return json.dumps(x, sort_keys=True, separators=(",",":"), ensure_ascii=True).encode()

def checksum(x):
    return hashlib.sha256(canon(x)).hexdigest()

def git(*args, cwd=None, network=False, data=None):
    # Never read user's Git/credential config, hooks, environment tokens or keychain.
    env = {"PATH":os.defpath, "LANG":"C", "LC_ALL":"C", "HOME":"/nonexistent",
           "GIT_CONFIG_NOSYSTEM":"1", "GIT_CONFIG_GLOBAL":os.devnull, "GIT_TERMINAL_PROMPT":"0",
           "GIT_ALLOW_PROTOCOL":"https" if network else "file", "GIT_NO_REPLACE_OBJECTS":"1"}
    cmd = ["git", "-c","credential.helper=", "-c","core.hooksPath="+os.devnull,
           "-c","http.followRedirects=false", "-c","protocol.ext.allow=never",
           "-c","gc.auto=0"]+[str(a) for a in args]
    r=subprocess.run(cmd,cwd=cwd,input=data,stdout=subprocess.PIPE,stderr=subprocess.PIPE,env=env,timeout=1800)
    if r.returncode: raise ValueError("Git command failed: "+str(args[0])+" (diagnostics withheld)")
    return r.stdout

def advertised(remote=ORIGIN):
    remote=str(remote)
    online=remote==ORIGIN
    need(online or Path(remote).is_absolute() and Path(remote).is_dir(), "unsupported mirror input")
    raw=git("ls-remote","--symref","--",remote,network=online)
    refs={}; head=None; head_oid=None
    for line in raw.decode().splitlines():
        value,name=line.split("\t",1)
        if name=="HEAD":
            if value.startswith("ref: "):head=value[5:]
            else:head_oid=value
        elif not name.endswith("^{}"):
            need(name.startswith("refs/") and OID.fullmatch(value) and name not in refs,"invalid refs")
            refs[name]=value
    need(head and head.startswith("refs/heads/") and refs.get(head)==head_oid and head_oid, "detached or unknown default branch")
    return {"default":head,"refs":refs}

def state(repo):
    raw=git("for-each-ref","--format=%(refname)%09%(objectname)",cwd=repo)
    return {"default":git("symbolic-ref","HEAD",cwd=repo).decode().strip(),
            "refs":dict(line.split("\t") for line in raw.decode().splitlines())}

def bundle(repo, out):
    need(git("rev-parse","--is-shallow-repository",cwd=repo).strip()==b"false","shallow history")
    git("fsck","--full","--no-dangling",cwd=repo)
    original=state(repo)
    need(original["refs"] and out.is_absolute() and not out.exists(),"invalid bundle destination")
    git("bundle","create",out,"--all",cwd=repo)
    return original

def restore(archive, expected, target):
    need(not target.exists(),"restore target must be fresh")
    with tempfile.TemporaryDirectory(dir=target.parent) as separate:
        empty=Path(separate)/"empty.git";git("init","--bare","--quiet",empty)
        git("bundle","verify",archive,cwd=empty)  # no prerequisite objects
    git("clone","--mirror","--quiet","--",archive,target)
    git("symbolic-ref","HEAD",expected["default"],cwd=target)
    need(state(target)==expected,"restored refs differ")
    git("fsck","--full","--no-dangling",cwd=target)
    return target

def snapshot_main(remote, work, output, approved_ref_sha, audit):
    initial=advertised(remote)
    need(checksum(initial)==approved_ref_sha,"remote refs/default differ from reviewed state")
    bare=work/"source.git"
    git("clone","--bare","--mirror","--no-hardlinks","--quiet","--",remote,bare,network=str(remote)==ORIGIN)
    need(state(bare)==initial==advertised(remote),"advertised refs changed during clone")
    for oid in set(initial["refs"].values()):
        need(git("cat-file","-t",oid+"^{}",cwd=bare).strip()==b"commit","public ref does not peel to a reviewed commit; stop for special object review")
    audit(bare)  # inspect path/object provenance before retaining a durable archive
    expected=bundle(bare,output/"source.bundle")
    proof=restore(output/"source.bundle",expected,work/"restored.git")
    return expected,proof

def plain_url(u):
    if not isinstance(u,str) or not REMOTE.fullmatch(u):return None
    return u.rstrip("/").removesuffix(".git").lower()

def audit_source_names(repo, reviewed_fixtures):
    """Only names and object IDs; never open a credential-shaped blob to identify its owner."""
    need(isinstance(reviewed_fixtures,list) and all(OID.fullmatch(s) for s in reviewed_fixtures),"invalid reviewed synthetic/public blob allowlist")
    allowed=set(reviewed_fixtures)
    trees=set(git("log","--all","--format=%T",cwd=repo).splitlines())
    need(len(trees)<=30000,"source review budget")
    for tree in sorted(trees):
        for row in git("ls-tree","-rz",tree.decode(),cwd=repo).split(b"\0"):
            if not row: continue
            meta,path=row.split(b"\t",1);_,kind,oid=meta.split()
            leaf=path.lower().split(b"/")[-1]
            risky=(leaf.endswith((b".p12",b".pfx",b".mobileprovision",b".provisionprofile",b".key",b".pem")) or
                   leaf in (b"id_rsa",b"id_ed25519",b".netrc",b".env",b".git-credentials") or
                   b"/.aws/" in b"/"+path.lower())
            if risky and kind==b"blob":need(oid.decode() in allowed,"unreviewed credential-shaped source path: stop; no file content inspected")

def deps_at_all_trees(repo, pins=()):
    """Resolve pins from each distinct committed tree. Source/notice files stay byte-for-byte in Git."""
    trees=({git("rev-parse",o+"^{tree}",cwd=repo).strip() for o in pins} if pins else
           set(git("log","--all","--format=%T",cwd=repo).splitlines()))
    need(len(trees)<=30000,"review tree scan budget")
    pins={}; locks={}; skipped=set()
    def add(url,oid):
        u=plain_url(url)
        if not u or not OID.fullmatch(oid):skipped.add("unrecognized-dependency-locator-or-unpinned");return
        pins.setdefault(u,set()).add(oid)
    # 'ls-tree -r' and reading the Git objects do not execute any supplied sources.
    configs={}; parsed_locks=set()
    for tree in sorted(trees):
        tree=tree.decode("ascii")
        rows=[row.split(b"\t",1) for row in git("ls-tree","-rz",tree,cwd=repo).split(b"\0") if row]
        cfg=next((meta.split()[2] for meta,path in rows if path==b".gitmodules"),None)
        if cfg not in configs:
            mapping={}
            if cfg:
                # --no-includes: no outside files or commands from a tracked config.
                raw=git("config","--no-includes","--null","--blob",cfg.decode(),"--list",cwd=repo)
                parts={}
                for row in raw.split(b"\0"):
                    k,sep,v=row.partition(b"\n")
                    if not sep:continue
                    m=re.fullmatch(rb"submodule\.(.+)\.(path|url)",k)
                    if m:parts.setdefault(m[1],{})[m[2]]=v
                for p in parts.values():
                    if b"path" in p and b"url" in p:
                        need(p[b"path"] not in mapping,"ambiguous dependency path")
                        mapping[p[b"path"]]=p[b"url"].decode("utf-8")
            configs[cfg]=mapping
        for meta,path in rows:
            mode,kind,oid=meta.decode().split()
            if mode=="160000":add(configs[cfg].get(path),oid)
            elif path.split(b"/")[-1]==b"Package.resolved" and oid not in parsed_locks:
                parsed_locks.add(oid)
                if int(git("cat-file","-s",oid,cwd=repo))>2<<20:skipped.add("oversized-lockfile"); continue
                try:
                    x=json.loads(git("cat-file","blob",oid,cwd=repo))
                    rs=x.get("pins", x.get("object",{}).get("pins"))
                    if not isinstance(rs,list):raise ValueError()
                    for dep in rs:add(dep.get("location",dep.get("repositoryURL")),str(dep["state"]["revision"]))
                except (ValueError,KeyError,TypeError,AttributeError): skipped.add("unparsed-lockfile")
    return {u:sorted(o) for u,o in sorted(pins.items())},sorted(skipped)

def lfs_pointers(repo):
    raw=git("cat-file","--batch-all-objects","--batch-check=%(objectname) %(objecttype) %(objectsize)",cwd=repo)
    small=[(oid,size) for oid,kind,n in (line.split() for line in raw.splitlines())
           if kind==b"blob" and 64<=(size:=int(n))<=1024]
    need(sum(size+100 for _,size in small)<=128<<20,"review small-blob scan budget")
    if not small:return {}
    out=git("cat-file","--batch",cwd=repo,data=b"".join(oid+b"\n" for oid,_ in small))
    found={};k=0
    for oid,size in small:
        end=out.index(b"\n",k);require_header=oid+b" blob "+str(size).encode()
        need(out[k:end]==require_header,"unavailable Git blob")
        v=out[end+1:end+1+size];k=end+size+2
        if v.startswith(b"version https://git-lfs.github.com/spec/"):
            m=re.search(rb"^oid sha256:([a-f0-9]{64})\nsize ([0-9]+)\n?\Z",v,re.M)
            need(m,"unsupported LFS pointer")
            key=m[1].decode();n=int(m[2])
            need(found.get(key,n)==n,"conflicting LFS sizes");found[key]=n
    return found

def pin_bundle(source, pins, dest, work, audit):
    # Only import the reviewed commit closures, not a developer cache's other refs or cached credentials.
    need(source.is_absolute() and source.is_dir() and not source.is_symlink(),"missing approved local dependency mirror")
    need(all(not (source/n).is_symlink() for n in ("config","HEAD","objects","refs")) and
         git("rev-parse","--is-bare-repository",cwd=source).strip()==b"true","dependency cache must be a reviewed bare mirror")
    repo=work/"pins.git";git("init","--bare","--quiet",repo)
    for oid in pins:need(OID.fullmatch(oid),"bad gitlink")
    git("fetch","--quiet","--no-tags","--no-write-fetch-head",source,
        *[o+":refs/heads/pin-"+o for o in pins],cwd=repo)
    for o in pins:need(git("cat-file","-t",o,cwd=repo).strip()==b"commit","dependency must pin a commit")
    git("symbolic-ref","HEAD","refs/heads/pin-"+pins[0],cwd=repo)
    audit(repo)
    exp=bundle(repo,dest)
    return exp,restore(dest,exp,work/"redo.git")
