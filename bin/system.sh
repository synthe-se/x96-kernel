#!/usr/bin/env bash
# The box's system, from Buildroot (system/buildroot/base_defconfig, then a product's own
# `defconfig`), as a squashfs. Built in an arm64 Debian (the build host's architecture), in Docker
# volumes, one per set of packages; the sources are pinned and checked. The whole build is shown
# (run.log keeps it).
# A product is a directory: `rootfs/` (its files, laid out as the box's root), `build.sh <root>`
# (builds its programs on this machine and lays them under <root>), `defconfig` (packages beyond
# the board's), `users.table` (its users, Buildroot's makeusers format). None given: the board's
# system alone.
# Who may come in by SSH: $X96_HOME/keys/authorized_keys (made from ~/.ssh/id_ed25519.pub at first).
# Out: build/<name>/rootfs.squashfs (name: the product directory's, or `base`).
# Usage: bin/system.sh [product directory]
set -euo pipefail
. "$(dirname "$0")/docker.sh"

REPO="$(cd "$(dirname "$0")/.." && pwd)"
HOME_DIR="${X96_HOME:-$HOME/x96-box}"
SRC="$HOME_DIR/src"
VERSION=2026.11-rc1
SHA256=db0b851ad3e59e05e9bf09497211fa8510fa77c6b8774948a011838c8c584942
PRODUCT=""
NAME=base
if [ -n "${1:-}" ]; then
	PRODUCT="$(cd "$1" && pwd)"
	NAME=$(basename "$PRODUCT")
fi
OUT="$REPO/build/$NAME"
KEYS="$HOME_DIR/keys/authorized_keys"
if [ ! -s "$KEYS" ]; then
	mkdir -p "$(dirname "$KEYS")"
	cp "$HOME/.ssh/id_ed25519.pub" "$KEYS"
fi

mkdir -p "$SRC"
tarball="$SRC/buildroot-$VERSION.tar.xz"
[ -f "$tarball" ] || curl -sfL "https://buildroot.org/downloads/buildroot-$VERSION.tar.xz" -o "$tarball"
echo "$SHA256  $tarball" | shasum -a 256 -c -

# the product's files, and what its build on this machine adds to them
rm -rf "$OUT/staging"
mkdir -p "$OUT/staging"
if [ -n "$PRODUCT" ]; then
	[ ! -d "$PRODUCT/rootfs" ] || cp -R "$PRODUCT/rootfs/." "$OUT/staging/"
	[ ! -x "$PRODUCT/build.sh" ] || "$PRODUCT/build.sh" "$OUT/staging"
fi
cat "$REPO/system/buildroot/base_defconfig" >"$OUT/defconfig"
[ -z "$PRODUCT" ] || [ ! -s "$PRODUCT/defconfig" ] || cat "$PRODUCT/defconfig" >>"$OUT/defconfig"
rm -f "$OUT/users.table"
if [ -n "$PRODUCT" ] && [ -s "$PRODUCT/users.table" ]; then
	cp "$PRODUCT/users.table" "$OUT/users.table"
	echo 'BR2_ROOTFS_USERS_TABLES="/out/users.table"' >>"$OUT/defconfig"
fi

# one tree per set of packages; the downloads shared
sum=$(grep -v "^BR2_ROOTFS_USERS_TABLES=" "$OUT/defconfig" | shasum -a 256 | cut -c1-12)
docker volume create "x96-buildroot-$sum" >/dev/null
docker volume create x96-buildroot-dl >/dev/null
docker run --rm --platform linux/arm64 -v "x96-buildroot-$sum:/build" -v x96-buildroot-dl:/dl -v "$SRC:/src:ro" \
	-v "$REPO:/x96:ro" -v "$OUT:/out" -v "$OUT/staging:/staging:ro" -v "$KEYS:/authorized_keys:ro" \
	-e VERSION="$VERSION" debian:trixie bash -euo pipefail -c '
	export DEBIAN_FRONTEND=noninteractive FORCE_UNSAFE_CONFIGURE=1 BR2_DL_DIR=/dl
	apt-get -qq update
	apt-get -qq install -y --no-install-recommends build-essential file wget cpio unzip rsync bc python3 perl \
		git curl cmake pkg-config ca-certificates xz-utils bzip2
	cd /build
	[ -d buildroot-$VERSION ] || tar xJf /src/buildroot-$VERSION.tar.xz
	cd buildroot-$VERSION
	m="make O=/build/out"
	$m BR2_DEFCONFIG=/out/defconfig defconfig
	# the file must have been taken whole, as the kernel'"'"'s
	missing=$(grep -E "^BR2_[A-Za-z0-9_]+=" /out/defconfig | while read -r l; do grep -qx "$l" /build/out/.config || echo "$l"; done)
	[ -z "$missing" ] || { echo "not taken by kconfig:"; echo "$missing"; exit 1; } >&2
	date
	$m 2>&1 | tee /build/make.log
	cp /build/out/images/rootfs.squashfs /out/
	cp /build/out/.config /out/buildroot.config
	date; du -sh /build/out/target; ls -la /out/rootfs.squashfs
'
echo "$NAME: $OUT/rootfs.squashfs"
