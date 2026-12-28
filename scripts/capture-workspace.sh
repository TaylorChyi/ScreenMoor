#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/workspace-sources.sh
mkdir -p target/workspace-frames
for lang in zh en; do
    python3 scripts/workspace-demo.py "$lang"
    xcrun swiftc -D DESKTOP -Xlinker -needed_framework -Xlinker AVKit -parse-as-library -whole-module-optimization -Onone \
        target/workspace-demo/"$lang"/{DesktopModel,WorkspaceView,PhoneBrowser,FileTable,DemoData}.swift \
        "${workspace_support[@]}" \
        scripts/WorkspaceCapture.swift -o target/workspace-demo/"$lang"/capture
    target/workspace-demo/"$lang"/capture "$lang" -interfaceLanguage "$lang"
done
