"""Public GETs only; no token, GitHub CLI session, logged-in browser, or raw log access."""
import http.client
import json
import re
import time
from urllib.parse import urlsplit, quote, parse_qs, unquote
from history import REPO, need

class HTTPFailure(Exception):
    def __init__(self,status):super().__init__(f"public GET HTTP {status}");self.status=status

def approved_route(path, binary):
    target,_,q=path.partition("?")
    routes=(r"",r"/(?:releases|branches|forks|labels|milestones|issues|pulls|rulesets)",r"/(?:issues|pulls)/comments",
            r"/pulls/\d+/reviews",r"/branches/[^/?#]+/protection",r"/rulesets/\d+",r"/releases/\d+/assets",
            r"/actions/(?:runs|artifacts)",r"/actions/runs/\d+",r"/releases/tags/feather-unsigned-[0-9a-f]{12}",r"/actions/runs/\d+/attempts/\d+/jobs")
    if binary:routes=(r"/releases/assets/\d+",r"/actions/artifacts/\d+/zip")
    need(any(re.fullmatch(r,target) for r in routes) and ".." not in unquote(target).split("/") and "\\" not in unquote(target),
         "excluded API family or unapproved route")
    opts=parse_qs(q,keep_blank_values=True,strict_parsing=True)
    need(all(k in ("per_page","page","state","includes_parents") and len(v)==1 for k,v in opts.items()),"unapproved query")
    need(opts.get("per_page",["100"])==["100"] and opts.get("state",["all"])==["all"] and
         opts.get("includes_parents",["true"])==["true"] and re.fullmatch(r"[1-9][0-9]{0,3}",opts.get("page",["1"])[0]),"unapproved query value")

class PublicAPI:
    def __init__(self,wait_seconds=0):
        need(0<=wait_seconds<=86400,"invalid public API wait budget");self.remaining_wait=wait_seconds;self.calls=0
    def response(self,path,*,binary=False):
        self.calls+=1;need(self.calls<=5000,"public request budget reached")
        approved_route(path,binary)
        url="https://api.github.com/repos/"+REPO+path
        redirects=0
        while redirects<4:
            u=urlsplit(url)
            allowed=u.hostname=="api.github.com" if redirects==0 else u.hostname in ("release-assets.githubusercontent.com","objects.githubusercontent.com") or (u.hostname or "").endswith(".actions.githubusercontent.com")
            need(u.scheme=="https" and u.port in (None,443) and not u.username and not u.password and allowed,
                 "unapproved data origin; use independently verified local public asset")
            con=http.client.HTTPSConnection(u.hostname,timeout=90)
            con.request("GET",u.path+("?"+u.query if u.query else ""),headers={
                "Accept":"application/octet-stream" if binary else "application/vnd.github+json",
                "User-Agent":"Feather-public-backup-read-only","X-GitHub-Api-Version":"2022-11-28"})
            r=con.getresponse()
            if r.status==200:return con,r
            if binary and r.status in (301,302,303,307,308):
                url=r.getheader("Location","");con.close();redirects+=1;continue
            code=r.status
            retry,limit,reset=r.getheader("Retry-After"),r.getheader("X-RateLimit-Remaining"),r.getheader("X-RateLimit-Reset")
            con.close()
            if code in (403,429) and ((retry and retry.isdigit()) or (limit=="0" and reset and reset.isdigit())):
                delay=max(1,int(retry) if retry and retry.isdigit() else int(reset)+2-int(time.time()))
                need(0<delay<=self.remaining_wait, "public API rate-limit reached; no credential fallback")
                self.remaining_wait-=delay;time.sleep(delay);continue
            raise HTTPFailure(code)
        raise ValueError("too many asset redirects")
    def one(self,path):
        con,r=self.response(path)
        try:
            raw=r.read((12<<20)+1);need(len(raw)<=12<<20,"API response budget")
            return json.loads(raw)
        finally:con.close()
    def pages(self,path,wrapper=None):
        rows=[];expected=None
        for i in range(1,1001):
            v=self.one(path+("&" if "?" in path else "?")+f"per_page=100&page={i}")
            if wrapper:
                n=v["total_count"];need(isinstance(n,int) and n>=0 and (expected is None or expected==n),"collection changed");expected=n;v=v[wrapper]
            need(isinstance(v,list) and len(v)<=100,"invalid page");rows.extend(v)
            if len(v)<100:
                need(expected is None or len(rows)==expected,"paged item count mismatch")
                ids=[r["id"] for r in rows if "id" in r]
                need(len(set(ids))==len(ids),"duplicate object across pages")
                return rows
        raise ValueError("metadata page budget reached")
    def blob(self,path):
        con,r=self.response(path,binary=True)
        try:
            while data:=r.read(256<<10):yield data
        finally:con.close()

