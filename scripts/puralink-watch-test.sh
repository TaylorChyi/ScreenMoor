#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p target
python3 -B scripts/test-usb-watch.py --buffer
/usr/bin/xcrun swiftc -parse-as-library -O src/main/swift/USBWatch.swift -o target/USBWatch-test
/usr/bin/xcrun swiftc -parse-as-library -D DESKTOP -typecheck src/main/swift/USBWatch.swift
[[ "$(target/USBWatch-test --probe "$HOME/Applications/ScreenMoor.app" \
  "$PWD/src/main/resources/hdc/mac-arm64/hdc")" =~ ^[0-9]+$ ]]
echo 'ScreenMoor native USB watcher check: PASS'
