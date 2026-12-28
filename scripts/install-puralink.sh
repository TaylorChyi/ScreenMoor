#!/bin/bash
# Local ScreenMoor build and verified install. Leave other apps and active windows alone.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/workspace-sources.sh
local_jdk="$PWD/toolchain/jdk-26.0.2.1+1/Contents/Home"
if [[ ! -x "$local_jdk/bin/javac" ]]; then local_jdk="${JAVA_HOME:-}"; fi
export JAVA_HOME="${PURALINK_JAVA_HOME:-$local_jdk}"
[[ -x "$JAVA_HOME/bin/javac" ]] || { echo '请设置 JAVA_HOME 指向 JDK 26' >&2; exit 2; }
"$JAVA_HOME/bin/javac" -version
export PATH="$JAVA_HOME/bin:/opt/homebrew/bin:$PATH"
if ! command -v mvn >/dev/null; then
    # Also support Maven wrapper installations near the configured repository.
    cache="$(/usr/bin/xmllint --xpath 'string(//*[local-name()="localRepository"])' "$HOME/.m2/settings.xml" 2>/dev/null || true)"
    for maven in "${cache%/*}"/wrapper/dists/apache-maven-3.9.*-bin/*/apache-maven-*/bin/mvn; do
        if [[ -x "$maven" ]]; then export PATH="${maven%/*}:$PATH"; break; fi
    done
    command -v mvn >/dev/null || { echo '请安装 Maven 3.9 并将 mvn 加入 PATH' >&2; exit 2; }
fi
case "${1:-install}" in
  check)
    python3 scripts/test-stage-screenmoor-java.py
    /bin/bash scripts/puralink-watch-test.sh
    /usr/bin/xcrun swiftc -typecheck src/main/swift/PuraPhotos.swift src/main/swift/SizeIndex.swift
    mkdir -p target
    /usr/bin/xcrun swiftc src/main/swift/MirrorDock.swift src/test/swift/MirrorDockTest.swift -o target/check-mirror-dock
    target/check-mirror-dock
    check_native_mirror() {
        local name="$1"
        shift
        xcrun swiftc -swift-version 6 -whole-module-optimization -parse-as-library -D MIRROR_TEST "$@" "src/test/swift/NativeMirror${name}Test.swift" -o "target/check-mirror-$name"
        "target/check-mirror-$name"
    }
    check_native_mirror Device src/main/swift/NativeMirrorDevice.swift
    check_native_mirror Input src/main/swift/NativeMirrorInput.swift
    check_native_mirror Gestures src/main/swift/NativeMirror{Input,Gestures}.swift
    check_native_mirror Overlay src/main/swift/NativeMirrorOverlay.swift
    check_native_mirror Window "${mirror_views[@]}"
    check_native_mirror Video src/main/swift/NativeMirror{Video,Playout}.swift
    check_native_mirror Session -D SESSION_TEST "${mirror_sources[@]}" src/test/swift/NativeMirrorVideoTest.swift
    /usr/bin/xcrun swiftc -O -emit-library "$mirror_video_source" -o target/libMirrorVideo.dylib
    /usr/bin/xcrun swiftc src/main/swift/SizeIndex.swift src/test/swift/SizeIndexTest.swift -o target/check-size-index
    target/check-size-index
    /usr/bin/xcrun swiftc -D DESKTOP -Xlinker -needed_framework -Xlinker AVKit -D DESKTOP_TEST "${workspace_sources[@]}" "${workspace_tests[@]}" -o target/check-desktop
    target/check-desktop
    mvn -B -ntp -Pscreenmoor-headless -Dscreenmoor.video.testLibrary="$PWD/target/libMirrorVideo.dylib" test
    exit 0 ;;
  install) ;;
  *) exit 2 ;;
esac
app="$HOME/Applications/ScreenMoor.app"
previous="$app"
legacy="$HOME/Applications/PuraLink.app"
if [[ ! -e "$app" && ! -L "$app" && -d "$legacy" ]]; then previous="$legacy"; fi
check_previous() {
    if [[ -e "$previous" || -L "$previous" ]]; then
        [[ ! -L "$previous" && "$(plutil -extract CFBundleIdentifier raw "$previous/Contents/Info.plist")" == com.taylorchyi.puralink ]] || exit 3
        codesign --verify --deep --strict "$previous"
    fi
    if [[ "$previous" != "$app" && ( -e "$app" || -L "$app" ) ]]; then exit 3; fi
    if pgrep -fx "$app/Contents/MacOS/ScreenMoor( --background-update)?" >/dev/null || pgrep -fx "$legacy/Contents/MacOS/PuraLink" >/dev/null ||
        pgrep -f "^$app/Contents/(Helpers/ScreenMoor Mirror.app/Contents/)?MacOS/ScreenMoorCore --desktop" >/dev/null; then
        echo '请先退出正在运行的窗口，再更新应用。' >&2
        exit 4
    fi
}
check_previous
mkdir -p "$HOME/Applications" target
build="$(mktemp -d "$PWD/target/install.XXXXXX")"
scripts/build-puralink.sh "$build"
stage="$(mktemp -d "$HOME/Applications/.puralink-update.XXXXXX")"
ditto "$build/ScreenMoor.app" "$stage/ScreenMoor.app"
codesign --verify --deep --strict "$stage/ScreenMoor.app"
diff -qr "$stage/ScreenMoor.app" "$build/ScreenMoor.app"
check_previous
if [[ -d "$previous" ]]; then mv "$previous" "$stage/previous.app"; fi
if ! mv "$stage/ScreenMoor.app" "$app"; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$previous"; fi
  exit 5
fi
codesign --verify --deep --strict "$app"
python3 - "$build/ScreenMoor.app" "$app" <<'PY'
import hashlib, os, pathlib, shutil, sys
def manifest(root):
    def digest(file):
        if file.is_symlink(): return ("link", os.readlink(file))
        if file.is_dir(): return ("dir",)
        h=hashlib.sha256()
        with file.open("rb") as f:
            for block in iter(lambda: f.read(1048576), b""): h.update(block)
        return ("file", h.hexdigest())
    return {p.relative_to(root):digest(p) for p in root.rglob("*")}
a,b=map(pathlib.Path,sys.argv[1:])
if not a.is_dir() or manifest(a)!=manifest(b): sys.exit("安装副本校验失败")
shutil.rmtree(a)
a.parent.rmdir()
print("ScreenMoor 安装完成，SHA-256 已核对")
PY
# Retain the old bundle only during the swap. No user data is stored inside the signed image.
if [[ -d "$stage/previous.app" ]]; then
    [[ ! -L "$stage/previous.app" && "$stage" == "$HOME/Applications/.puralink-update."* ]] || exit 6
    codesign --verify --deep --strict "$stage/previous.app"
    /bin/rm -r "$stage/previous.app"
fi
rmdir "$stage"
# Do not present a window or start a session for an already attached device.
/usr/bin/open -g -j "$app" --args --background-update
