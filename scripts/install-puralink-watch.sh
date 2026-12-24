#!/bin/bash
set -euo pipefail
APP="$HOME/Applications/ScreenMoor.app"
SUPPORT="$HOME/Library/Application Support/PuraLink/watch"
PLIST="$HOME/Library/LaunchAgents/com.puralink.usb-watch.plist"
LABEL=com.puralink.usb-watch
case "${1:-}" in
  install)
    jar="$APP/Contents/Helpers/ScreenMoor Mirror.app/Contents/app/puralink.jar"
    if [[ ! -f "$jar" ]]; then jar="$APP/Contents/app/puralink.jar"; fi
    [[ -f "$jar" && -x "$APP/Contents/Helpers/USBWatch" && -f "$APP/Contents/Info.plist" ]] || { echo 'ScreenMoor.app 未安装在用户应用目录' >&2; exit 2; }
    mkdir -p "$SUPPORT" "$HOME/Library/LaunchAgents"
    cp "$(dirname "$0")/puralink-watch.sh" "$SUPPORT/puralink-watch.sh"
    chmod 700 "$SUPPORT/puralink-watch.sh"
    ditto "$APP/Contents/Helpers/USBWatch" "$SUPPORT/USBWatch"
    chmod 700 "$SUPPORT/USBWatch"
    /usr/bin/unzip -p "$jar" hdc/mac-arm64/hdc > "$SUPPORT/hdc"
    /usr/bin/unzip -p "$jar" hdc/mac-arm64/libusb_shared.dylib > "$SUPPORT/libusb_shared.dylib"
    chmod 700 "$SUPPORT/hdc"
    cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array><string>$SUPPORT/USBWatch</string><string>$APP</string><string>$SUPPORT/hdc</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>/dev/null</string>
<key>StandardErrorPath</key><string>/dev/null</string>
</dict></plist>
PLIST
    /bin/launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    /bin/launchctl bootstrap "gui/$(id -u)" "$PLIST"
    echo '已安装并启动 ScreenMoor USB 监视器'
    ;;
  uninstall)
    /bin/launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    rm -f "$PLIST" "$SUPPORT/puralink-watch.sh" "$SUPPORT/USBWatch" "$SUPPORT/hdc" "$SUPPORT/libusb_shared.dylib"
    rmdir "$SUPPORT" 2>/dev/null || true
    echo '已卸载 ScreenMoor USB 监视器'
    ;;
  status)
    /bin/launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1 && echo '已运行' || echo '未运行'
    ;;
  *) echo "用法: $0 install|uninstall|status" >&2; exit 2 ;;
esac
