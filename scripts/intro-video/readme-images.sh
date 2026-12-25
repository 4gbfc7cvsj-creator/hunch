#!/usr/bin/env bash
# Cuts the README's GIFs and hero image out of the finished intro videos (run make.sh first).
# The times are scene starts and ends in intro.html's timeline: check them after retiming a scene.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=.github/readme
clip() { # name, from, to, seconds to hold the last frame
  for theme in dark light; do
    ffmpeg -nostdin -v error -y -ss "$2" -t "$(echo "$3 - $2" | bc)" -i "Resources/Intro/intro-$theme.mp4" -filter_complex \
      "tpad=stop_mode=clone:stop_duration=$4,fps=50/3,scale=720:-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
      "$out/$1-$theme.gif" &
  done
}
clip suggestions 0.6 5.9 0.8
clip autocorrect 10.9 15.75 1.2
clip write-for-me 16.8 23.6 0.6
clip dictation 24.85 30.85 0.9
clip effects 39.2 46.1 0
for theme in dark light; do
  ffmpeg -nostdin -v error -y -ss 49.3 -i "Resources/Intro/intro-$theme.mp4" -frames:v 1 "$out/hero-$theme.png" &
done
wait
