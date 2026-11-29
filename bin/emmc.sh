#!/usr/bin/env bash
# The eMMC made the box's own medium, from a box running off its SD card, over SSH: our bootloader
# at sector 1 (what the ROM reads first; it tries the card, then the eMMC, then waits in fastboot:
# board/bootcmd.txt), then the card's image as it is (build/sd.img.gz: its boot partition, its data
# partition and the system in it), 3 MiB further to leave the bootloader its room, the data
# partition grown over the rest of the eMMC.
# What the eMMC held is lost (the vendor's Android). Kept first, read twice, in
# $X96_HOME/backups/emmc-<its serial>-<date>/: its first 4 MiB (the bootloader it had), 64 MiB at
# 36 MiB (the vendor's `reserved`: its partition table and device tree) and its two boot partitions.
# The bootloader goes in first: the vendor's own aborts on a `reserved` it cannot read and restarts
# for ever, ours never reads it, so whatever stops this afterwards, the box still starts on its card.
# The bootloader: $X96_HOME/boot/fip.bin, mainline U-Boot over the X96 Mini's own BL2/BL30/BL31
# (the vendor's, not ours to publish), checked against board/fip.sha256.
# Nothing is written unless the box runs from its card and the eMMC is at rest; each write is read
# back. The card is left as it is: a start with it in is the card's, without it the eMMC's.
# Usage: bin/emmc.sh
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
B="$REPO/build"
HOME_DIR="${X96_HOME:-$HOME/x96-box}"
IP=${X96_IP:-192.168.2.77}
KNOWN="$HOME_DIR/known_hosts"
FIP="$HOME_DIR/boot/fip.bin"
FIRST=8192 # the first partition's sector: 4 MiB, past the bootloader
box() { ssh -o UserKnownHostsFile="$KNOWN" -o StrictHostKeyChecking=accept-new -o BatchMode=yes -o ConnectTimeout=5 "root@$IP" "$@"; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
die() { echo "$*" >&2; exit 1; }

[ -s "$B/sd.img.gz" ] && [ -s "$B/sd.img.sha256" ] || die "no build/sd.img.gz: just sd"
[ -s "$FIP" ] || die "no $FIP: the bootloader (board/bootcmd.txt says what it is)"
[ "$(sha "$FIP")" = "$(cut -d' ' -f1 "$REPO/board/fip.sha256")" ] || die "$FIP is not the bootloader of board/fip.sha256"
fip_size=$(stat -f %z "$FIP")
[ $(( fip_size % 512 )) = 0 ] && [ $(( 1 + fip_size / 512 )) -le $FIRST ] || die "the bootloader does not fit before sector $FIRST"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
gunzip -c "$B/sd.img.gz" >"$tmp/sd.img"
[ "$(sha "$tmp/sd.img")" = "$(cat "$B/sd.img.sha256")" ] || die "build/sd.img.gz is not the image of build/sd.img.sha256"
# the image's own table: a FAT partition then a Linux one, back to back, on whole MiB
read -r p1s p1n p2s p2n < <(python3 -I -c '
import struct, sys
mbr = open(sys.argv[1], "rb").read(512)
assert mbr[510:] == b"\x55\xaa", "no partition table"
(t1, s1, n1), (t2, s2, n2) = [(mbr[446 + 16 * i + 4], *struct.unpack_from("<II", mbr, 446 + 16 * i + 8)) for i in range(2)]
assert (t1, t2) == (0x0c, 0x83) and s2 == s1 + n1 and not (s1 % 2048 or n1 % 2048 or n2 % 2048), "not the layout of bin/sd.sh"
print(s1, n1, s2, n2)' "$tmp/sd.img")
boot_mib=$(( p1n / 2048 )) data_mib=$(( p2n / 2048 ))
dd if="$tmp/sd.img" of="$tmp/boot.fat" bs=512 skip="$p1s" count="$p1n" 2>/dev/null
dd if="$tmp/sd.img" of="$tmp/data.ext4" bs=512 skip="$p2s" count="$p2n" 2>/dev/null

# the box: the medium its system runs from must be a card, and its eMMC at rest
# shellcheck disable=SC2016 # the box's shell expands these, not this one
facts=$(box '
	d=$(awk "\$2 == \"/data\" { print \$1 }" /proc/mounts); d=${d#/dev/}; d=${d%p[0-9]*}
	echo "runs $d $(cat /sys/block/$d/device/type)"
	for b in /sys/block/mmcblk*; do
		case ${b##*/} in *boot*|*rpmb*) continue ;; esac
		[ "$(cat $b/device/type)" = MMC ] && echo "emmc ${b##*/} $(cat $b/size) $(cat $b/device/serial) $(grep -c "^/dev/${b##*/}" /proc/mounts)"
	done
	for t in dd sha256sum partprobe e2fsck resize2fs gunzip; do command -v $t >/dev/null || echo "lacks $t"; done')
grep -q '^lacks ' <<<"$facts" && die "the box's system $(grep '^lacks ' <<<"$facts" | tr '\n' ' ')"
read -r _ runs type <<<"$(grep '^runs ' <<<"$facts")"
[ "$type" = SD ] || die "the box runs from $runs ($type), not from its SD card: start it on a card (just sd, just install)"
[ "$(grep -c '^emmc ' <<<"$facts")" = 1 ] || die "the box does not see one eMMC"
read -r _ e sectors serial mounted <<<"$(grep '^emmc ' <<<"$facts")"
[ "$mounted" = 0 ] || die "$e is mounted on the box"
[ $(( FIRST + p1n + p2n )) -le "$sectors" ] || die "the eMMC ($(( sectors / 2048 )) MiB) is smaller than the image"
echo "$(date +%T) the box runs from $runs; its eMMC $e: $(( sectors / 2048 )) MiB, serial $serial"

# what it held, kept: each piece read twice, the same
keep="$HOME_DIR/backups/emmc-$serial-$(date +%F-%H%M)"
mkdir -p "$keep"
kept() { # kept <file> <device> <first sector> <sectors>
	box "dd if=/dev/$2 bs=512 skip=$3 count=$4 2>/dev/null" >"$keep/$1"
	[ "$(box "dd if=/dev/$2 bs=512 skip=$3 count=$4 2>/dev/null | sha256sum | cut -d' ' -f1")" = "$(sha "$keep/$1")" ] ||
		die "$1 does not read twice the same: nothing written"
	echo "  $1: $(( $(stat -f %z "$keep/$1") / 1024 )) KiB"
}
echo "$(date +%T) kept in $keep"
kept first-4MiB.bin "$e" 0 8192
kept reserved.bin "$e" $(( 0x12000 )) $(( 0x20000 ))
kept boot0.bin "${e}boot0" 0 8192
kept boot1.bin "${e}boot1" 0 8192

# written <what> <file> <dd's place on the eMMC, in its bs>: sent, then read back against the file
written() {
	local unit=1048576 n
	[ "${3%% *}" != 512 ] || unit=512
	n=$(( $(stat -f %z "$2") / unit ))
	gzip -1 -c "$2" | box "gunzip | dd of=/dev/$e bs=$3 conv=fsync 2>/dev/null && sync && echo 3 > /proc/sys/vm/drop_caches"
	[ "$(box "dd if=/dev/$e bs=${3/seek=/skip=} count=$n 2>/dev/null | sha256sum | cut -d' ' -f1")" = "$(sha "$2")" ] ||
		die "$1 does not read back as sent: the box still starts on its card; run this again"
	echo "$(date +%T) $1: $(( $(stat -f %z "$2") / 1024 )) KiB, read back"
}
written "the bootloader" "$FIP" "512 seek=1"
python3 -I -c '
import struct, sys
first, boot, total = (int(a) for a in sys.argv[2:])
mbr = bytearray(512)
mbr[440:444] = b"x96e"
for i, (kind, start, size) in enumerate(((0x0c, first, boot), (0x83, first + boot, total - first - boot))):
    struct.pack_into("<B3sB3sII", mbr, 446 + 16 * i, 0, b"\xfe\xff\xff", kind, b"\xfe\xff\xff", start, size)
mbr[510:] = b"\x55\xaa"
open(sys.argv[1], "wb").write(mbr)' "$tmp/table.bin" "$FIRST" "$p1n" "$sectors"
written "the partition table" "$tmp/table.bin" "512 seek=0"
written "the boot partition" "$tmp/boot.fat" "1M seek=$(( FIRST / 2048 ))"
written "the data partition" "$tmp/data.ext4" "1M seek=$(( FIRST / 2048 + boot_mib ))"

# the data partition over the rest of the eMMC
# (e2fsck's status says what it mended, not whether it could: resize2fs refuses an unclean one)
box "partprobe /dev/$e; e2fsck -fp /dev/${e}p2 >/dev/null 2>&1; resize2fs /dev/${e}p2 >/dev/null 2>&1" ||
	die "the data partition does not grow: the box still starts on its card; run this again"
[ "$(box "dd if=/dev/$e bs=512 skip=1 count=$(( fip_size / 512 )) 2>/dev/null | sha256sum | cut -d' ' -f1")" = "$(sha "$FIP")" ] ||
	die "the bootloader no longer reads back: run this again before the box is restarted"
echo "$(date +%T) the eMMC is the box's: ${boot_mib} MiB of boot, $(( (sectors - FIRST - p1n) / 2048 )) MiB of data (the image's $data_mib grown)."
echo "Take the card out and restart the box: it starts on its eMMC. With a card in, it starts on the card."