PRIVATE=re.compile(r"-----BEGIN (?:[^\n]{0,80}PRIVATE KEY|CERTIFICATE)-----|(?:gh[pousr]_|github_pat_)[a-zA-Z0-9_]{12,}|x-access-token:|https?://[^\s/@:]+:[^\s/@]+@|(?:X-Amz-Signature|sig)=[a-zA-Z0-9%]{16,}",re.I)
def safe_text(text):
    need(isinstance(text,str) and len(text)<=2<<20 and not PRIVATE.search(text),"potential sensitive content: stopped without echoing the value")
    return text
def pick(row,*keys):
    v={k:row[k] for k in keys if k in row}
    safe_text(json.dumps(v,ensure_ascii=True));return v

def gather(api, approved, critical_run, gap):
    """Narrow projection; no log bodies, commit emails, actor records, full diffs or unreviewed issue prose."""
    import hashlib
    def words(r,kind):
        out={}
        for field in ("title","body"):
            if not isinstance(v:=r.get(field),str):continue
            h=hashlib.sha256(v.encode()).hexdigest();out[field+"_sha256"]=h
            key=kind+":"+str(r["id"])+":"+field
            if not v or approved.get(key)==h:out[field]=safe_text(v)
            else:gap("unreviewed-public-text:"+key)
        return out
    meta=api.one("")
    need(meta.get("full_name")==REPO and meta.get("private") is False and meta.get("visibility")=="public" and meta.get("fork") is True,
         "not the expected public fork")
    repo=pick(meta,"id","full_name","visibility","fork","size","default_branch","created_at","archived","disabled","has_wiki","has_pages","forks_count","stargazers_count","subscribers_count")
    if meta.get("parent"):repo["parent"]=pick(meta["parent"],"id","full_name")
    runs=api.pages("/actions/runs","workflow_runs")
    need(runs and all(r["status"]=="completed" for r in runs),"non-terminal CI or absent run inventory")
    match=[r for r in runs if r["id"]==critical_run]
    need(len(match)==1,"P9 run is not in public inventory")
    jobs={}; selected_jobs=None
    for r in runs:
        attempt=r.get("run_attempt");need(isinstance(attempt,int) and 1<=attempt<=100,"unknown attempt count")
        for i in range(1,attempt+1):
            try: raw=api.pages(f'/actions/runs/{int(r["id"])}/attempts/{i}/jobs',"jobs")
            except HTTPFailure as error:
                if error.status not in (404,410):raise
                gap(f'unavailable-job-history:{r["id"]}:{i}');continue
            need(all(j["status"]=="completed" for j in raw),"non-terminal job")
            jobs[f'{r["id"]}:{i}']=[dict(pick(j,"id","name","status","conclusion","head_sha","started_at","completed_at"),
                steps=[pick(s,"number","name","status","conclusion","started_at","completed_at") for s in j.get("steps",[])]) for j in raw]
            if r["id"]==critical_run and i==attempt:selected_jobs=raw
    if not selected_jobs: raise ValueError("P9 device and portable gates not visible")
    releases=[]
    for r in api.pages("/releases"):
        need(r.get("draft") is False,"nonpublic release refused")
        record=pick(r,"id","tag_name","name","target_commitish","draft","prerelease","created_at","published_at")
        record.update(words(r,"release"))
        record["assets"]=[pick(a,"id","name","label","digest","state","size","content_type","created_at","updated_at")
                          for a in api.pages(f'/releases/{int(r["id"])}/assets')]
        releases.append(record)
    issue_rows=api.pages("/issues?state=all")
    issues=[dict(pick(v,"id","number","state","state_reason","created_at","updated_at","closed_at","locked","comments"),is_pr=bool(v.get("pull_request")),**words(v,"issue")) for v in issue_rows]
    for out,v in zip(issues,issue_rows):
        out["milestone_id"]=(v.get("milestone") or {}).get("id")
        out["label_ids"]=[item["id"] for item in v.get("labels",[]) if isinstance(item,dict) and "id" in item]
    labels=[pick(row,"id","name","color","default") for row in api.pages("/labels")]
    milestones=[dict(pick(row,"id","number","state","created_at","updated_at","closed_at","due_on"),**words(row,"milestone")) for row in api.pages("/milestones?state=all")]
    def comments(route,kind):
        return [dict(pick(v,"id","created_at","updated_at","submitted_at","state","commit_id","original_commit_id","in_reply_to_id"),
                     subject_number=int(str(v.get("issue_url",v.get("pull_request_url","0"))).split("/")[-1]),**words(v,kind)) for v in api.pages(route)]
    pulls=[]
    for v in api.pages("/pulls?state=all"):
        n=int(v["number"]);x=dict(pick(v,"id","number","state","draft","created_at","updated_at","closed_at","merged_at","merge_commit_sha"),
                                **words(v,"pull"),head=pick(v["head"],"sha","ref"),base=pick(v["base"],"sha","ref"))
        x["reviews"]=comments(f"/pulls/{n}/reviews","review");pulls.append(x)
    branches=[]
    for b in api.pages("/branches"):
        name=b["name"];x=pick(b,"name","protected");x["sha"]=b["commit"]["sha"]
        if x["protected"]:
            try:
                v=api.one("/branches/"+quote(name,safe="")+"/protection")
                x["protection"]=pick(v,"required_status_checks","enforce_admins","required_pull_request_reviews","required_signatures","allow_force_pushes","allow_deletions","required_linear_history","required_conversation_resolution")
                # Preserve policy flags but never export private actor/organization rosters.
                policy=x["protection"].get("required_pull_request_reviews") or {}
                omitted=bool(v.get("restrictions"))
                for k in ("dismissal_restrictions","bypass_pull_request_allowances"):
                    if policy.pop(k,None):omitted=True
                if omitted:gap("branch-actor-restrictions-not-exported:"+name)
            except HTTPFailure as e:
                if e.status not in (403,404):raise
                gap("protected-branch-policy-unavailable:"+name)
        branches.append(x)
    rules=[]
    try:
        for r in api.pages("/rulesets?includes_parents=true"):
            v=api.one("/rulesets/"+str(int(r["id"])))
            rules.append(pick(v,"id","name","source_type","target","enforcement","conditions","rules"))
            if "bypass_actors" not in v or v["bypass_actors"]:gap("hidden-or-omitted-ruleset-bypass:"+str(r["id"]))
    except HTTPFailure as e:
        if e.status not in (403,404):raise
        gap("ruleset-details-incomplete")
    arts=[]
    for a in api.pages("/actions/artifacts","artifacts"):
        x=pick(a,"id","name","size_in_bytes","digest","expired","created_at","expires_at")
        x["run"]=pick(a.get("workflow_run") or {},"id","head_sha"); arts.append(x)
    selected=match[0]
    need(selected["head_repository"]["full_name"]==REPO and selected["head_branch"]=="work/performance-background"
         and selected.get("path")==".github/workflows/feather-performance.yml","unverified P9 run source")
    for gate in ("ios","portable"):
        rows=[j for j in selected_jobs if j["name"]==gate]
        need(len(rows)==1 and rows[0]["conclusion"]=="success" and rows[0]["head_sha"]==selected["head_sha"],"P9 gate did not pass")
    forks=[pick(f,"id","created_at") for f in api.pages("/forks")]
    return {"repository":repo,"branches":branches,"rulesets":rules,"releases":releases,"issues":issues,"pulls":pulls,"labels":labels,"milestones":milestones,"comments":comments("/issues/comments","comment"),"review_comments":comments("/pulls/comments","review_comment"),"forks":forks,
            "runs":[pick(r,"id","run_number","run_attempt","event","head_branch","head_sha","path","name","status","conclusion","created_at","updated_at") for r in runs],"jobs":jobs,"artifacts":arts},selected["head_sha"]
