#!/usr/bin/env bash
# Renders preview.png — the image the marketplace shows as the plugin's card.
#
# Why it is drawn rather than captured: the card box is 16:9 and the site crops
# with `object-fit: cover`, so a full-desktop screenshot shrinks the panel to a
# thumbnail nobody can read. Here the widget is redrawn at mockup scale with the
# real layout, the real Tokyo Night palette and the bar's own monospace face.
#
# Geometry is in pixels on a 1600x900 canvas (16:9). Text uses -gravity
# NorthWest, where the annotate y offset is the text's top edge; centred lines
# use -gravity North, where the x offset is 0.
#
#   ./tools/make-preview.sh [out.png]
set -euo pipefail

OUT="${1:-preview.png}"
FONT=/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf
FONT_B=/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Bold.ttf
WATCH=$(printf '\uf0589')   # md-watch, the bar icon

# Tokyo Night, straight from the theme's colors.toml
BG="#13141c"       # dark_background
BAR="#0e0e14"      # darker_background
PANEL="#1a1b26"    # background
HAIR="#292e42"     # selection
BORDER="#41547e"   # accent at ~45% over the page bg
ACCENT="#7aa2f7"
FG="#c0caf5"       # bright_foreground
SUB="#a9b1d6"      # foreground
MUTED="#565f89"    # dark_foreground

magick -size 1600x900 "xc:${BG}" \
\
  -fill "$BAR"  -draw "rectangle 0,0 1600,64" \
  -fill "$HAIR" -draw "rectangle 0,64 1600,65" \
  -font "$FONT" -pointsize 52 -fill "$FG" -gravity NorthWest \
  -annotate "+770+7" "$WATCH" \
\
  -fill "$HAIR" -draw "rectangle 799,65 800,110" \
\
  -fill "$PANEL" -stroke "$BORDER" -strokewidth 2 \
  -draw "roundrectangle 340,110 1260,362 14,14" -stroke none \
\
  -font "$FONT" -pointsize 52 -fill "$FG" -annotate "+380+144" "Hourly Chime" \
  -fill "$ACCENT" -draw "roundrectangle 1104,141 1220,195 27,27" \
  -fill "$BG" -draw "circle 1193,168 1193,148" \
\
  -fill "$HAIR" -draw "rectangle 380,228 1220,229" \
  -pointsize 34 -fill "$MUTED" -annotate "+380+258" "Do not disturb" \
  -fill "$SUB" -annotate "+740+258" "- 23:00 +  to  - 07:00 +" \
\
  -font "$FONT_B" -pointsize 68 -fill "$FG" -gravity North \
  -annotate "+0+470" "A short beep at the top" \
  -annotate "+0+560" "of every hour." \
  -font "$FONT" -pointsize 36 -fill "$ACCENT" \
  -annotate "+0+690" "Silent 23:00–07:00   ·   follows your language" \
\
  -fill "$HAIR" -gravity NorthWest -draw "rectangle 340,800 1260,801" \
  -font "$FONT" -pointsize 26 -fill "$MUTED" -gravity North \
  -annotate "+0+820" "omarchy plugin add github.com/kongzong/omarchy-hourly-chime" \
\
  "$OUT"

identify "$OUT"
