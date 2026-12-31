#!/bin/sh
# Rebuild the two-player loop, still and thumbnails. No app is installed or opened.
set -eu
cd "$(dirname "$0")/.."
command -v ffmpeg >/dev/null 2>&1 || { echo "FFmpeg is required to encode the GIF." >&2; exit 1; }
sh scripts/check-barkit.sh
mkdir -p build
work=$(mktemp -d "$PWD/build/preview-XXXXXXXX")
hero="$work/canvas"
output="$work/docs"
mkdir -p "$output"
unset LIGHTGUN_STILLS_ONLY
# The first pose is also the reduced-motion alternative.
LIGHTGUN_PREVIEWS="$work/frames" LIGHTGUN_SCENES=menu,menuSolo,menuIdle \
  swift test -c release --disable-automatic-resolution --filter PreviewTests
swiftc -O Tools/RenderPreviews/main.swift -o "$work/render"
"$work/render" hero "$work/frames/menu" "$hero"
"$work/render" tile "$work/frames/menu" "$work/tile" 0
"$work/render" social "$work/frames" "$work/social"
test "$(find "$hero" -name '*.png' | wc -l)" -eq 100
cp "$hero/0000.png" "$output/hero.png"
cp "$work/tile/0000.png" "$output/thumbnail.png"
cp "$work/social/0000.png" "$output/social.png"
ffmpeg -nostdin -hide_banner -loglevel error -framerate 25 -i "$hero/%04d.png" \
  -filter_complex '[0:v]fps=25/2:round=up,format=rgba,split[v][p];[p]palettegen=max_colors=192:reserve_transparent=1:stats_mode=full[pal];[v][pal]paletteuse=dither=none:diff_mode=rectangle:alpha_threshold=128' \
  -an -map_metadata -1 -loop 0 "$output/hero.gif"
echo "Preview files are in $output"
