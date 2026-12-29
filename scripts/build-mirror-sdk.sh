#!/bin/bash
# Isolated Huawei mirror bridge. The vendor JAR is a local build input only.
set -euo pipefail
cd "$(dirname "$0")/.."

mode="${1:-check}"
if [[ "$mode" != check && "$mode" != build ]]; then
    echo 'usage: scripts/build-mirror-sdk.sh check | build [output-directory]' >&2
    exit 2
fi
if [[ "$mode" == check && $# -ne 1 || "$mode" == build && $# -gt 2 ]]; then
    echo 'usage: scripts/build-mirror-sdk.sh check | build [output-directory]' >&2
    exit 2
fi

local_jdk="$PWD/toolchain/jdk-26.0.2.1+1/Contents/Home"
sdk_jdk="${PURALINK_JAVA_HOME:-$local_jdk}"
if [[ ! -x "$sdk_jdk/bin/javac" ]]; then sdk_jdk="${JAVA_HOME:-}"; fi
if [[ -n "$sdk_jdk" ]]; then
    java="$sdk_jdk/bin/java"
    javac="$sdk_jdk/bin/javac"
    jdeps="$sdk_jdk/bin/jdeps"
    jlink="$sdk_jdk/bin/jlink"
else
    java="$(command -v java)"
    javac="$(command -v javac)"
    jdeps="$(command -v jdeps)"
    jlink="$(command -v jlink)"
fi
for tool in "$java" "$javac" "$jdeps" "$jlink"; do
    [[ -x "$tool" ]] || { echo "JDK tool unavailable: $tool" >&2; exit 2; }
done

mkdir -p target
stage="$(mktemp -d "$PWD/target/mirror-sdk-build.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/classes" "$stage/tests"
"$javac" -d "$stage/classes" src/sdk/ScreenMoorSDK.java
"$javac" -cp "$stage/classes" -d "$stage/tests" src/test/sdk/ScreenMoorSDKTest.java
"$java" -cp "$stage/classes:$stage/tests" screenmoor.sdk.ScreenMoorSDKTest

mkdir -p "$stage/bin"
cat > "$stage/bin/ScreenMoorSDK" <<'LAUNCHER'
#!/bin/sh
set -eu
real=${SCREENMOOR_REAL_HDC:-}
ports=${SCREENMOOR_PORT_DIR:-}
connector=0
case "$real" in /*) [ -f "$real" ] && [ -x "$real" ] && connector=1 ;; esac
case "$ports" in /*) [ -d "$ports" ] && [ ! -L "$ports" ] || connector=0 ;; *) connector=0 ;; esac
if [ "${1:-}" = --mirror-sdk ]; then
    base=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
    if [ "$connector" -eq 1 ]; then
        exec "$base/runtime/bin/java" -Xmx256m -XX:ActiveProcessorCount=2 -XX:TieredStopAtLevel=1 -XX:+UseSerialGC \
            -Djava.awt.headless=true -Dapple.awt.UIElement=true \
            "-Dscreenmoor.sdk.jar=$base/lib/hosScrcpy-1.0.20-beta.jar" \
            "-Dscreenmoor.sdk.connector=$base/bin/ScreenMoorSDK" \
            -cp "$base/classes" screenmoor.sdk.ScreenMoorSDK "$@"
    fi
    exec "$base/runtime/bin/java" -Xmx256m -XX:ActiveProcessorCount=2 -XX:TieredStopAtLevel=1 -XX:+UseSerialGC \
        -Djava.awt.headless=true -Dapple.awt.UIElement=true \
        "-Dscreenmoor.sdk.jar=$base/lib/hosScrcpy-1.0.20-beta.jar" \
        -cp "$base/classes" screenmoor.sdk.ScreenMoorSDK "$@"
fi
[ "$connector" -eq 1 ] || exit 2
# The SDK asks for tool metadata more than once before connecting. Reuse only
# those exact read-only replies until the first forward or component upload.
consume_probe() {
    [ "$#" -ge 7 ] && [ "$1" = -s ] && [ "$2" = 127.0.0.1:8710 ] &&
        [ "$3" = -t ] && [ -n "$4" ] && [ "$5" = shell ] &&
        [ ! -e "$ports/images-ready" ] && [ ! -e "$ports/changed" ] || return 1
    shift 5
    case "$#:$*" in
        '2:file /system/bin/uitest') result=tool ;;
        '2:/system/bin/uitest --version') result=version ;;
        '6:cat /data/local/tmp/agent.so | grep -a UITEST_AGENT_LIBRARY') result=agent ;;
        *) return 1 ;;
    esac
    path="$ports/$result"
    [ -f "$path" ] && [ ! -L "$path" ] && IFS= read -r answer < "$path" && [ -n "$answer" ] || return 1
    printf '%s\n' "$answer"
}
if consume_probe "$@"; then exit 0; fi
# Only the SDK's plain UiTest launch can establish ownership. Encoder
# extensions, probes and other HDC commands must not set this marker.
if [ "$#" = 9 ] && [ "$1" = -s ] && [ "$2" = 127.0.0.1:8710 ] &&
    [ "$3" = -t ] && [ -n "$4" ] && [ "$5" = shell ] &&
    { [ "$6" = /system/bin/uitest ] || [ "$6" = uitest ]; } &&
    [ "$7" = start-daemon ] && [ "$8" = singleness ] && [ "$9" = '&' ]; then
    "$real" "$@" || exit $?
    : > "$ports/launch"
    exit 0
fi
case " $* " in *' file send '*) : > "$ports/changed" ;; esac
# Inspect a copy of the arguments. Preserve the SDK's optional HDC server
# selection, target and command exactly when invoking the real connector.
identify_rule() {
    if [ "${1:-}" = -s ] && [ -n "${2:-}" ]; then shift 2; fi
    [ "$#" -ge 5 ] && [ "$1" = -t ] && [ -n "$2" ] && [ "$3" = fport ] || return 1
    shift 3
    action=add
    if [ "$1" = rm ]; then action=remove; shift; fi
    [ "$#" = 2 ] || return 1
    case "$1" in tcp:*) port=${1#tcp:} ;; *) return 1 ;; esac
    case "$port" in ''|*[!0-9]*|0*) return 1 ;; esac
    case "$2" in
        localabstract:uitest_socket) marker="$ports/$port" ;;
        localabstract:scrcpy_grpc_socket) marker="$ports/video-$port" ;;
        tcp:8012) marker="$ports/uitest-$port" ;;
        tcp:5000) marker="$ports/grpc-$port" ;;
        *) return 1 ;;
    esac
}
if ! identify_rule "$@"; then exec "$real" "$@"; fi
status=0
reply=$("$real" "$@") || status=$?
printf '%s\n' "$reply"
if [ "$status" -eq 0 ]; then
    case "$action:$reply" in
        add:*'Forwardport result:OK'*)
            : > "$marker"
            if [ "${marker##*/}" = "$port" ]; then : > "$ports/images-ready"; fi ;;
        remove:*'Remove forward ruler success'*) rm -f -- "$marker" ;;
    esac
