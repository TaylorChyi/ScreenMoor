#!/bin/bash
# Local macOS arm64 build for a personal workstation. Do not redistribute the Huawei binaries.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/workspace-sources.sh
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
mkdir -p target
build_root="$(mktemp -d "$PWD/target/package.XXXXXX")"
trap 'python3 scripts/stage-screenmoor-java.py --remove-stage "$build_root"' EXIT
python3 scripts/stage-screenmoor-java.py "$build_root"
libs="$build_root/target/libs"
(
    cd "$build_root"
    mvn -B -ntp compile dependency:copy-dependencies -DincludeScope=runtime -DoutputDirectory="$libs"
)
xcrun swiftc src/main/swift/ScreenMoorMark.swift scripts/screenmoor-icon.swift -o "$build_root/target/screenmoor-icon"
"$build_root/target/screenmoor-icon" "$build_root/target/ScreenMoor.iconset" "$build_root/target/classes/brand"
iconutil --convert icns "$build_root/target/ScreenMoor.iconset" --output "$build_root/target/ScreenMoor.icns"
# Maven sees only the reviewed Java files and selected macOS resources in this
# fresh stage. The archive audit also catches any accidental legacy classes.
(
    cd "$build_root"
    jar --create --file "$libs/puralink.jar" -C target/classes com -C target/classes css -C target/classes brand \
        -C target/classes i18n -C target/classes icon.png -C target/classes app.properties \
        -C target/classes pura-log.xml -C target/classes hdc/mac-arm64 -C target/classes lib \
        LICENSE THIRD-PARTY-NOTICES.md
)
python3 scripts/stage-screenmoor-java.py --audit-jar "$libs/puralink.jar"
version="$(/usr/bin/xmllint --xpath 'string(/*[local-name()="project"]/*[local-name()="version"])' "$build_root/pom.xml")"
jpackage --type app-image --name ScreenMoor --app-version "${version%%-*}" --dest "$dest" \
    --mac-package-identifier com.taylorchyi.puralink --icon "$build_root/target/ScreenMoor.icns" \
    --input "$libs" --main-jar puralink.jar --main-class com.uniscrcpy.pura.PuraLink \
    --java-options '-Xmx1G' --java-options '--enable-native-access=ALL-UNNAMED'
app="$dest/ScreenMoor.app"
plutil -replace CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Helpers"
# The AppKit helper owns the dark Dock icon. Java services run as private child processes.
mirror="$app/Contents/Helpers/ScreenMoor Mirror.app"
core="$mirror/Contents"
mkdir -p "$core"/{MacOS,Resources,Frameworks}
mv "$app/Contents/"{app,runtime} "$core/"
mv "$app/Contents/MacOS/ScreenMoor" "$core/MacOS/ScreenMoorCore"
mv "$core/app/ScreenMoor.cfg" "$core/app/ScreenMoorCore.cfg"
cp "$app/Contents/Info.plist" "$core/Info.plist"
plutil -replace CFBundleExecutable -string ScreenMoorMirror "$core/Info.plist"
plutil -replace CFBundleIdentifier -string com.taylorchyi.puralink.mirror "$core/Info.plist"
plutil -replace CFBundleName -string "ScreenMoor Mirror" "$core/Info.plist"
plutil -insert LSUIElement -bool true "$core/Info.plist"
"$build_root/target/screenmoor-icon" "$build_root/target/Mirror.iconset" "$build_root/target/classes/brand" --mirror
iconutil --convert icns "$build_root/target/Mirror.iconset" --output "$core/Resources/ScreenMoor.icns"
xcrun swiftc -O -emit-library src/main/swift/MirrorDock.swift -o "$core/Frameworks/libMirrorDock.dylib"
codesign --force --sign "$identity" "$core/Frameworks/libMirrorDock.dylib"
xcrun swiftc -O -emit-library "$mirror_video_source" -o "$core/Frameworks/libMirrorVideo.dylib"
codesign --force --sign "$identity" "$core/Frameworks/libMirrorVideo.dylib"
xcrun swiftc -swift-version 6 -O -whole-module-optimization -parse-as-library "${mirror_sources[@]}" -o "$core/MacOS/ScreenMoorMirror"
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink.core "$core/MacOS/ScreenMoorCore"
codesign --force --sign "$identity" "$mirror"
xcrun swiftc -O -D DESKTOP -Xlinker -needed_framework -Xlinker AVKit "${workspace_sources[@]}" -o "$app/Contents/MacOS/ScreenMoor"
xcrun swiftc -parse-as-library -O src/main/swift/USBWatch.swift -o "$app/Contents/Helpers/USBWatch"
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink.watch "$app/Contents/Helpers/USBWatch"
xcrun swiftc -O -target arm64-apple-macosx27.0 src/main/swift/PuraPhotos.swift src/main/swift/SizeIndex.swift -o "$app/Contents/Helpers/PuraPhotos"
plutil -insert NSPhotoLibraryUsageDescription -string 'ScreenMoor 需要核对已有原件，避免重复导入，并将华为手机里的照片和视频添加到“华为手机”相簿。不会删除或更改已有照片。' "$app/Contents/Info.plist"
plutil -replace LSMinimumSystemVersion -string 27.0 "$app/Contents/Info.plist"
plutil -remove NSMicrophoneUsageDescription "$app/Contents/Info.plist" 2>/dev/null || true
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink.photos "$app/Contents/Helpers/PuraPhotos"
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink "$app"
codesign --verify --deep --strict "$app"
# Verify the renamed launcher and stdio protocol before touching the installed copy.
python3 scripts/check-puralink-mcp.py "$app/Contents/MacOS/ScreenMoor"
