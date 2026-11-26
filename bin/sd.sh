#!/usr/bin/env bash
# The SD card's image: what the box's own bootloader loads (ours, on its eMMC: `load mmc 0:1`
# sbx/env.txt, sbx/dtb, sbx/Image, sbx/ramdisk, then booti) and the system it starts.
#   p1  64 MiB  FAT32  X96-BOOT   sbx/: the command line, the device tree, the kernel, the initramfs,
#                                 and the boot splash when made (just splash: sbx/splash/, board/splash.env)
#   p2   1 GiB  ext4   x96-data   system/rootfs.squashfs; the box keeps its own files beside (x96/)
# U-Boot puts the device tree at 0x1000000, the kernel at 0x1080000 (booti moves it to 0x1200000)
# and the initramfs at 0x3000000, below BL31 at 0x05000000: both sizes are checked against that.
# Built in a Debian (dosfstools, mtools, e2fsprogs, fdisk). Out: build/sd.img, .img.gz, .img.sha256.
# Usage: bin/sd.sh [product name, base]
set -euo pipefail
. "$(dirname "$0")/docker.sh"

REPO="$(cd "$(dirname "$0")/.." && pwd)"
B="$REPO/build"
NAME=${1:-base}
CMDLINE="$(cat "$REPO/board/cmdline.txt")"
for f in "$B/linux/Image" "$B/linux/meson-gxl-s905w-x96-mini.dtb" "$B/initramfs.cpio.gz" "$B/$NAME/rootfs.squashfs"; do
	[ -s "$f" ] || { echo "missing $f" >&2; exit 1; }
done
image_mem=$(od -An -t u8 -j 16 -N 8 "$B/linux/Image" | tr -d ' ')
[ $(( 0x1200000 + image_mem )) -le $(( 0x3000000 )) ] || { echo "the kernel (${image_mem} bytes in memory) reaches the initramfs at 0x3000000" >&2; exit 1; }
[ "$(stat -f %z "$B/initramfs.cpio.gz")" -le $(( 0x5000000 - 0x3000000 )) ] || { echo "the initramfs reaches BL31 at 0x05000000" >&2; exit 1; }

rm -rf "$B/sd" && mkdir -p "$B/sd/boot/sbx" "$B/sd/data/system"
printf 'bootargs=%s\n' "$CMDLINE" >"$B/sd/boot/sbx/env.txt"
if [ -d "$B/splash" ]; then
	cat "$REPO/board/splash.env" >>"$B/sd/boot/sbx/env.txt"
	mkdir "$B/sd/boot/sbx/splash" && cp "$B"/splash/*.gz "$B/sd/boot/sbx/splash/"
fi
cp "$B/linux/meson-gxl-s905w-x96-mini.dtb" "$B/sd/boot/sbx/dtb"
cp "$B/linux/Image" "$B/sd/boot/sbx/Image"
cp "$B/initramfs.cpio.gz" "$B/sd/boot/sbx/ramdisk"
cp "$B/$NAME/rootfs.squashfs" "$B/sd/data/system/rootfs.squashfs"

docker run --rm --platform linux/arm64 -v "$B/sd:/sd" -v "$B:/out" debian:trixie bash -euo pipefail -c '
	export DEBIAN_FRONTEND=noninteractive
	apt-get -qq update
	apt-get -qq install -y --no-install-recommends dosfstools mtools e2fsprogs fdisk
	MiB=$((1024 * 1024))
	truncate -s $((64 * MiB)) /tmp/boot.fat
	mkfs.vfat -F 32 -n X96-BOOT /tmp/boot.fat
	mcopy -s -i /tmp/boot.fat /sd/boot/sbx ::/
	mdir -i /tmp/boot.fat ::/sbx
	truncate -s $((1024 * MiB)) /tmp/data.ext4
	mkfs.ext4 -q -L x96-data -E root_owner=0:0 -d /sd/data /tmp/data.ext4
	rm -f /out/sd.img
	truncate -s $(((1 + 64 + 1024) * MiB)) /out/sd.img
	printf "label: dos\nstart=2048, size=131072, type=c\nstart=133120, size=2097152, type=83\n" | sfdisk -q /out/sd.img
	sfdisk -l /out/sd.img
	dd if=/tmp/boot.fat of=/out/sd.img bs=1M seek=1 conv=notrunc status=none
	dd if=/tmp/data.ext4 of=/out/sd.img bs=1M seek=65 conv=notrunc status=none
'
gzip -1 -c "$B/sd.img" >"$B/sd.img.gz"
shasum -a 256 "$B/sd.img" | cut -d' ' -f1 >"$B/sd.img.sha256"
ls -la "$B/sd.img" "$B/sd.img.gz"
echo "sha256 $(cat "$B/sd.img.sha256")"
