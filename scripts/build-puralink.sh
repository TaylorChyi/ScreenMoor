#!/bin/bash
# Local macOS arm64 build for a personal workstation. Do not redistribute the Huawei binaries.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -sm)" != "Darwin arm64" ]]; then echo '需要 Apple Silicon Mac' >&2; exit 2; fi
: "${JAVA_HOME:?Set JAVA_HOME to a JDK 26 installation}"
export PATH="$JAVA_HOME/bin:$PATH"
# Keep a consistent local signing identity across updates when configured.
identity=-
config="$HOME/.puralink/signing-identity"
if [[ -f "$config" ]]; then
    identity="$(cat "$config")"
    [[ "$identity" =~ ^[[:xdigit:]]{40}$ ]] || { echo "Invalid signing identity in $config" >&2; exit 2; }
fi
dest="${1:-$PWD/target/pura-app}"
if [[ -e "$dest/ScreenMoor.app" ]]; then echo "已有 ScreenMoor.app，请指定新的输出目录" >&2; exit 2; fi
for input in hdc/mac-arm64/hdc hdc/mac-arm64/libusb_shared.dylib lib/hosScrcpy-1.0.20-beta.jar; do
    [[ -f "src/main/resources/$input" ]] || { echo "缺少本地依赖 $input，请参阅 AGENTS.md 的设备依赖清单" >&2; exit 2; }
done
mkdir -p "$dest"
libs="$PWD/target/pura-lib"
mvn -B -ntp compile dependency:copy-dependencies -DincludeScope=runtime -DoutputDirectory="$libs"
xcrun swiftc src/main/swift/ScreenMoorMark.swift scripts/screenmoor-icon.swift -o target/screenmoor-icon
target/screenmoor-icon target/ScreenMoor.iconset target/classes/brand
iconutil --convert icns target/ScreenMoor.iconset --output target/ScreenMoor.icns
# Leave other platform binaries and the upstream app launcher out of the image.
jar --create --file "$libs/puralink.jar" -C target/classes com -C target/classes css -C target/classes brand \
    -C target/classes i18n -C target/classes icon.png -C target/classes app.properties \
    -C target/classes pura-log.xml -C target/classes hdc/mac-arm64 -C target/classes lib \
    LICENSE THIRD-PARTY-NOTICES.md
jpackage --type app-image --name ScreenMoor --app-version 1.3.3 --dest "$dest" \
    --mac-package-identifier com.taylorchyi.puralink --icon "$PWD/target/ScreenMoor.icns" \
    --input "$libs" --main-jar puralink.jar --main-class com.uniscrcpy.pura.PuraLink \
    --java-options '-Xmx1G' --java-options '--enable-native-access=ALL-UNNAMED'
app="$dest/ScreenMoor.app"
mkdir -p "$app/Contents/Helpers"
# The Finder entry is native. Keep the bundled JVM behind a private pipe for the device SDK.
mv "$app/Contents/MacOS/ScreenMoor" "$app/Contents/MacOS/ScreenMoorCore"
mv "$app/Contents/app/ScreenMoor.cfg" "$app/Contents/app/ScreenMoorCore.cfg"
xcrun swiftc -O -D DESKTOP -Xlinker -needed_framework -Xlinker AVKit src/main/swift/{USBWatch,SizeIndex,ImportedPreviews,DesktopModel,PhoneBrowser,FileTable,ScreenMoorMark,WorkspaceView,ScreenMoor}.swift -o "$app/Contents/MacOS/ScreenMoor"
xcrun swiftc -parse-as-library -O src/main/swift/USBWatch.swift -o "$app/Contents/Helpers/USBWatch"
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink.watch "$app/Contents/Helpers/USBWatch"
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink.core "$app/Contents/MacOS/ScreenMoorCore"
xcrun swiftc -O -target arm64-apple-macosx27.0 src/main/swift/PuraPhotos.swift src/main/swift/SizeIndex.swift -o "$app/Contents/Helpers/PuraPhotos"
plutil -insert NSPhotoLibraryUsageDescription -string 'ScreenMoor 需要核对已有原件，避免重复导入，并将华为手机里的照片和视频添加到“华为手机”相簿。不会删除或更改已有照片。' "$app/Contents/Info.plist"
plutil -replace LSMinimumSystemVersion -string 27.0 "$app/Contents/Info.plist"
plutil -remove NSMicrophoneUsageDescription "$app/Contents/Info.plist" 2>/dev/null || true
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink.photos "$app/Contents/Helpers/PuraPhotos"
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink "$app"
codesign --verify --deep --strict "$app"
# Verify the renamed launcher and stdio protocol before touching the installed copy.
python3 scripts/check-puralink-mcp.py "$app/Contents/MacOS/ScreenMoor"
