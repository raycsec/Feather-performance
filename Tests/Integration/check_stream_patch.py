#!/usr/bin/env python3
"""Source-level adapter regression guard; never connects to a device, signs or installs anything."""
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
PIN = "837cf1e14d4875771dd5ee1b754a4c86215c5db3"
SUB = ROOT / "IDeviceKitten"
IMPL = "Sources/IDeviceSwift/InstallationProxy/InstallationProxy.swift"


def require(ok, why):
    if not ok:
        raise SystemExit(why)


def git(*args):
    return subprocess.check_output(["git", "-C", str(SUB), *args], text=True).strip()


def check():
    require(git("rev-parse", "HEAD") == PIN, "unexpected IDeviceKitten revision")
    old = git("show", PIN + ":" + IMPL)
    current = (SUB / IMPL).read_text()
    require(current.strip() != old.strip(), "pinned streaming patch not applied")
    compact = re.sub(r"\s+", "", re.sub(r"//[^\n]*", "", current))
    for whole in ("Data(contentsOf:", "NSData(contentsOf", "readDataToEndOfFile(", ".readToEnd("):
        require(whole not in compact, "whole-IPA read remains: " + whole)
    require("FileHandle(forReadingFrom:" in compact and ".read(upToCount:" in compact,
            "missing bounded file-handle reads")
    require("letcap=Int(min(1024*1024,totalSize-sent))" in compact and ".read(upToCount:cap)" in compact,
            "each read must be bounded by 1 MiB and remaining bytes")
    require("chunk.withUnsafeBytes{" in compact and "afc_file_write(remoteFile,base,chunk.count)" in compact
            and "sent+=Int64(chunk.count)" in compact, "missing scoped chunk write or actual byte accounting")
    require("defer{ifletremoveError=afc_remove_path(afcClient,remoteDir)" in compact,
            "expected deferred cleanup of the individual remote IPA")

    # The patch is for staging bytes, not pairing, connection establishment or the final install protocol.
    def pairing_body(source):
        start = "guard FileManager.default.fileExists(atPath: HeartbeatManager.pairingFile())"
        return source.split(start, 1)[1].split("let stagingDir =", 1)[0]

    require(pairing_body(current) == pairing_body(old), "unexpected modification to pairing or connection setup")
    install = "return installation_proxy_install_with_callback("
    original_callback = old.split(install, 1)[1].split(")", 1)[0]
    require(current.count(install) == 1 and current.split(install, 1)[1].split(")", 1)[0] == original_callback,
            "unexpected change to system install invocation")
    signer = (ROOT / "Feather/Utilities/Handlers/SigningHandler.swift").read_text()
    call = signer.split("let result = zsign_reviewed_resources_diagnostic(", 1)[1].split("sink.finish()", 1)[0]
    require(re.search(r",\s*\{\s*_ in\s*\}\s*\)", call), "missing non-nil callback for the pinned signer bridge")
    bridge = (ROOT / "Zsign/swift/zsign.mm").read_text().split("int zsign_reviewed_resources_diagnostic(", 1)[1].split("int checkCert(", 1)[0]
    require('@"", @"", @"", @"", false, false,' in bridge, "normal sign options changed")
    native = (ROOT / "Zsign/swift/zsign.mm").read_text().split("static int signBundle(", 1)[1].split("int zsign(", 1)[0]
    require(native.index("zsa.Init(") < native.index("zsa.MatchesReview(") < native.index("bundle.SignFolder("),
            "mandatory comparison must operate on the loaded signing asset, before app changes")
    print("PASS: pinned transfer and signer source contracts (not an installation or memory benchmark)")


if __name__ == "__main__":
    check()
