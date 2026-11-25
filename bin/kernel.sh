#!/usr/bin/env bash
# The X96 Mini's mainline kernel: Linux (pinned, checked against kernel.org's sums), our board's
# device tree, allnoconfig + board/linux.config, built with LLVM in an arm64 Alpine (the build
# host's architecture: no emulation).
# The SSV6051's Wi-Fi has no driver in mainline: Armbian's (Paolo Sabatino's, kept for their
# Rockchip TV boxes; the patch pinned by its commit and SHA-256) goes into the tree, then
# board/patches/*.patch (ours, on top of it). The driver is a module: its firmware is the system's
# (Armbian's firmware repository, pinned), loaded once the system is up. wireless-regdb for cfg80211,
# and the video decoder's firmware (linux-firmware, pinned by tag).
# Sources and build stay off the repo, in $X96_HOME/src and a Docker volume; the outputs land in
# build/linux: Image, the device tree, .config, modules/ (lib/modules/<release>), firmware/.
# Usage: bin/kernel.sh
set -euo pipefail
. "$(dirname "$0")/docker.sh"

REPO="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=7.3.6
SRC="${X96_HOME:-$HOME/x96-box}/src"
OUT="$REPO/build/linux"
VOLUME=x96-linux-$VERSION
DTB=meson-gxl-s905w-x96-mini
ALPINE=alpine:3.24.4
ARMBIAN_BUILD=c543f59241982f828139b7f6a6c9b8954528ab6b
SSV_PATCH=patch/kernel/archive/rockchip-7.3/patches.armbian/wifi-driver-ssv6051.patch
SSV_PATCH_SHA256=24289b83a88dff961fbaeeb563b90204789d0dcea292f4c151cc4cfb1ec49d76
ARMBIAN_FIRMWARE=db8cc456dad5ad511b04f8a5130acda392cad20b
SSV_FW_SHA256=1885f3ea51a62b0773893f0eb86cab406bfec112976e230b9052449f457cb982
SSV_CFG_SHA256=577deee45b88f49d447996053628d2033d02100bacf41654c62e83cca98777ec
REGDB=2026.09.03
# the video decoder's firmware (meson-vdec, H.264 on GXL): linux-firmware's, pinned by its tag
LINUX_FIRMWARE=20261124
VDEC_H264_SHA256=fbefe7ec333a05c6dad03b21145b0b2766bbc033c8d1855f91aeea123f485bec

fetch() { # fetch <url> <file> <sha256>
	[ -f "$2" ] || curl -sfL "$1" -o "$2"
	echo "$3  $2" | shasum -a 256 -c -
}
mkdir -p "$SRC/armbian" "$OUT"
tarball="$SRC/linux-$VERSION.tar.xz"
[ -f "$tarball" ] || curl -sfL "https://cdn.kernel.org/pub/linux/kernel/v${VERSION%%.*}.x/linux-$VERSION.tar.xz" -o "$tarball"
curl -sfL "https://cdn.kernel.org/pub/linux/kernel/v${VERSION%%.*}.x/sha256sums.asc" | grep " linux-$VERSION.tar.xz$" |
	(cd "$SRC" && shasum -a 256 -c -)
fetch "https://raw.githubusercontent.com/armbian/build/$ARMBIAN_BUILD/$SSV_PATCH" "$SRC/armbian/wifi-driver-ssv6051-$ARMBIAN_BUILD.patch" "$SSV_PATCH_SHA256"
fetch "https://raw.githubusercontent.com/armbian/firmware/$ARMBIAN_FIRMWARE/ssv6051-sw.bin" "$SRC/armbian/ssv6051-sw.bin" "$SSV_FW_SHA256"
fetch "https://raw.githubusercontent.com/armbian/firmware/$ARMBIAN_FIRMWARE/ssv6051-wifi.cfg" "$SRC/armbian/ssv6051-wifi.cfg" "$SSV_CFG_SHA256"
mkdir -p "$SRC/linux-firmware"
fetch "https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/meson/vdec/gxl_h264.bin?h=$LINUX_FIRMWARE" \
	"$SRC/linux-firmware/gxl_h264-$LINUX_FIRMWARE.bin" "$VDEC_H264_SHA256"
# the Wi-Fi's law (FR), signed: cfg80211 checks it
regdb="$SRC/wireless-regdb-$REGDB.tar.xz"
[ -f "$regdb" ] || curl -sfL "https://mirrors.edge.kernel.org/pub/software/network/wireless-regdb/wireless-regdb-$REGDB.tar.xz" -o "$regdb"
curl -sfL https://mirrors.edge.kernel.org/pub/software/network/wireless-regdb/sha256sums.asc | grep " wireless-regdb-$REGDB.tar.xz$" |
	(cd "$SRC" && shasum -a 256 -c -)

