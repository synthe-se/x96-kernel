#!/usr/bin/env bash
# The SD card written by the box itself, from its rescue (bin/try.sh: running from RAM, the card
# inserted after): the box fetches build/sd.img.gz from this Mac and writes it to the card, reads
# it back against its SHA-256, then restarts on it. Only a block device the kernel calls an SD card
# is written, never the eMMC (our bootloader).
# Usage: bin/install.sh
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
B="$REPO/build"
IP=${X96_IP:-192.168.2.77} MAC=${X96_MAC_IP:-192.168.2.2} PORT=2400
on() { "$REPO/bin/console.sh" "$1" "${2:-3}"; }
[ -s "$B/sd.img.gz" ] && [ -s "$B/sd.img.sha256" ] || { echo "no build/sd.img.gz: bin/sd.sh" >&2; exit 1; }
size=$(stat -f %z "$B/sd.img")
sum=$(cat "$B/sd.img.sha256")

nc -z -G 3 "$IP" 2323 || { echo "no rescue shell on $IP:2323 (bin/try.sh)" >&2; exit 1; }
# the SD card: the one block device of type SD
dev=$(on 'for b in /sys/block/mmcblk*; do [ "$(cat $b/device/type)" = SD ] && echo "SDDEV=/dev/${b##*/} $(cat $b/size)"; done' |
	sed -n 's/^SDDEV=\(\/dev\/mmcblk[0-9]*\) \([0-9]*\).*/\1 \2/p' | tr -d '\r')
[ -n "$dev" ] || { echo "the box sees no SD card" >&2; exit 1; }
read -r sd sectors <<<"$dev"
echo "$(date +%T) SD card $sd: $(( sectors / 2048 )) MiB; image $(( size / 1048576 )) MiB, sha256 $sum"
[ $(( sectors * 512 )) -ge "$size" ] || { echo "the card is smaller than the image" >&2; exit 1; }

# this Mac serves the image once; the box writes it, then says DONE and dd's status
nc -l "$PORT" <"$B/sd.img.gz" &
server=$!
trap 'kill $server 2>/dev/null || true' EXIT
on "( trap '' HUP; nc $MAC $PORT | gunzip | dd of=$sd bs=1M conv=fsync; echo DONE \$? ) > /tmp/install.log 2>&1 &" 2
t0=$(date +%s)
while :; do
	sleep 10
	log=$(on 'cat /tmp/install.log' 2 | tr -d '\r')
	if grep -qE '^DONE [0-9]+$' <<<"$log"; then grep -vE '^~ #' <<<"$log"; break; fi
	echo "$(date +%T) +$(( $(date +%s) - t0 ))s writing"
	[ $(( $(date +%s) - t0 )) -lt 900 ] || { echo "no end after 15 min" >&2; exit 1; }
done
grep -qx 'DONE 0' <<<"$log" || { echo "the write failed" >&2; exit 1; }

echo "$(date +%T) reading the card back"
on "( trap '' HUP; head -c $size $sd | sha256sum; echo READ ) > /tmp/verify.log 2>&1 &" 2
while :; do
	sleep 10
	v=$(on 'cat /tmp/verify.log' 2 | tr -d '\r')
	grep -qx READ <<<"$v" && break
done
got=$(grep -oE '^[0-9a-f]{64}' <<<"$v" | head -1)
echo "card  $got"
echo "image $sum"
[ "$got" = "$sum" ] || { echo "THE CARD DOES NOT READ BACK AS WRITTEN" >&2; exit 1; }
echo "$(date +%T) the card reads back whole: restarting the box on it"
on 'sync; echo b > /proc/sysrq-trigger' 1 || true
