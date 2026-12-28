#!/bin/bash
# Rebuild bilingual media using native offscreen captures and anonymous samples.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  ""|--compose-only|--cat-only) ;;
  *) echo 'usage: scripts/render-media.sh [--compose-only|--cat-only]' >&2; exit 2 ;;
esac
mkdir -p target/preview docs/media marketing
xcrun swiftc -O -parse-as-library scripts/{MakePromo,DemoChapters,USBCat}.swift -o target/make-promo
target/make-promo --cat-poses
cmp target/cat-frames/{1,7}.png
ff=(ffmpeg -nostdin -hide_banner -loglevel error -y)
raw=(-f rawvideo -pixel_format rgba)
movie=(-an -c:v libx264 -preset medium -crf 15 -pix_fmt yuv420p -movflags +faststart)
palette='split[x][y];[x]palettegen=max_colors=192[p];[y][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle'

# Pipe frames to the encoders. Never spool raw movies to disk.
target/make-promo --cat | "${ff[@]}" "${raw[@]}" -video_size 1080x1080 -framerate 60 -i - \
    -an -c:v prores_ks -profile:v 4444 -alpha_bits 16 -pix_fmt yuva444p10le target/ScreenMoor-Cat-Alpha.mov
target/make-promo --cat --white | "${ff[@]}" "${raw[@]}" -video_size 1080x1080 -framerate 60 -i - \
    "${movie[@]}" target/ScreenMoor-Cat.mp4
# Sample the vector animation every 40 ms. Dropping 60 fps frames would give uneven motion at the seam.
target/make-promo --cat-gif | "${ff[@]}" "${raw[@]}" -video_size 640x640 -framerate 25 -i - \
    -filter_complex "format=gray,${palette}" -loop 0 docs/media/usb-cat-loop.gif
if [[ "${1:-}" == "--cat-only" ]]; then exit 0; fi

if [[ "${1:-}" != "--compose-only" ]]; then
    xcrun swiftc src/main/swift/ScreenMoorMark.swift scripts/screenmoor-icon.swift -o target/screenmoor-icon
    target/screenmoor-icon target/ScreenMoor.iconset target/classes/brand
    scripts/capture-workspace.sh
    xcrun swiftc -O -swift-version 6 -strict-concurrency=complete \
        src/main/swift/NativeMirror{Input,Overlay,Window,Gestures}.swift \
        scripts/MirrorCapture.swift -o target/preview/mirror-capture
    target/preview/mirror-capture
    # The captured scene is file-private in HelpPlayer. Compile the real
    # source and the demo entry point as one temporary Swift file.
    source scripts/workspace-sources.sh
    cat src/main/swift/HelpPlayer.swift scripts/HelpCapture.swift > target/preview/help-capture-source.swift
    help_support=()
    for item in "${workspace_support[@]}"; do
        if [[ "$item" != src/main/swift/HelpPlayer.swift ]]; then help_support+=("$item"); fi
    done
    xcrun swiftc -D DESKTOP -Xlinker -needed_framework -Xlinker AVKit -parse-as-library -whole-module-optimization -Onone \
        target/workspace-demo/zh/{DesktopModel,WorkspaceView,PhoneBrowser,FileTable,DemoData}.swift \
        "${help_support[@]}" target/preview/help-capture-source.swift -o target/preview/help-capture
    for lang in zh en; do
        target/preview/help-capture "$lang" | "${ff[@]}" "${raw[@]}" -video_size 960x442 -framerate 10 -i - \
            -filter_complex "$palette" -loop 0 "docs/media/demo-help-$lang.gif"
    done
fi
for lang in zh en; do
    suffix=""; code=zho
    if [[ "$lang" == en ]]; then suffix=-en; code=eng; fi
    cp "target/mirror-frames/$lang/dark-410.png" "docs/media/mirror$suffix.png"
    cp "target/workspace-frames/$lang/light.png" "docs/media/workspace$suffix.png"
    cp "target/workspace-frames/$lang/dark.png" "docs/media/workspace-dark$suffix.png"
    mp4="marketing/ScreenMoor-X$suffix.mp4"
    target/make-promo "--$lang" | "${ff[@]}" "${raw[@]}" -video_size 1280x720 -framerate 24 -i - \
        "${movie[@]}" -metadata:s:v:0 language="$code" "$mp4"
    "${ff[@]}" -i "$mp4" -filter_complex "fps=10,scale=960:-2:flags=lanczos,${palette}" \
        -loop 0 "docs/media/screenmoor$suffix.gif"
    for chapter in start mirror photos files faq credits; do
        target/make-promo "--$lang" --chapter "$chapter" | "${ff[@]}" "${raw[@]}" \
            -video_size 960x416 -framerate 10 -i - -filter_complex "$palette" \
            -loop 0 "docs/media/demo-$chapter-$lang.gif"
        echo "$lang · $chapter"
    done
done

# GitHub renders the GIFs directly, without the local preview's CSS.
xcrun swiftc -O -swift-version 6 -parse-as-library scripts/RoundDemo.swift -o target/preview/round-demo
target/preview/round-demo \
    docs/media/screenmoor{,-en}.gif docs/media/demo-{start,mirror,photos,files,faq,credits}-{zh,en}.gif
if [[ "${1:-}" != "--compose-only" ]]; then
    target/preview/round-demo docs/media/demo-help-{zh,en}.gif
fi