fi
exit "$status"
LAUNCHER
chmod 755 "$stage/bin/ScreenMoorSDK"

# Synthetic connector calls verify success-only markers and exact passthrough.
test_dir="$stage/launcher-test"
mkdir -p "$test_dir/ports"
cat > "$test_dir/hdc" <<'FAKE_HDC'
#!/bin/sh
case " $* " in *' rm '*) echo 'Remove forward ruler success';; *) echo 'Forwardport result:OK';; esac
printf '%s\n' "$*" >> "$HDC_TEST_LOG"
case " $* " in *' fail '*) exit 9 ;; esac
FAKE_HDC
chmod 755 "$test_dir/hdc"
HDC_TEST_LOG="$test_dir/calls" SCREENMOOR_REAL_HDC="$test_dir/hdc" SCREENMOOR_PORT_DIR="$test_dir/ports" \
    "$stage/bin/ScreenMoorSDK" -s 8710 -t test fport tcp:12345 localabstract:uitest_socket
[[ -f "$test_dir/ports/12345" && -f "$test_dir/ports/images-ready" ]] || { echo 'SDK forward marker missing' >&2; exit 1; }
rm "$test_dir/ports/images-ready"
HDC_TEST_LOG="$test_dir/calls" SCREENMOOR_REAL_HDC="$test_dir/hdc" SCREENMOOR_PORT_DIR="$test_dir/ports" \
    "$stage/bin/ScreenMoorSDK" -t test fport rm tcp:12345 localabstract:uitest_socket
