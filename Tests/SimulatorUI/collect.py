"""Publish only four named simulator screenshots from a passing, non-skipped XCTest."""
import json, pathlib, re, shutil, subprocess, sys, tempfile
result, dest = map(pathlib.Path,sys.argv[1:])
summary = json.loads(subprocess.check_output(["xcrun","xcresulttool","get","test-results","summary","--path",result]))
if summary.get("passedTests") != 2 or summary.get("failedTests") != 0 or summary.get("skippedTests") != 0:
    raise SystemExit("Expected exactly two passing non-skipped XCUITests, not just a successful invocation")
# Summary counts alone could certify two unrelated tests. Check the actual
# merged test-node results, requiring each selected method exactly once.
tree=json.loads(subprocess.check_output(["xcrun","xcresulttool","get","test-results","tests","--path",result]))
expected={"testRealLibraryDocumentExportAndHistory","testFrozenDevicePackageInChinese"}
def cases(nodes):
    for node in nodes:
        if node.get("nodeType")=="Test Case":
            if str(node.get("result","")).lower()!="passed":raise SystemExit("Unsuccessful test in result")
            ident=node.get("nodeIdentifier","") or node.get("name","")
            m=re.search(r"(?:^|[/ .])(test[A-Za-z0-9_]+)(?:\(\))?$",ident)
            if not m:raise SystemExit("Unknown case identifier")
            yield m.group(1)
        else: yield from cases(node.get("children",[]))
actual=list(cases(tree.get("testNodes",[])))
if len(actual)!=2 or set(actual)!=expected:raise SystemExit("Unexpected XCTest methods: "+repr(actual))
names = ["01-library","02-unprovisioned-import","03-export-session","04-task-history"]
with tempfile.TemporaryDirectory() as temp:
    tmp=pathlib.Path(temp)
    subprocess.run(["xcrun","xcresulttool","export","attachments","--path",result,"--output-path",tmp],check=True)
    manifests=json.loads((tmp/"manifest.json").read_bytes())
    rows=[a for t in manifests if "testRealLibraryDocumentExportAndHistory" in t.get("testIdentifier","")
          for a in t.get("attachments",[])]
    paths={}
    for name in names:
        matches=[a for a in rows if re.search(r"(?:^|[^A-Za-z0-9-])"+re.escape(name)+r"(?=$|[^A-Za-z0-9-])", a.get("suggestedHumanReadableName",""))]
        if len(matches)!=1:raise SystemExit("Missing or duplicate screenshot "+name)
        fname=matches[0]["exportedFileName"]
        if pathlib.Path(fname).name!=fname:raise SystemExit("unexpected attachment path")
        path=tmp/fname
        if path.is_symlink() or not path.is_file() or not 8 < path.stat().st_size <= 16<<20:raise SystemExit("Unexpected screenshot size or type")
        with path.open("rb") as f:
            if f.read(8)!=b"\x89PNG\r\n\x1a\n":raise SystemExit("Not a PNG: "+name)
        paths[name]=path
    dest.mkdir(exist_ok=False)
    for name,path in paths.items():shutil.copyfile(path,dest/(name+".png"))
print("Both named UI tests passed and four named simulator screenshots matched.")
