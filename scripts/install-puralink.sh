#!/bin/bash
# Local ScreenMoor build and verified install. Leave other apps and active windows alone.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/workspace-sources.sh
case "${1:-install}" in
  check)
    mkdir -p target
    /bin/bash scripts/build-capture.sh check
    /bin/bash scripts/puralink-watch-test.sh
    /usr/bin/xcrun swiftc -swift-version 6 -D PHOTOS_PROTOCOL_TEST src/main/swift/PuraPhotos.swift src/main/swift/SizeIndex.swift -o target/check-photo-manifest
    [[ "$(printf '%s\n' '[{"name":"sample.jpg","size":3}]' | target/check-photo-manifest)" == "manifest 1 1 false" ]]
    [[ "$(printf '%s\n' '{"manifest":"begin"}' '{"manifest":"chunk","items":[{"name":"sample.jpg","size":3}]}' '{"manifest":"end"}' | target/check-photo-manifest)" == "manifest 1 1 false" ]]
    [[ "$(printf '%s\n' '{"manifest":"begin"}' '{"manifest":"end"}' | target/check-photo-manifest)" == "manifest 0 0 true" ]]
    [[ "$(printf '%s\n' '{"manifest":"begin"}' '{"manifest":"chunk","items":[]}' | target/check-photo-manifest)" == "invalid" ]]
    check_native_mirror() {
        local name="$1"
        shift
        xcrun swiftc -swift-version 6 -whole-module-optimization -parse-as-library -D MIRROR_TEST "$@" "src/test/swift/NativeMirror${name}Test.swift" -o "target/check-mirror-$name"
        "target/check-mirror-$name"
    }
    device_sources=(src/main/swift/NativeMirror{Device,SDK,Transport,Control,Fallback}.swift)
    check_native_mirror Device "${device_sources[@]}"
    check_native_mirror SDK "${device_sources[@]}"
    check_native_mirror Control src/main/swift/NativeMirrorControl.swift
    check_native_mirror Fallback src/main/swift/NativeMirrorFallback.swift
    check_native_mirror Input src/main/swift/NativeMirrorInput.swift
    check_native_mirror Gestures src/main/swift/NativeMirror{Input,Gestures}.swift
    check_native_mirror Overlay src/main/swift/NativeMirrorOverlay.swift
    check_native_mirror Window "${mirror_views[@]}"
    check_native_mirror Video src/main/swift/NativeMirror{Video,Playout}.swift
    check_native_mirror Session -D SESSION_TEST "${mirror_sources[@]}" src/test/swift/NativeMirrorVideoTest.swift
    xcrun swiftc -swift-version 6 -D BACKEND -D BACKEND_TEST -D BACKEND_SUITE -parse-as-library -whole-module-optimization "${backend_sources[@]}" "${backend_tests[@]}" -o target/check-backend
    target/check-backend
    /usr/bin/xcrun swiftc src/main/swift/SizeIndex.swift src/test/swift/SizeIndexTest.swift -o target/check-size-index
    target/check-size-index
    /usr/bin/xcrun swiftc -whole-module-optimization -D DESKTOP -Xlinker -needed_framework -Xlinker AVKit -D DESKTOP_TEST "${workspace_sources[@]}" "${workspace_tests[@]}" -o target/check-desktop
    target/check-desktop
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
    if pgrep -fx "$app/Contents/MacOS/ScreenMoor( --background-(update|connect))?" >/dev/null || pgrep -fx "$legacy/Contents/MacOS/PuraLink" >/dev/null ||
        pgrep -f "^$app/Contents/(Helpers/ScreenMoor Mirror.app/Contents/)?MacOS/ScreenMoorCore --desktop" >/dev/null; then
        echo '请先退出正在运行的窗口，再更新应用。' >&2
        exit 4
    fi
}
check_previous
mkdir -p "$HOME/Applications" target
build="$(mktemp -d "$PWD/target/install.XXXXXX")"
stage=""
# Only discard newly created candidates. Stop automatic cleanup before moving the old app.
discard_candidates() {
    python3 - "$build" "$stage" <<'PY'
import shutil, sys
for directory in sys.argv[1:]:
    if directory:
        shutil.rmtree(directory)
PY
}
trap discard_candidates EXIT
scripts/build-puralink.sh "$build"
stage="$(mktemp -d "$HOME/Applications/.puralink-update.XXXXXX")"
ditto "$build/ScreenMoor.app" "$stage/ScreenMoor.app"
codesign --verify --deep --strict "$stage/ScreenMoor.app"
diff -qr "$stage/ScreenMoor.app" "$build/ScreenMoor.app"
check_previous
if [[ -d "$previous" ]] && ! codesign -dv "$previous" 2>&1 | grep -Fx 'Signature=adhoc' >/dev/null; then
    requirement="$(codesign -d -r- "$previous" 2>&1 | sed -n 's/^designated => //p')"
    team="$(codesign -dv "$previous" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    [[ -n "$requirement" && "$team" =~ ^[A-Z0-9]{10}$ ]] || exit 3
    codesign --verify -R="($requirement) and certificate leaf[subject.OU] = \"$team\"" "$stage/ScreenMoor.app" || {
        echo 'The signing identity changed. Keeping the existing ScreenMoor app.' >&2
        exit 3
    }
fi
trap - EXIT
if ! python3 -B - "$build/ScreenMoor.app" "$stage" "$previous" <<'PY'
import contextlib, hashlib, os, pathlib, subprocess, sys
from scripts.usb_watch import Watcher
def manifest(root):
    def digest(file):
        if file.is_symlink(): return ("link", os.readlink(file))
        if file.is_dir(): return ("dir",)
        h=hashlib.sha256()
        with file.open("rb") as f:
            for block in iter(lambda: f.read(1048576), b""): h.update(block)
        return ("file", h.hexdigest())
    return {p.relative_to(root):digest(p) for p in root.rglob("*")}
source, stage, previous = map(pathlib.Path, sys.argv[1:])
candidate = stage / "ScreenMoor.app"
saved = stage / "previous.app"
watcher = Watcher(pathlib.Path.home())

@contextlib.contextmanager
def swap():
    if previous.is_dir():
        previous.rename(saved)
    try:
        candidate.rename(watcher.app)
        try:
            subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", watcher.app], check=True)
            if not source.is_dir() or manifest(source) != manifest(watcher.app):
                raise ValueError("安装副本校验失败")
            yield
        except BaseException:
            watcher.app.rename(candidate)
            raise
    except BaseException:
        if saved.exists():
            saved.rename(previous)
        raise

watcher.restart_after_update(candidate, swap())
PY
then
    if [[ ! -e "$stage/previous.app" ]]; then discard_candidates; fi
    echo 'ScreenMoor 更新失败，请检查应用和 USB 监听器状态。' >&2
    exit 6
fi
# Retain the old bundle only during the swap. No user data is stored inside the signed image.
if [[ -d "$stage/previous.app" ]]; then
    [[ ! -L "$stage/previous.app" && "$stage" == "$HOME/Applications/.puralink-update."* ]] || exit 6
    codesign --verify --deep --strict "$stage/previous.app"
    /bin/rm -r "$stage/previous.app"
fi
discard_candidates
echo "ScreenMoor 安装完成，SHA-256 已核对"
