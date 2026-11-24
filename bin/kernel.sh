#!/usr/bin/env bash
# The X96 Mini's mainline kernel: Linux (pinned, checked against kernel.org's sums), our board's
# device tree, allnoconfig + board/linux.config, built with LLVM in an arm64 Alpine (the build
# host's architecture: no emulation).
# Sources and build stay off the repo, in $X96_HOME/src and a Docker volume; the outputs land in
# build/linux: Image, the device tree, .config.
# Usage: bin/kernel.sh
set -euo pipefail
. "$(dirname "$0")/docker.sh"

REPO="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=7.3.5
SRC="${X96_HOME:-$HOME/x96-box}/src"
OUT="$REPO/build/linux"
VOLUME=x96-linux-$VERSION
DTB=meson-gxl-s905w-x96-mini
ALPINE=alpine:3.24.3

mkdir -p "$SRC" "$OUT"
tarball="$SRC/linux-$VERSION.tar.xz"
[ -f "$tarball" ] || curl -sfL "https://cdn.kernel.org/pub/linux/kernel/v${VERSION%%.*}.x/linux-$VERSION.tar.xz" -o "$tarball"
curl -sfL "https://cdn.kernel.org/pub/linux/kernel/v${VERSION%%.*}.x/sha256sums.asc" | grep " linux-$VERSION.tar.xz$" |
	(cd "$SRC" && shasum -a 256 -c -)

docker volume create "$VOLUME" >/dev/null
docker run --rm --platform linux/arm64 -v "$VOLUME:/build" -v "$SRC:/src:ro" -v "$REPO/board:/board:ro" -v "$OUT:/out" \
	"$ALPINE" sh -euc '
	set -o pipefail
	apk add -q build-base clang lld llvm bison flex bc perl findutils linux-headers openssl-dev elfutils-dev python3 xz patch
	cd /build
	if [ ! -f .x96-tree ]; then
		tar xJf /src/linux-'"$VERSION"'.tar.xz --strip-components=1
		echo "dtb-\$(CONFIG_ARCH_MESON) += '"$DTB"'.dtb" >>arch/arm64/boot/dts/amlogic/Makefile
		touch .x96-tree
	fi
	cp /board/'"$DTB"'.dts arch/arm64/boot/dts/amlogic/
	m="make ARCH=arm64 LLVM=1 -j$(nproc)"
	$m KCONFIG_ALLCONFIG=/board/linux.config allnoconfig 2>&1 | tee config.log
	# the file must have been taken whole: a symbol kconfig dropped is a silent difference
	missing=$(grep -E "^CONFIG_[A-Za-z0-9_]+=" /board/linux.config | while read -r l; do
		case "$l" in *=n) grep -qx "# ${l%=n} is not set" .config || ! grep -q "^${l%=n}=" .config || echo "$l" ;; *) grep -qx "$l" .config || echo "$l" ;; esac
	done)
	[ -z "$missing" ] || { echo "not taken by kconfig:"; echo "$missing"; exit 1; } >&2
	# the whole build is shown (run.log keeps it); a warning, ours or the kernel'"'"'s, stops it all the same
	$m Image amlogic/'"$DTB"'.dtb 2>&1 | tee build.log
	if grep -E "warning:|Warning" build.log; then echo "warnings in the build (above)" >&2; exit 1; fi
	cp arch/arm64/boot/Image arch/arm64/boot/dts/amlogic/'"$DTB"'.dtb .config System.map /out/
	# what booti needs: the Image header'"'"'s effective size (bss included), at offset 16
	size=$(od -An -t u8 -j 16 -N 8 arch/arm64/boot/Image | tr -d " ")
	printf "Image: %d bytes on disk, %d (0x%x) in memory\n" $(stat -c %s arch/arm64/boot/Image) $size $size
	echo "built $(make -s kernelrelease)"
'
ls -la "$OUT"
