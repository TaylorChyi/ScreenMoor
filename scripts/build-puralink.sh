#!/bin/bash
# Local macOS arm64 build for a personal workstation. Do not redistribute the Huawei binaries.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/workspace-sources.sh
if [[ "$(uname -sm)" != "Darwin arm64" ]]; then echo '需要 Apple Silicon Mac' >&2; exit 2; fi
# Pin a specific Apple Development identity, or require one unambiguous choice.
config="$HOME/.puralink/signing-identity"
preferred=""
if [[ -e "$config" || -L "$config" ]]; then
    [[ -f "$config" ]] || exit 2
    preferred="$(cat "$config")"
    [[ "$preferred" =~ ^[[:xdigit:]]{40}$ ]] || { echo "Invalid signing identity in $config" >&2; exit 2; }
fi
identity="$(security find-identity -v -p codesigning | awk -v pin="$preferred" '
    /"Apple Development: [^"]+"[[:space:]]*$/ && length($2) == 40 && $2 ~ /^[[:xdigit:]]+$/ &&
    (pin == "" || toupper(pin) == toupper($2)) { valid[toupper($2)] = 1 }
    END { for (id in valid) print id }
')"
[[ "$identity" =~ ^[[:xdigit:]]{40}$ ]] || {
    echo "Select one valid Apple Development certificate in $config." >&2
    exit 2
}
dest="${1:-$PWD/target/pura-app}"
if [[ -e "$dest/ScreenMoor.app" ]]; then echo "已有 ScreenMoor.app，请指定新的输出目录" >&2; exit 2; fi
for input in hdc/mac-arm64/hdc hdc/mac-arm64/libusb_shared.dylib; do
    [[ -f "src/main/resources/$input" ]] || { echo "缺少本地依赖 $input，请参阅 AGENTS.md 的设备依赖清单" >&2; exit 2; }
done
# A source-only checkout builds without Java. Never download the optional SDK.
policy=native
vendor=src/main/resources/lib/hosScrcpy-1.0.20-beta.jar
case "${SCREENMOOR_MIRROR_SDK:-auto}" in
    off) ;;
    auto) if [[ -f "$vendor" ]]; then policy=sdk-first; fi ;;
    required) [[ -f "$vendor" ]] || { echo 'Local hosScrcpy JAR required' >&2; exit 2; }
              policy=sdk-first ;;
    *) echo 'SCREENMOOR_MIRROR_SDK must be auto, required or off' >&2; exit 2 ;;
esac
mkdir -p "$dest"
mkdir -p target
build_root="$(mktemp -d "$PWD/target/package.XXXXXX")"
trap 'rm -rf -- "$build_root"' EXIT
app="$dest/ScreenMoor.app"
mirror="$app/Contents/Helpers/ScreenMoor Mirror.app"
core="$mirror/Contents"
usb="$app/Contents/Resources/hdc/mac-arm64"
mkdir -p "$app/Contents/MacOS" "$core"/{MacOS,Resources} "$usb"
cp src/main/resources/hdc/mac-arm64/{hdc,libusb_shared.dylib} "$usb/"
cp LICENSE THIRD-PARTY-NOTICES.md "$app/Contents/Resources/"
# The native app and its helpers are assembled explicitly.
python3 - "$app/Contents/Info.plist" "$screenmoor_version" <<'PLIST'
import plistlib, sys
with open(sys.argv[1], "xb") as output:
    plistlib.dump(dict(CFBundleExecutable="ScreenMoor", CFBundleName="ScreenMoor",
        CFBundleIdentifier="com.taylorchyi.puralink", CFBundleIconFile="ScreenMoor.icns",
        CFBundlePackageType="APPL", CFBundleInfoDictionaryVersion="6.0",
        CFBundleShortVersionString=sys.argv[2], CFBundleVersion=sys.argv[2].split("-")[0],
        CFBundleDevelopmentRegion="en-US", CFBundleAllowMixedLocalizations=True,
        LSMinimumSystemVersion="27.0", NSHighResolutionCapable=True,
        LSApplicationCategoryType="public.app-category.utilities"), output)