[[ ! -e "$test_dir/ports/12345" ]] || { echo 'SDK forward marker remained' >&2; exit 1; }
HDC_TEST_LOG="$test_dir/calls" SCREENMOOR_REAL_HDC="$test_dir/hdc" SCREENMOOR_PORT_DIR="$test_dir/ports" \
    "$stage/bin/ScreenMoorSDK" -t test fport tcp:12346 localabstract:other_socket
[[ ! -e "$test_dir/ports/12346" ]] || { echo 'Unrelated forward was marked' >&2; exit 1; }
if HDC_TEST_LOG="$test_dir/calls" SCREENMOOR_REAL_HDC="$test_dir/hdc" SCREENMOOR_PORT_DIR="$test_dir/ports" \
    "$stage/bin/ScreenMoorSDK" -t fail fport tcp:12347 localabstract:uitest_socket; then
    echo 'Failed forward was reported as successful' >&2; exit 1
fi
[[ ! -e "$test_dir/ports/12347" && ! -e "$test_dir/ports/images-ready" ]] || { echo 'Failed forward was marked' >&2; exit 1; }
HDC_TEST_LOG="$test_dir/calls" SCREENMOOR_REAL_HDC="$test_dir/hdc" SCREENMOOR_PORT_DIR="$test_dir/ports" \
    "$stage/bin/ScreenMoorSDK" -s 8710 -t test fport tcp:12348 localabstract:scrcpy_grpc_socket
[[ -f "$test_dir/ports/video-12348" ]] || exit 1
[[ "$(wc -l < "$test_dir/calls")" -eq 5 ]] || { echo 'Connector passthrough changed' >&2; exit 1; }
(
    export HDC_TEST_LOG="$test_dir/calls" SCREENMOOR_REAL_HDC="$test_dir/hdc" SCREENMOOR_PORT_DIR="$test_dir/ports"
    printf 'tool description\n' > "$test_dir/ports/tool"
    printf '7.0.0.1\n' > "$test_dir/ports/version"
    printf 'UITEST_AGENT_LIBRARY@v0.0.0#1.2.3\n' > "$test_dir/ports/agent"
    query=("$stage/bin/ScreenMoorSDK" -s 127.0.0.1:8710 -t test shell)
    [[ "$("${query[@]}" file /system/bin/uitest)" == "tool description" ]]
    [[ "$("${query[@]}" /system/bin/uitest --version)" == 7.0.0.1 ]]
    [[ "$("${query[@]}" cat /data/local/tmp/agent.so '|' grep -a UITEST_AGENT_LIBRARY)" == "UITEST_AGENT_LIBRARY@v0.0.0#1.2.3" ]]
    [[ "$(wc -l < "$test_dir/calls")" -eq 5 ]]
    [[ "$("${query[@]}" /system/bin/uitest --version)" == 7.0.0.1 ]]
    # Never reuse results on another server, after forwarding, or during a retry after upload.
    "$stage/bin/ScreenMoorSDK" -s 127.0.0.1:8711 -t test shell /system/bin/uitest --version > /dev/null
    [[ "$(wc -l < "$test_dir/calls")" -eq 6 ]]
    touch "$test_dir/ports/images-ready"
    "${query[@]}" /system/bin/uitest --version > /dev/null
    rm "$test_dir/ports/images-ready"
    "$stage/bin/ScreenMoorSDK" -t test file send fixture /data/local/tmp/agent.so > /dev/null
    "${query[@]}" /system/bin/uitest --version > /dev/null
    [[ "$(wc -l < "$test_dir/calls")" -eq 9 ]]
    # An SDK recovery can briefly switch from abstract sockets to TCP.
    "$stage/bin/ScreenMoorSDK" -t test fport tcp:12349 tcp:8012
    "$stage/bin/ScreenMoorSDK" -t test fport tcp:12350 tcp:5000
    [[ -f "$test_dir/ports/uitest-12349" && -f "$test_dir/ports/grpc-12350" ]]
    "$stage/bin/ScreenMoorSDK" -t test fport rm tcp:12349 tcp:8012
    [[ ! -e "$test_dir/ports/uitest-12349" ]]
    "$stage/bin/ScreenMoorSDK" -s 127.0.0.1:8710 -t test shell uitest start-daemon singleness --extension-name fixture '&' >/dev/null
    if "$stage/bin/ScreenMoorSDK" -s 127.0.0.1:8710 -t fail shell uitest start-daemon singleness '&' >/dev/null; then exit 1; fi
    [[ ! -e "$test_dir/ports/launch" ]]
    "$stage/bin/ScreenMoorSDK" -s 127.0.0.1:8710 -t test shell /system/bin/uitest start-daemon singleness '&' >/dev/null
    [[ -f "$test_dir/ports/launch" ]]
)
[[ "$mode" == check ]] && exit 0

