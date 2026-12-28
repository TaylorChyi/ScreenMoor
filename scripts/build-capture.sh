#!/bin/bash
# Build the small arm64 UiTest extension from reviewed source, never a prebuilt blob.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p target
stage="$(mktemp -d "$PWD/target/capture.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
flags=(-std=c11 -Wall -Wextra -Werror -O2 -pthread)
case "${1:-}" in
    check)
        xcrun clang "${flags[@]}" src/test/capture/ScreenMoorCaptureTest.c -o "$stage/check"
        "$stage/check"
        exit 0
        ;;
    build) [[ "$#" == 2 && ! -e "$2" && ! -L "$2" ]] || exit 2 ;;
    *) echo 'usage: scripts/build-capture.sh check | build <new output file>' >&2; exit 2 ;;
esac
native="${SCREENMOOR_OHOS_NATIVE:-}"
if [[ -z "$native" ]]; then
    for ide in "${SCREENMOOR_DEVECO_HOME:-}" "$(cd ../.. && pwd)/Applications/DevEco-Studio.app" /Applications/DevEco-Studio.app; do
        [[ -n "$ide" ]] || continue
        candidate="$ide/Contents/sdk/default/openharmony/native"
        if [[ -x "$candidate/llvm/bin/clang" ]]; then native="$candidate"; break; fi
    done
fi
if [[ -z "$native" || ! -x "$native/llvm/bin/clang" || ! -d "$native/sysroot" ]]; then
    echo 'Set SCREENMOOR_OHOS_NATIVE to the OpenHarmony native SDK (llvm and sysroot).' >&2
    exit 2
fi
"$native/llvm/bin/clang" --target=aarch64-linux-ohos --sysroot="$native/sysroot" \
    "${flags[@]}" -shared -fPIC -fvisibility=hidden -fstack-protector-strong \
    -Wl,-z,relro,-z,now,-z,noexecstack,--no-undefined,-s \
    src/capture/ScreenMoorCapture.c -o "$stage/ScreenMoorCapture.so"
capture="$stage/ScreenMoorCapture.so"
if [[ -n "${SCREENMOOR_CAPTURE_SIGNER:-}" ]]; then
    [[ "$SCREENMOOR_CAPTURE_SIGNER" = /* && -x "$SCREENMOOR_CAPTURE_SIGNER" ]] || exit 2
    "$SCREENMOOR_CAPTURE_SIGNER" "$capture" "$stage/signed.so"
    capture="$stage/signed.so"
    [[ -s "$capture" && ! -L "$capture" ]] || exit 2
fi
install -m 644 "$capture" "$2"