PLIST
usb_hash="$(/usr/bin/shasum -a 256 "$usb/libusb_shared.dylib" | cut -d ' ' -f1)"
plutil -insert ScreenMoorUSBHash -string "$usb_hash" "$app/Contents/Info.plist"
xcrun swiftc src/main/swift/ScreenMoorMark.swift scripts/screenmoor-icon.swift -o "$build_root/screenmoor-icon"
"$build_root/screenmoor-icon" "$build_root/ScreenMoor.iconset" "$build_root/brand"
iconutil --convert icns "$build_root/ScreenMoor.iconset" --output "$app/Contents/Resources/ScreenMoor.icns"
bash scripts/build-capture.sh build "$core/Resources/ScreenMoorCapture.so"
if [[ "$policy" == sdk-first ]]; then
    sdk="$core/Resources/MirrorSDK"
    bash scripts/build-mirror-sdk.sh build "$sdk"
    while IFS= read -r -d '' tool; do
        if /usr/bin/file -b "$tool" | grep -q 'Mach-O'; then codesign --force --sign "$identity" "$tool"; fi
    done < <(find "$sdk/runtime/bin" "$sdk/runtime/lib" -type f \
        \( -name '*.dylib' -o -perm -111 \) -print0)
    if [[ -n "${SCREENMOOR_CAPTURE_SIGNER:-}" ]]; then policy=extension-first; fi
fi
cp "$app/Contents/Info.plist" "$core/Info.plist"
plutil -insert ScreenMoorCapturePolicy -string "$policy" "$core/Info.plist"
plutil -replace CFBundleExecutable -string ScreenMoorMirror "$core/Info.plist"
plutil -replace CFBundleIdentifier -string com.taylorchyi.puralink.mirror "$core/Info.plist"
plutil -replace CFBundleName -string "ScreenMoor Mirror" "$core/Info.plist"
plutil -insert LSUIElement -bool true "$core/Info.plist"
"$build_root/screenmoor-icon" "$build_root/Mirror.iconset" "$build_root/brand" --mirror
iconutil --convert icns "$build_root/Mirror.iconset" --output "$core/Resources/ScreenMoor.icns"
xcrun swiftc -swift-version 6 -O -whole-module-optimization -parse-as-library "${mirror_sources[@]}" -o "$core/MacOS/ScreenMoorMirror"
xcrun swiftc -swift-version 6 -D BACKEND -O -whole-module-optimization -parse-as-library "${backend_sources[@]}" -o "$core/MacOS/ScreenMoorCore"
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink.core "$core/MacOS/ScreenMoorCore"
codesign --force --sign "$identity" "$mirror"
xcrun swiftc -O -whole-module-optimization -D DESKTOP -Xlinker -needed_framework -Xlinker AVKit "${workspace_sources[@]}" -o "$app/Contents/MacOS/ScreenMoor"
xcrun swiftc -parse-as-library -O src/main/swift/USBWatch.swift -o "$app/Contents/Helpers/USBWatch"
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink.watch "$app/Contents/Helpers/USBWatch"
xcrun swiftc -O -target arm64-apple-macosx27.0 src/main/swift/PuraPhotos.swift src/main/swift/SizeIndex.swift -o "$app/Contents/Helpers/PuraPhotos"
plutil -insert NSPhotoLibraryUsageDescription -string 'ScreenMoor 需要核对已有原件，避免重复导入，并将华为手机里的照片和视频添加到“华为手机”相簿。不会删除或更改已有照片。' "$app/Contents/Info.plist"
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink.photos "$app/Contents/Helpers/PuraPhotos"
codesign --force --sign "$identity" --identifier com.taylorchyi.puralink "$app"
codesign --verify --deep --strict -R="anchor apple generic and identifier \"com.taylorchyi.puralink\" and certificate leaf = H\"$identity\"" "$app"
# Enforce the native packaging boundary before touching the installed copy.
python3 scripts/check-backend-package.py "$app"
python3 scripts/check-puralink-mcp.py "$app/Contents/MacOS/ScreenMoor"