docker volume create "$VOLUME" >/dev/null
docker run --rm --platform linux/arm64 -v "$VOLUME:/build" -v "$SRC:/src:ro" -v "$REPO/board:/board:ro" -v "$OUT:/out" \
	-e SSV="/src/armbian/wifi-driver-ssv6051-$ARMBIAN_BUILD.patch" -e LINUX_FIRMWARE="$LINUX_FIRMWARE" "$ALPINE" sh -euc '
	set -o pipefail
	apk add -q build-base clang lld llvm bison flex bc perl findutils linux-headers openssl-dev elfutils-dev python3 xz patch kmod
	cd /build
	if [ ! -f .x96-tree ]; then
		tar xJf /src/linux-'"$VERSION"'.tar.xz --strip-components=1
		echo "dtb-\$(CONFIG_ARCH_MESON) += '"$DTB"'.dtb" >>arch/arm64/boot/dts/amlogic/Makefile
		touch .x96-tree
	fi
	# the patches as they are now: when one changed, the files they touch and the files the last
	# set touched (a patch taken out leaves its files behind otherwise) come back from the tarball
	# (the ones they made are removed), then all apply again
	sum=$(cat "$SSV" /board/patches/*.patch | sha256sum | cut -c1-64)
	if [ "$(cat .x96-patches 2>/dev/null)" != "$sum" ]; then
		cat "$SSV" /board/patches/*.patch | sed -n "s|^+++ b/\([^[:space:]]*\).*|\1|p" | sort -u >/tmp/now
		touched=$(if [ -f .x96-patched-files ]; then sort -u /tmp/now .x96-patched-files; else cat /tmp/now; fi)
		echo "$touched" | xargs rm -f
		rm -rf drivers/net/wireless/ssv6051
		tar tJf /src/linux-'"$VERSION"'.tar.xz | sed "s|^linux-'"$VERSION"'/||" | sort >/tmp/tarball.list
		echo "$touched" | comm -12 - /tmp/tarball.list | sed "s|^|linux-'"$VERSION"'/|" |
			xargs tar xJf /src/linux-'"$VERSION"'.tar.xz --strip-components=1
		# dated now, not as in the tarball: older than their objects, make would not rebuild them
		echo "$touched" | comm -12 - /tmp/tarball.list | xargs touch
		patch -p1 -s -F0 <"$SSV"
		for p in /board/patches/*.patch; do patch -p1 -s -F0 <"$p"; done
		cp /tmp/now .x96-patched-files
		echo "$sum" >.x96-patches
	fi
	cp /board/'"$DTB"'.dts arch/arm64/boot/dts/amlogic/
	# -Otarget: each file'"'"'s messages together, so a warning'"'"'s line starts with its file
	m="make ARCH=arm64 LLVM=1 -j$(nproc) -Otarget"
	$m KCONFIG_ALLCONFIG=/board/linux.config allnoconfig 2>&1 | tee config.log
	# the file must have been taken whole: a symbol kconfig dropped is a silent difference
	missing=$(grep -E "^CONFIG_[A-Za-z0-9_]+=" /board/linux.config | while read -r l; do
		case "$l" in *=n) grep -qx "# ${l%=n} is not set" .config || ! grep -q "^${l%=n}=" .config || echo "$l" ;; *) grep -qx "$l" .config || echo "$l" ;; esac
	done)
	[ -z "$missing" ] || { echo "not taken by kconfig:"; echo "$missing"; exit 1; } >&2
	# the whole build is shown (run.log keeps it); a warning stops it, ours or the kernel'"'"'s, but
	# the Wi-Fi'"'"'s vendor driver'"'"'s own, shown and let through (its code is Armbian'"'"'s, kept as they
	# keep it)
	$m Image amlogic/'"$DTB"'.dtb 2>&1 | tee build.log
	if grep -E "warning:|Warning" build.log; then echo "warnings in the build (above)" >&2; exit 1; fi
	$m modules 2>&1 | tee modules.log
	if grep -E "warning:|Warning" modules.log | grep -v "^drivers/net/wireless/ssv6051/"; then echo "warnings in the modules (above)" >&2; exit 1; fi
	echo "the SSV6051 driver'"'"'s own warnings: $(grep -c "^drivers/net/wireless/ssv6051/.*warning:" modules.log || true)"
	rm -rf /out/modules && $m INSTALL_MOD_PATH=/out/modules INSTALL_MOD_STRIP=1 modules_install 2>&1 | tail -3
	rm -f /out/modules/lib/modules/*/build
	cp arch/arm64/boot/Image arch/arm64/boot/dts/amlogic/'"$DTB"'.dtb .config System.map /out/
	# the firmware the system carries: the SSV6051'"'"'s, the video decoder'"'"'s, the Wi-Fi'"'"'s law
	rm -rf /out/firmware && mkdir -p /out/firmware/meson/vdec /tmp/regdb
	cp /src/armbian/ssv6051-sw.bin /src/armbian/ssv6051-wifi.cfg /out/firmware/
	cp /src/linux-firmware/gxl_h264-$LINUX_FIRMWARE.bin /out/firmware/meson/vdec/gxl_h264.bin
	tar xJf /src/wireless-regdb-'"$REGDB"'.tar.xz -C /tmp/regdb --strip-components=1
	cp /tmp/regdb/regulatory.db /tmp/regdb/regulatory.db.p7s /out/firmware/
	# what booti needs: the Image header'"'"'s effective size (bss included), at offset 16
	size=$(od -An -t u8 -j 16 -N 8 arch/arm64/boot/Image | tr -d " ")
	printf "Image: %d bytes on disk, %d (0x%x) in memory\n" $(stat -c %s arch/arm64/boot/Image) $size $size
	find /out/modules -name "*.ko" | sed "s|/out/modules/||"
	echo "built $(make -s kernelrelease)"
'
ls -la "$OUT" "$OUT/firmware"
