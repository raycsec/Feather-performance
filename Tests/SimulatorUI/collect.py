"""Publish only four named simulator screenshots from a passing, non-skipped XCTest."""
import json, pathlib, shutil, subprocess, sys, tempfile
result, dest = map(pathlib.Path,sys.argv[1:])
summary = json.loads(subprocess.check_output(["xcrun","xcresulttool","get","test-results","summary","--path",result]))
if summary.get("passedTests") != 1 or summary.get("failedTests") != 0 or summary.get("skippedTests") != 0:
    raise SystemExit("Expected exactly one passing non-skipped XCTest, not just a successful invocation")
names = ["01-library","02-unprovisioned-import","03-export-session","04-task-history"]
with tempfile.TemporaryDirectory() as temp:
    tmp=pathlib.Path(temp)
    subprocess.run(["xcrun","xcresulttool","export","attachments","--path",result,"--output-path",tmp],check=True)
    manifests=json.loads((tmp/"manifest.json").read_bytes())
    rows=[a for t in manifests if "testRealLibraryDocumentExportAndHistory" in t.get("testIdentifier","")
          for a in t.get("attachments",[])]
    paths={}
    for name in names:
        matches=[a for a in rows if name in a.get("suggestedHumanReadableName","")]
        if len(matches)!=1:raise SystemExit("Missing or duplicate screenshot "+name)
        fname=matches[0]["exportedFileName"]
        if pathlib.Path(fname).name!=fname:raise SystemExit("unexpected attachment path")
        path=tmp/fname
        with path.open("rb") as f:
            if f.read(8)!=b"\x89PNG\r\n\x1a\n":raise SystemExit("Not a PNG: "+name)
        paths[name]=path
    dest.mkdir(exist_ok=False)
    for name,path in paths.items():shutil.copyfile(path,dest/(name+".png"))
print("Exactly one UI test passed and four named simulator screenshots matched.")
