#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p target/workspace-frames
for lang in zh en; do
    python3 scripts/workspace-demo.py "$lang"
    xcrun swiftc -D DESKTOP -Xlinker -needed_framework -Xlinker AVKit -parse-as-library -O \
        target/workspace-demo/"$lang"/{DesktopModel,WorkspaceView,PhoneBrowser,FileTable,DemoData}.swift \
        scripts/USBCat.swift src/main/swift/{USBWatch,SizeIndex,ImportedPreviews,PhoneStream,TransferBatch,PhotoSetup,SidebarCat,AppHelp,HelpPlayer,ScreenMoorMark}.swift \
        scripts/WorkspaceCapture.swift -o target/workspace-demo/"$lang"/capture
    target/workspace-demo/"$lang"/capture "$lang" -interfaceLanguage "$lang"
done
