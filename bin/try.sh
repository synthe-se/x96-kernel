#!/usr/bin/env bash
# The kernel and the bring-up initramfs tried from RAM: nothing is written to the box.
# The X96's own bootloader (ours, on its eMMC) finds no SD card (nor, on a box whose eMMC carries a
# system, bin/emmc.sh, its boot files there), so it waits in fastboot on the USB
# cable to this Mac; fastboot puts the command line, the device tree, the initramfs and the kernel
# in RAM, then booti. The box answers on the direct cable to this Mac (X96_IP, 192.168.2.77; telnet 2323): what it
# says of itself lands in build/logs/.
# fastboot commands are limited to 64 bytes: the command line goes in through `env import`.
# RAM: fastboot's buffer 0x6000000 (112 MiB) | DTB 0x1f000000 | kernel 0x20000000 | initrd 0x24000000
# (BL31 at 0x05000000 and the ROM's 16 MiB stay clear).
# Usage: bin/try.sh [seconds to wait for the shell, 180]
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
B="$REPO/build"
IP=${X96_IP:-192.168.2.77} PORT=2323 BUF=0x6000000 WAIT=${1:-180}
CMDLINE="console=ttyAML0,115200 console=tty0 loglevel=7 printk.devkmsg=on x96.rescue"
DTB="$B/linux/meson-gxl-s905w-x96-mini.dtb"
for f in "$B/linux/Image" "$DTB" "$B/initramfs.cpio.gz"; do
	[ -s "$f" ] || { echo "missing $f: just kernel boot" >&2; exit 1; }
done
mkdir -p "$B/logs"
printf 'bootargs=%s\n' "$CMDLINE" >"$B/env-try.txt"

F() { echo "\$ fastboot $*"; timeout 120 fastboot "$@" 2>&1; }
O() { F oem run:"$1"; }
hex() { printf 0x%x "$(stat -f %z "$1")"; }

if ! timeout 5 fastboot devices 2>/dev/null | grep -q fastboot; then
	echo "$(date +%T) waiting for the X96 in fastboot (SD card out, USB cable to this Mac, then power), up to 10 min"
	for _ in $(seq 1 600); do timeout 4 fastboot devices 2>/dev/null | grep -q fastboot && break; sleep 1; done
fi
F getvar version-bootloader | grep -q U-Boot || { echo "no U-Boot in fastboot" >&2; exit 1; }
F stage "$B/env-try.txt" && O "env import -t $BUF $(hex "$B/env-try.txt")" || exit 1
F stage "$DTB" && O "cp.b $BUF 0x1f000000 $(hex "$DTB")" || exit 1
F stage "$B/initramfs.cpio.gz" && O "cp.b $BUF 0x24000000 $(hex "$B/initramfs.cpio.gz")" || exit 1
F stage "$B/linux/Image" && O "cp.b $BUF 0x20000000 $(hex "$B/linux/Image")" || exit 1
O "printenv bootargs"
echo "$(date +%T) booti: watch the TV"
F oem run:"booti 0x20000000 0x24000000:$(hex "$B/initramfs.cpio.gz") 0x1f000000" &   # never answers if the kernel starts

t0=$(date +%s) last=""
while [ $(( $(date +%s) - t0 )) -lt "$WAIT" ]; do
	e=$(ifconfig en0 | awk '/status/{print $2}')
	p=$(ping -c1 -t1 "$IP" >/dev/null 2>&1 && echo up || echo down)
	cur="eth:$e ping:$p"
	[ "$cur" != "$last" ] && echo "$(date +%T) +$(( $(date +%s) - t0 ))s $cur"
	last=$cur
	if [ "$p" = up ] && nc -z -G 2 "$IP" $PORT 2>/dev/null; then
		f="$B/logs/try-$(date +%H%M%S).txt"
		"$REPO/bin/console.sh" 'uname -a; cat /proc/cmdline; echo; cat /proc/meminfo | head -3; echo; ip addr; echo; ls /sys/bus/usb/devices /sys/bus/sdio/devices; echo; dmesg' 8 >"$f"
		echo "$(date +%T) THE BOX IS UP on $IP:$PORT, its state in $f:"
		cat "$f"
		exit 0
	fi
	sleep 1
done
echo "$(date +%T) no shell after $WAIT s" >&2
exit 1
