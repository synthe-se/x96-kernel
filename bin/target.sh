#!/usr/bin/env bash
# What a product builds against the box's own libraries (its build-target.sh), alone: in the
# Buildroot tree bin/system.sh last built (its cross gcc, its pkg-config, the same Rust and cargo
# volumes), without Buildroot's make nor the squashfs. Seconds when little changed, for trying a
# program on the box; an image still comes from bin/system.sh.
# Out: build/<name>/target-staging. Usage: bin/target.sh <product directory>
set -euo pipefail
. "$(dirname "$0")/docker.sh"

REPO="$(cd "$(dirname "$0")/.." && pwd)"
HOME_DIR="${X96_HOME:-$HOME/x96-box}"
PRODUCT="$(cd "${1:?usage: bin/target.sh <product directory>}" && pwd)"
[ -x "$PRODUCT/build-target.sh" ] || { echo "$PRODUCT has no build-target.sh" >&2; exit 1; }
OUT="$REPO/build/$(basename "$PRODUCT")"
tree=$(cat "$HOME_DIR/buildroot-last" 2>/dev/null) || { echo "no Buildroot tree yet: bin/system.sh first" >&2; exit 1; }
VERSION=$(cat "$HOME_DIR/buildroot-last.version")
top=$(git -C "$PRODUCT" rev-parse --show-toplevel)
mkdir -p "$OUT/target-staging"
docker run --rm --platform linux/arm64 -v "$tree:/build:ro" -v "$top:/repo:ro" \
	-v x96-rust:/rust -v x96-cargo-target:/cargo-target -v "$OUT/target-staging:/target-staging" \
	-e PRODUCT_DIR="/repo/${PRODUCT#"$top"/}" -e VERSION="$VERSION" debian:trixie bash -euo pipefail -c '
	# a crate not fetched yet comes over HTTPS
	apt-get -qq update && DEBIAN_FRONTEND=noninteractive apt-get -qq install -y --no-install-recommends ca-certificates >/dev/null
	export RUSTUP_HOME=/rust/rustup CARGO_HOME=/rust/cargo PATH=/rust/cargo/bin:$PATH
	h=/build/out/host/bin/aarch64-buildroot-linux-gnu
	export CARGO_TARGET_DIR=/cargo-target \
		CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=$h-gcc \
		CC_aarch64_unknown_linux_gnu=$h-gcc CXX_aarch64_unknown_linux_gnu=$h-g++ \
		AR_aarch64_unknown_linux_gnu=$h-ar \
		PKG_CONFIG_aarch64_unknown_linux_gnu=/build/out/host/bin/pkg-config
	cd "$PRODUCT_DIR"
	"$PRODUCT_DIR/build-target.sh" /target-staging
'
ls -la "$OUT/target-staging/usr/local/bin"
