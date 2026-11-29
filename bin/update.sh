#!/usr/bin/env bash
# A running box brought up to what this machine built, over SSH: the system (build/<name>/
# rootfs.squashfs to the data partition) and, when they changed, what its bootloader loads (the
# kernel, the device tree, the initramfs, the command line, the boot splash if made, to the boot
# partition's sbx/). Each file goes beside the one it replaces, is read back against its SHA-256,
# and only then takes its name; then the box restarts and is waited for.
# Usage: bin/update.sh [product name, base]
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
B="$REPO/build"
NAME=${1:-base}
IP=${X96_IP:-192.168.2.77}
KNOWN="${X96_HOME:-$HOME/x96-box}/known_hosts"
box() { ssh -o UserKnownHostsFile="$KNOWN" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "root@$IP" "$@"; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

squash="$B/$NAME/rootfs.squashfs"
[ -s "$squash" ] || { echo "no $squash: just image" >&2; exit 1; }
printf 'bootargs=%s\n' "$(cat "$REPO/board/cmdline.txt")" >"$B/env.txt"
[ ! -d "$B/splash" ] || cat "$REPO/board/splash.env" >>"$B/env.txt"

# send <local file> <remote path>: beside it as .new, checked, then renamed; nothing sent when equal
send() {
	local want have
	want=$(sha "$1")
	have=$(box "sha256sum '$2' 2>/dev/null | cut -d' ' -f1" || true)
	if [ "$want" = "$have" ]; then echo "  $2: unchanged"; return; fi
	box "cat > '$2.new'" <"$1"
	have=$(box "sync && sha256sum '$2.new' | cut -d' ' -f1")
	[ "$want" = "$have" ] || { echo "$2.new does not read back as sent" >&2; exit 1; }
	box "mv '$2.new' '$2' && sync"
	echo "  $2: $(( $(stat -f %z "$1") / 1024 )) KiB, sha256 ${want:0:12}"
}

echo "$(date +%T) the system"
send "$squash" /data/system/rootfs.squashfs
echo "$(date +%T) the boot partition"
# the boot partition of the medium the system runs from (its data partition is the second, bin/sd.sh):
# a box may carry both labels twice, on its eMMC and on a card in the slot
box 'mkdir -p /run/x96-boot && { mountpoint -q /run/x96-boot || { d=$(awk "\$2 == \"/data\" { print \$1 }" /proc/mounts) && mount -t vfat "${d%2}1" /run/x96-boot; }; }'
send "$B/linux/Image" /run/x96-boot/sbx/Image
send "$B/linux/meson-gxl-s905w-x96-mini.dtb" /run/x96-boot/sbx/dtb
send "$B/initramfs.cpio.gz" /run/x96-boot/sbx/ramdisk
if [ -d "$B/splash" ]; then
	box 'mkdir -p /run/x96-boot/sbx/splash'
	for f in "$B"/splash/*.gz; do send "$f" "/run/x96-boot/sbx/splash/${f##*/}"; done
fi
send "$B/env.txt" /run/x96-boot/sbx/env.txt
box 'sync && umount /run/x96-boot'

echo "$(date +%T) restarting"
box 'systemctl reboot' || true
sleep 5
t0=$(date +%s)
until box true 2>/dev/null; do
	[ $(( $(date +%s) - t0 )) -lt 120 ] || { echo "no SSH 120 s after the restart" >&2; exit 1; }
	sleep 2
done
echo "$(date +%T) back after $(( $(date +%s) - t0 + 5 )) s"
box 'uname -r; systemd-analyze | head -1; systemctl --failed --no-legend'
