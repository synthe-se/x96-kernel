#!/usr/bin/env bash
# The boot splash tried from RAM: nothing is written to the box nor to a card.
# SD card out, USB cable to this Mac, power: the box's own U-Boot (ours, on its eMMC) finds no boot
# files and waits in fastboot, its console on the HDMI (white text on black). fastboot puts
# board/splash.env and one frame (build/splash/<mode>.gz) in RAM, then runs `sbxsplash`, the same
# lines the card's env.txt runs at each boot, its load replaced by: the frame is there if the
# screen's mode is <mode>.
# What the TV shows says what works:
#   the picture on its ground   the mode, the framebuffer's address, the gunzip: all right
#   the ground alone           the address is right, the screen took another mode than <mode>
#                              (U-Boot's: its EDID's first timing within 1920x1200)
#   the text unchanged, or the box stops answering
#                              the address is wrong: power off, nothing was written
# Usage: bin/splash-try.sh [mode, as named in build/splash: 780x438 (1920x1080)]
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
B="$REPO/build"
MODE=${1:-780x438} BUF=0x6000000
FRAME="$B/splash/$MODE.gz"
[ -s "$FRAME" ] || { echo "missing $FRAME: just splash <picture>" >&2; exit 1; }
w=${MODE%x*} h=${MODE#*x}
{ cat "$REPO/board/splash.env"; echo "sbxsplash_load=itest \${sbx_w} == $w && itest \${sbx_h} == $h"; } >"$B/splash-try.env"

F() { echo "\$ fastboot $*"; timeout 120 fastboot "$@" 2>&1; }
O() { F oem run:"$1"; }
hex() { printf 0x%x "$(stat -f %z "$1")"; }

if ! timeout 5 fastboot devices 2>/dev/null | grep -q fastboot; then
	echo "$(date +%T) waiting for the X96 in fastboot (SD card out, USB cable to this Mac, then power), up to 10 min"
	for _ in $(seq 1 600); do timeout 4 fastboot devices 2>/dev/null | grep -q fastboot && break; sleep 1; done
fi
F getvar version-bootloader | grep -q U-Boot || { echo "no U-Boot in fastboot" >&2; exit 1; }
F stage "$B/splash-try.env" && O "env import -t $BUF $(hex "$B/splash-try.env")" || exit 1
F stage "$FRAME" && O "cp.b $BUF 0x10000000 $(hex "$FRAME")" || exit 1
echo "$(date +%T) run sbxsplash: watch the TV"
O "run sbxsplash"