vendor="$PWD/src/main/resources/lib/hosScrcpy-1.0.20-beta.jar"
[[ -f "$vendor" && ! -L "$vendor" ]] || { echo 'Local hosScrcpy JAR is missing' >&2; exit 2; }
expected=aec675b7bc0cf2594cea3b02756d07d6199622a18dc4cfdbdab8f9446863064e
[[ "$(shasum -a 256 "$vendor" | cut -d ' ' -f1)" == "$expected" ]] || {
    echo 'Local hosScrcpy JAR does not match the reviewed version' >&2
    exit 2
}
# Only the optional build can link against the SDK's gRPC classes.
"$javac" -proc:none -cp "$vendor" -d "$stage/classes" src/sdk/ScreenMoorStream.java
"$javac" -proc:none -cp "$stage/classes:$vendor" -d "$stage/tests" src/test/sdk/ScreenMoorStreamTest.java
"$java" -Djava.awt.headless=true -cp "$stage/classes:$stage/tests:$vendor" screenmoor.sdk.ScreenMoorStreamTest
output="${2:-$PWD/target/mirror-sdk}"
[[ ! -e "$output" ]] || { echo "Build output already exists: $output" >&2; exit 2; }
modules="$("$jdeps" --ignore-missing-deps --print-module-deps "$vendor")"
[[ "$modules" =~ ^[a-zA-Z0-9.,_-]+$ ]] || { echo 'Unable to determine vendor JDK modules' >&2; exit 2; }
"$jlink" --add-modules "$modules" --strip-debug --no-header-files --no-man-pages \
    --compress=zip-6 --output "$stage/runtime"
# Build a relocatable archive of JDK classes only. This does not train on
# phone data, load the vendor library or start a device session.
"$stage/runtime/bin/java" -Xmx256m -XX:ActiveProcessorCount=2 -XX:TieredStopAtLevel=1 -XX:+UseSerialGC -Xshare:dump
# Only the Java launcher is needed at runtime. Keep the native libraries,
# security configuration and legal notices generated by jlink.
rm -f "$stage/runtime/bin/keytool"
mkdir -p "$stage/lib"
cp "$vendor" "$stage/lib/hosScrcpy-1.0.20-beta.jar"
[[ "$(shasum -a 256 "$stage/lib/hosScrcpy-1.0.20-beta.jar" | cut -d ' ' -f1)" == "$expected" ]] || {
    echo 'Bundled hosScrcpy JAR changed during build' >&2
    exit 2
}
"$stage/runtime/bin/java" -Xverify:all -Djava.awt.headless=true -cp "$stage/classes:$stage/tests" \
    screenmoor.sdk.ScreenMoorSDKTest "$stage/lib/hosScrcpy-1.0.20-beta.jar"
rm -r "$stage/tests"
rm -r "$stage/launcher-test"
mkdir -p "$(dirname "$output")"
mv "$stage" "$output"
trap - EXIT
echo "Built $output"
