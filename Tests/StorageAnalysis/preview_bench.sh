#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
src=Feather/Backend/Storage/PreviewCache
cc -O2 -Wall -Wextra -Werror -c "$src/FeatherPreviewFiles.c" -o "$tmp/cache.o"
extra=()
if [[ "$(uname -s)" == Linux ]]; then extra+=(-lcrypto); fi
swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$tmp/modules" \
  -import-objc-header "$src/FeatherPreviewFiles.h" "$src/PublicPreviewCache.swift" \
  Tests/StorageAnalysis/PreviewBench.swift "$tmp/cache.o" ${extra[@]+"${extra[@]}"} -o "$tmp/bench"
python3 -B - "$tmp" <<'PY'
from pathlib import Path
import json,platform,runpy,sys,subprocess
p=Path(sys.argv[1]); png=runpy.run_path('Tests/StorageAnalysis/export_bench.py')['png']; rows=[]
for n in range(3):
    trial=p/str(n); source=trial/'source'; source.mkdir(parents=True)
    for i in range(12): (source/f'tile-{i}.png').write_bytes(png(42+i))
    rows.append(json.loads(subprocess.check_output([p/'bench',trial],text=True)))
print(json.dumps(dict(platform=platform.platform(),repetitions=rows),indent=2))
PY
