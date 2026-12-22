#!/usr/bin/env bash
# Rebuilds the README animation, .github/assets/hero-{light,dark}.gif, from the real
# panel showing sample requests. Needs ffmpeg. The demo captures only its own windows,
# so nothing else on your screen can end up in the picture.
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="$PWD/.github/assets"
TMP="$(mktemp -d)"
trap 'pkill -f "OrcaGate --demo-panel hero" 2>/dev/null || true; rm -rf "$TMP"' EXIT
swift build
BIN="$(swift build --show-bin-path)/OrcaGate"
mkdir -p "$OUT"

add() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.2f", a + b }'; }

# compose <desktop step> <panel step> <output>: draws a step's panel on a step's desktop.
compose() {
  local inputs=(-i "$DIR/$1-desktop.png") graph="[0]null[v0]" n=0 file spot
  for file in "$DIR/$2"-panel_*.png; do
    [ -e "$file" ] || continue
    spot="${file##*panel_}"; spot="${spot%.png}"
    inputs+=(-i "$file")
    n=$((n + 1))
    # Positions are in points; the stills are at 2x.
    graph+=";[v$((n - 1))][$n]overlay=$((${spot%_*} * 2)):$((${spot#*_} * 2))[v$n]"
  done
  ffmpeg -nostdin -v error -y "${inputs[@]}" -filter_complex "$graph;[v$n]scale=800:-2:flags=lanczos[o]" -map "[o]" "$3"
}

for theme in light dark; do
  DIR="$TMP/$theme"
  mkdir -p "$DIR"
  "$BIN" --demo-panel hero --no-hotkeys "--$theme" --record "$DIR" >/dev/null 2>&1 </dev/null

  # desktop step, panel step, seconds. A key is shown first, then what it did.
  shots=("00 00 0.9" "01 01 1.2" "02 02 1.0" "03 03 1.5" "04 03 0.8" "04 04 1.3" "05 04 0.8" "05 05 1.3"
         "06 05 0.8" "06 06 1.1" "07 07 1.6" "08 07 0.8" "08 08 1.3" "09 08 0.8" "09 09 1.2")
  inputs=() graph="" last="[0]" at=0 i=0
  for shot in "${shots[@]}"; do
    read -r desktop panel seconds <<<"$shot"
    compose "$desktop" "$panel" "$DIR/frame-$i.png"
    inputs+=(-loop 1 -framerate 14 -t "$(add "$seconds" 0.22)" -i "$DIR/frame-$i.png")
    if [ "$i" -gt 0 ]; then
      graph+="${last}[$i]xfade=transition=fade:duration=0.22:offset=$at[x$i];"
      last="[x$i]"
    fi
    at="$(add "$at" "$seconds")"
    i=$((i + 1))
  done
  ffmpeg -nostdin -v error -y "${inputs[@]}" -filter_complex \
    "${graph}${last}split[a][b];[a]palettegen=max_colors=192:stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
    "$OUT/hero-$theme.gif"
done
ls -lh "$OUT"/hero-*.gif
