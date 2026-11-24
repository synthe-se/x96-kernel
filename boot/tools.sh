#!/usr/bin/env bash
# The bring-up initramfs's tools, built here from their sources, static, for the X96's arm64:
# BusyBox (a shell, its userland, telnetd, udhcpc). Source pinned by version and SHA-256 (the one
# busybox.net publishes beside it); nothing built is kept in the repo.
# Needs Docker (an arm64 Alpine: the build host's architecture, no emulation).
# Usage: boot/tools.sh <out dir>     → <out>/busybox
set -euo pipefail

OUT="$(mkdir -p "$1" && cd "$1" && pwd)"
SRC="${X96_HOME:-$HOME/x96-box}/src"
BUSYBOX=1.38.0
BUSYBOX_SHA256=34f9ea6ff8636f2c9241153b9114eefa9e65674a45318ae1ef95bb5f31c53bb2
ALPINE=alpine:3.24.3
. "$(dirname "$0")/../bin/docker.sh"

mkdir -p "$SRC"
tarball="$SRC/busybox-$BUSYBOX.tar.bz2"
[ -f "$tarball" ] || curl -sfL "https://busybox.net/downloads/busybox-$BUSYBOX.tar.bz2" -o "$tarball"
echo "$BUSYBOX_SHA256  $tarball" | shasum -a 256 -c -

# defconfig, static; tc goes (it wants the CBQ headers Linux no longer has)
docker run --rm --platform linux/arm64 -v "$SRC:/src:ro" -v "$OUT:/out" "$ALPINE" sh -euc '
	set -o pipefail
	apk add -q build-base linux-headers bzip2 perl
	mkdir /b && cd /b && tar xjf /src/busybox-'"$BUSYBOX"'.tar.bz2 --strip-components=1
	make defconfig
	sed -i -e "s/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/" -e "s/^CONFIG_TC=y/# CONFIG_TC is not set/" .config
	make oldconfig </dev/null
	grep -qx CONFIG_STATIC=y .config
	make -j$(nproc) busybox 2>&1
	strip busybox
	cp busybox /out/busybox
	file /out/busybox 2>/dev/null || true
	echo "applets: $(./busybox --list | wc -l)"
'
ls -la "$OUT"
