#!/usr/bin/env bash
# The box's system, from Buildroot (system/buildroot/base_defconfig, then a product's own
# `defconfig`), as a squashfs. Built in an arm64 Debian (the build host's architecture), in Docker
# volumes, one per set of packages; the sources are pinned and checked. The whole build is shown
# (run.log keeps it).
# A product is a directory: `rootfs/` (its files, laid out as the box's root), `build.sh <root>`
# (builds its programs on this machine and lays them under <root>), `defconfig` (packages beyond
# the board's), `users.table` (its users, Buildroot's makeusers format). None given: the board's
# system alone.
# A product may also have `build-target.sh <root>`: what must be built against the box's own
# libraries (Mesa, GStreamer, ALSA). It runs here, in the build's container, once the packages are
# built: Buildroot's cross gcc as linker, its pkg-config (the staging's .pc), Rust's latest stable
# (rustup, kept in a volume), cargo's target directory in another; the product's repository is
# mounted read-only at /repo, the product at /repo/<its path>. What it lays under <root> goes into
# the image, from a second pass of make (the target's files and the squashfs, nothing rebuilt).
# Who may come in by SSH: $X96_HOME/keys/authorized_keys (made from ~/.ssh/id_ed25519.pub at first).
# Out: build/<name>/rootfs.squashfs (name: the product directory's, or `base`).
# Usage: bin/system.sh [product directory]
set -euo pipefail
. "$(dirname "$0")/docker.sh"

REPO="$(cd "$(dirname "$0")/.." && pwd)"
HOME_DIR="${X96_HOME:-$HOME/x96-box}"
SRC="$HOME_DIR/src"
VERSION=2026.11-rc2
# the sum published beside it, in buildroot-$VERSION.tar.xz.sign (signed by Peter Korsgaard)
SHA256=bd0db098e09c476a6d11007f5d8485afbade40ce6d290ceb13c3c4874b577cb6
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

# one tree per Buildroot and set of packages (a tree built by another Buildroot is not taken
# up: its objects are that version's); the downloads shared
sum=$({ echo "buildroot $VERSION"; grep -v "^BR2_ROOTFS_USERS_TABLES=" "$OUT/defconfig"; } | shasum -a 256 | cut -c1-12)
# Docker must have room for a tree (8 to 9 GB) and its copy: checked before, not found out after
avail=$(df -g "$HOME" | awk 'NR==2{print $4}')
[ "$avail" -ge 20 ] || { echo "$avail GB free on this Mac: a Buildroot tree needs 20" >&2; exit 1; }
# a new set that only adds to the last one starts from a copy of its tree: Buildroot builds what is
# added and nothing else; a set that drops a line, or another Buildroot, starts afresh (Buildroot
# cannot take a package out)
tree="x96-buildroot-$sum"
last="$HOME_DIR/buildroot-last"
if ! docker volume inspect "$tree" >/dev/null 2>&1; then
	docker volume create "$tree" >/dev/null
	if [ -s "$last" ] && [ -s "$last.defconfig" ] && [ "$(cat "$last.version" 2>/dev/null)" = "$VERSION" ] &&
		docker volume inspect "$(cat "$last")" >/dev/null 2>&1 &&
		[ -z "$(grep -vxF -f "$OUT/defconfig" "$last.defconfig" | grep -E '^(BR2_|# BR2_)' || true)" ]; then
		echo "$tree: from a copy of $(cat "$last") (this set only adds to it)"
		docker run --rm -v "$(cat "$last"):/from:ro" -v "$tree:/to" alpine:3.24.4 cp -a /from/. /to/
		# one tree kept, not two: each is several GB of a disk that is the Mac's
		docker volume rm "$(cat "$last")" >/dev/null
	fi
fi
echo "$tree" >"$last"
echo "$VERSION" >"$last.version"
grep -v '^BR2_ROOTFS_USERS_TABLES=' "$OUT/defconfig" >"$last.defconfig"
docker volume create x96-buildroot-dl >/dev/null
# what is built against the box's libraries: the product's repository, read-only
rm -rf "$OUT/target-staging"
mkdir -p "$OUT/target-staging"
TARGET_BUILD=()
if [ -n "$PRODUCT" ] && [ -x "$PRODUCT/build-target.sh" ]; then
	top=$(git -C "$PRODUCT" rev-parse --show-toplevel)
	docker volume create x96-rust >/dev/null
	docker volume create x96-cargo-target >/dev/null
	TARGET_BUILD=(-v "$top:/repo:ro" -v x96-rust:/rust -v x96-cargo-target:/cargo-target
		-e PRODUCT_DIR="/repo/${PRODUCT#"$top"/}")
fi
docker run --rm --platform linux/arm64 -v "$tree:/build" -v x96-buildroot-dl:/dl -v "$SRC:/src:ro" \
	-v "$REPO:/x96:ro" -v "$OUT:/out" -v "$OUT/staging:/staging:ro" -v "$KEYS:/authorized_keys:ro" \
	-v "$OUT/target-staging:/target-staging" ${TARGET_BUILD[@]+"${TARGET_BUILD[@]}"} \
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
	if [ -n "${PRODUCT_DIR:-}" ]; then
		# Rust: rustup-init checked against the sum published beside it, the toolchain the
		# product names (rust-toolchain.toml), all of it kept in /rust
		export RUSTUP_HOME=/rust/rustup CARGO_HOME=/rust/cargo PATH=/rust/cargo/bin:$PATH
		if [ ! -x /rust/cargo/bin/rustup ]; then
			u=https://static.rust-lang.org/rustup/dist/aarch64-unknown-linux-gnu/rustup-init
			curl -sSfL "$u" -o /tmp/rustup-init
			echo "$(curl -sSfL "$u.sha256" | cut -d" " -f1)  /tmp/rustup-init" | sha256sum -c -
			chmod +x /tmp/rustup-init
			/tmp/rustup-init -y --no-modify-path --profile minimal --default-toolchain none
		fi
		rustup self update
		h=/build/out/host/bin/aarch64-buildroot-linux-gnu
		export CARGO_TARGET_DIR=/cargo-target \
			CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=$h-gcc \
			CC_aarch64_unknown_linux_gnu=$h-gcc CXX_aarch64_unknown_linux_gnu=$h-g++ \
			AR_aarch64_unknown_linux_gnu=$h-ar \
			PKG_CONFIG_aarch64_unknown_linux_gnu=/build/out/host/bin/pkg-config
		cd "$PRODUCT_DIR"
		rustup toolchain install
		"$PRODUCT_DIR/build-target.sh" /target-staging
		cd /build/buildroot-$VERSION
		# its files into the target, the squashfs made again
		$m 2>&1 | tee -a /build/make.log
	fi
	cp /build/out/images/rootfs.squashfs /out/
	cp /build/out/.config /out/buildroot.config
	date; du -sh /build/out/target; ls -la /out/rootfs.squashfs
'
echo "$NAME: $OUT/rootfs.squashfs"
