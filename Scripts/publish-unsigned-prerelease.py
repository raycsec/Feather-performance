#!/usr/bin/env python3
"""Publish one verified same-run CI IPA. No user identity or signing operations."""
import hashlib
import http.client
import json
import os
import plistlib
import zipfile
from pathlib import Path
import re
import stat
import subprocess
import sys
from urllib.parse import urlencode

REPO = "raycsec/Feather-performance"
BRANCH = "work/performance-background"
WORKFLOW = ".github/workflows/feather-performance.yml"
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tests/Integration"))
from verify_ipa import verify  # noqa: E402

def require(value, why):
    if not value:
        raise ValueError(why)

def hfile(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

class APIError(Exception):
    def __init__(self, method, path, status):
        super().__init__(f"{method} {path}: HTTP {status}")
        self.status = status

class GitHub:
    """Only fixed GitHub API hosts; never forward a bearer token to redirects."""
    def __init__(self, token):
        self.token = token

    def call(self, method, route, payload=None, *, upload=False):
        require(route.startswith("/") and "\n" not in route, "invalid API route")
        host = "uploads.github.com" if upload else "api.github.com"
        url = "/repos/" + REPO + route
        headers = {"Accept": "application/vnd.github+json", "Authorization": "Bearer " + self.token,
                   "User-Agent": "Feather-verified-prerelease", "X-GitHub-Api-Version": "2022-11-28"}
        body = None
        file = None
        conn = http.client.HTTPSConnection(host, timeout=120)
        try:
            if upload:
                file = payload.open("rb")
                body = file
                headers.update({"Content-Type": "application/octet-stream",
                                "Content-Length": str(os.fstat(file.fileno()).st_size)})
            elif payload is not None:
                body = json.dumps(payload).encode()
                headers["Content-Type"] = "application/json"
            conn.request(method, url, body=body, headers=headers)
            response = conn.getresponse()
            if not 200 <= response.status < 300:
                raise APIError(method, route, response.status)
            data = response.read((4 << 20) + 1)
            require(len(data) <= 4 << 20, "oversized API response")
            return json.loads(data)
        finally:
            if file is not None:
                file.close()
            conn.close()

def optional(api, route):
    try:
        return api.call("GET", route)
    except APIError as exc:
        if exc.status == 404:
            return None
        raise

def tag_target(api, tag):
    ref = optional(api, "/git/ref/tags/" + tag)
    if ref is None:
        return None
    require(ref["ref"] == "refs/tags/" + tag, "incorrect tag ref")
    obj = ref["object"]
    for _ in range(8):
        oid = obj["sha"]
        require(isinstance(oid, str) and re.fullmatch("[0-9a-f]{40}", oid), "invalid Git object")
        if obj["type"] == "commit":
            return oid
        require(obj["type"] == "tag", "tag does not reference a commit")
        obj = api.call("GET", "/git/tags/" + oid)["object"]
    raise ValueError("tag chain too deep")

def check_event(env, event, sha, run):
    require(all((env.get("GITHUB_ACTIONS") == "true", env.get("GITHUB_REPOSITORY") == REPO,
                 env.get("GITHUB_EVENT_NAME") == "push", env.get("GITHUB_REF") == "refs/heads/" + BRANCH,
                 env.get("GITHUB_SHA") == sha, env.get("GITHUB_RUN_ID") == str(run))),
            "not the expected GitHub push")
    require(bool(re.fullmatch("[0-9a-f]{40}", sha)) and str(run).isdigit() and int(run) > 0, "invalid build identity")
    repo = event.get("repository", {})
    require(repo.get("full_name") == REPO and repo.get("visibility") == "public" and repo.get("private") is False
            and event.get("ref") == env["GITHUB_REF"] and event.get("deleted") is False
            and event.get("after") == sha and event.get("head_commit", {}).get("id") == sha
            and "[ci-ready]" in event["head_commit"].get("message", ""), "not an authorized build commit")

def check_run(api, sha, run):
    w = api.call("GET", f"/actions/runs/{run}")
    require(w["id"] == run and w["event"] == "push" and w["head_sha"] == sha and w["head_branch"] == BRANCH
            and w["head_repository"]["full_name"] == REPO and w["head_repository"]["private"] is False
            and w["repository"]["full_name"] == REPO and w["path"] == WORKFLOW,
            "run does not match authorized source/workflow")
    jobs = api.call("GET", f"/actions/runs/{run}/jobs?per_page=100")
    require(len(jobs["jobs"]) == jobs["total_count"], "incomplete jobs page")
    for name in ("portable", "ios"):
        found = [j for j in jobs["jobs"] if j["name"] == name]
        require(len(found) == 1 and found[0]["head_sha"] == sha and found[0]["status"] == "completed"
                and found[0]["conclusion"] == "success", f"{name} gate not verified")

def checked_inputs(source, out, sha):
    ipa = source / "Feather-unsigned.ipa"
    manifest = source / "Feather-unsigned.verification.json"
    checks = source / "Feather-unsigned.ipa.sha256"
    require(set(source.iterdir()) == {ipa, manifest, checks}, "unexpected input inventory")
    require(all(stat.S_ISREG(f.lstat().st_mode) for f in (ipa, manifest, checks)), "non-regular artifact")
    require(0 < ipa.stat().st_size <= 256 << 20 and manifest.stat().st_size < 1 << 20 and checks.stat().st_size < 300,
            "unexpected asset size")
    d = json.loads(manifest.read_bytes())
    h = hfile(ipa)
    require(re.fullmatch(re.escape(h) + r" [ *]Feather-unsigned\.ipa\n?", checks.read_text(encoding="ascii")),
            "producer checksum file disagrees")
    require(d.get("source_commit") == sha and d.get("sha256") == h and d.get("ipa_bytes") == ipa.stat().st_size
            and d.get("signed_entitlements_present") is False and d.get("apple_signature_display") == "not signed at all"
            and d.get("verified_resource_and_section_inventory") is True, "producer manifest disagrees")
    observed = verify(ipa, unsigned=True)
    require(observed["host"] == "com.raysec.feather" and observed["widget"] == "com.raysec.feather.activity"
            and all(d.get(key) == value for key, value in observed.items()), "unsigned product mismatch")
    name = f"Feather-{sha[:12]}-unsigned.ipa"
    out.mkdir(mode=0o700, exist_ok=False)
    sums = out / "SHA256SUMS"
    sums.write_bytes(f"{h}  {name}\n".encode("ascii"))
    return {name: ipa, "SHA256SUMS": sums}

def asset_values(files):
    return {name: (path.stat().st_size, "sha256:" + hfile(path)) for name, path in files.items()}

def verify_assets(api, rid, values):
    rows = api.call("GET", f"/releases/{rid}/assets?per_page=100")
    require(len(rows) == len(values) and {r["name"] for r in rows} == set(values), "unexpected release assets")
    for row in rows:
        require(row["state"] == "uploaded" and (row["size"], row.get("digest")) == values[row["name"]],
                "uploaded asset digest/size mismatch")

def release_shape(row, rid, tag, sha, draft):
    require(type(rid) is int and rid > 0 and row["id"] == rid and row["tag_name"] == tag
            and row["prerelease"] is True and row["draft"] is draft, "release metadata mismatch")
    # GitHub documents target_commitish as unused if the tag already exists. A
    # branch hint is not proof of (or a substitute for) the Git ref we verify.
    hint = row.get("target_commitish", "")
    if isinstance(hint, str) and re.fullmatch("[0-9a-f]{40}", hint):
        require(hint == sha, "contradictory release commit hint")

def publish(api, sha, run, files):
    tag = "feather-unsigned-" + sha[:12]
    vals = asset_values(files)
    ipa_name = next(n for n in files if n.endswith("-unsigned.ipa"))
    with zipfile.ZipFile(files[ipa_name]) as z:
        host = plistlib.loads(z.read("Payload/Feather.app/Info.plist"))
        widget = plistlib.loads(z.read("Payload/Feather.app/PlugIns/FeatherActivity.appex/Info.plist"))
    ver, build = host["CFBundleShortVersionString"], host["CFBundleVersion"]
    require(all(isinstance(v,str) and re.fullmatch(r"[0-9]{1,5}(?:\.[0-9]{1,5}){0,2}",v) for v in (ver,build))
            and (ver,build)==(widget["CFBundleShortVersionString"],widget["CFBundleVersion"]),
            "unrecognized or inconsistent host/widget version/build")
    existing = optional(api, "/releases/tags/" + tag)
    target = tag_target(api, tag)
    if existing is not None:
        require(target == sha, "existing release tag points elsewhere")
        release_shape(existing, existing["id"], tag, sha, False)
        verify_assets(api, existing["id"], vals)
        return tag, False
    require(target is None, "reserved/existing tag: inspect manually; no changes made")
    # Reserve the exact name/commit without ever moving a ref. A race fails closed.
    api.call("POST", "/git/refs", {"ref": "refs/tags/" + tag, "sha": sha})
    require(tag_target(api, tag) == sha, "tag reservation failed")
    name = next(n for n in files if n.endswith(".ipa"))
    notes = (f"Feather fork **{ver}** (build {build}), not an upstream stable release. Unsigned test IPA for `{sha}` ([build and test results]"
             f"(https://github.com/{REPO}/actions/runs/{run})).\n\n"
             f"* `{name}`: {vals[name][0]:,} bytes; SHA-256 `{vals[name][1][7:]}`. "
             "Verify with `shasum -a 256 -c SHA256SUMS`.\n"
             "* Required portable and iPhoneOS Release jobs passed. Separate simulator/UI jobs and "
             "physical-device signing, installation, lock-screen behavior or identity eligibility "
             "are not certified by this publication. This archive is **not signed for installation**.\n\n"
             "测试预发布：已核对未签名安装包、提交及 SHA-256；不代表独立模拟器或真机签安已通过。")
    changelog = ROOT / "Docs" / "releases" / (ver + ".md")
    if changelog.is_file() and not changelog.is_symlink():
        notes += (f"\n\n[Version changes and limits / 本版变更与限制]"
                  f"(https://github.com/{REPO}/blob/{sha}/Docs/releases/{ver}.md)")
    draft = api.call("POST", "/releases", {"tag_name": tag, "target_commitish": sha, "name": "Feather " + ver + " · build " + build + " · unsigned · " + sha[:12],
                     "body": notes, "draft": True, "prerelease": True, "make_latest": "false"})
    rid = draft["id"]
    release_shape(draft, rid, tag, sha, True)
    for name, path in files.items():
        api.call("POST", f"/releases/{rid}/assets?" + urlencode({"name": name}), path, upload=True)
    verify_assets(api, rid, vals)
    release_shape(api.call("GET", f"/releases/{rid}"), rid, tag, sha, True)
    require(tag_target(api, tag) == sha, "tag changed; not publishing")
    release_shape(api.call("PATCH", f"/releases/{rid}", {"draft": False, "prerelease": True, "make_latest": "false"}),
                  rid, tag, sha, False)
    require(tag_target(api, tag) == sha, "published tag changed")
    verify_assets(api, rid, vals)
    return tag, True

def main():
    env = os.environ
    sha, run = env["GITHUB_SHA"], int(env["GITHUB_RUN_ID"])
    check_event(env, json.loads(Path(env["GITHUB_EVENT_PATH"]).read_bytes()), sha, run)
    require(subprocess.check_output(["git","rev-parse","HEAD"],cwd=ROOT,text=True).strip()==sha, "wrong checkout")
    api = GitHub(env["GH_TOKEN"])
    check_run(api, sha, run)
    files = checked_inputs(Path(sys.argv[1]), Path(sys.argv[2]), sha)
    tag, created = publish(api, sha, run, files)
    print(("Published" if created else "Previously verified") + f" https://github.com/{REPO}/releases/tag/{tag}")

if __name__ == "__main__":
    main()
