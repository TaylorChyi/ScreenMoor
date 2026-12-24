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
    : "${JAVA_HOME:?Set JAVA_HOME to JDK 26}"
    export PATH="$JAVA_HOME/bin:$PATH"
    mvn -B -ntp -Pscreenmoor-headless test-compile dependency:build-classpath \
        -Dmdep.outputFile=target/capture-classpath -DincludeScope=test
    xcrun swiftc src/main/swift/ScreenMoorMark.swift scripts/screenmoor-icon.swift -o target/screenmoor-icon
    target/screenmoor-icon target/ScreenMoor.iconset target/classes/brand
    scripts/capture-workspace.sh
    classpath="target/preview:target/classes:$(cat target/capture-classpath)"
    javac -proc:none -cp "$classpath" -d target/preview scripts/MirrorCapture.java
    java -Dglass.platform=Monocle -Dmonocle.platform=Headless -Djava.awt.headless=true \
        -Dglass.taskbarApplication=false -Dprism.order=sw -Dprism.lcdtext=false \
        --enable-native-access=ALL-UNNAMED -cp "$classpath" com.uniscrcpy.ui.MirrorCapture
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
"${JAVA_HOME:+$JAVA_HOME/bin/}java" -Djava.awt.headless=true scripts/RoundDemo.java \
    docs/media/screenmoor{,-en}.gif docs/media/demo-{start,mirror,photos,files,faq,credits}-{zh,en}.gif
