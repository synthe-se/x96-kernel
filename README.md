# x96-kernel

Mainline Linux and a Buildroot system for the X96 Mini TV box (Amlogic S905W, 1 GB), built from
pinned and checked sources, and the tools to bring a box up to it: tried from RAM first, then
installed on an SD card or on the eMMC, then updated over SSH.

## What is in it

- **The kernel** (`bin/kernel.sh`): Linux 7.3 from kernel.org, `allnoconfig` + `board/linux.config`,
  the board's own device tree (`board/meson-gxl-s905w-x96-mini.dts`), built with LLVM.
- **Wi-Fi**: the SSV6051 has no driver in mainline. Armbian's (Paolo Sabatino's) goes into the tree
  as a module, pinned by commit and SHA-256, with the patches of `board/patches/` on top.
- **Video and HDMI**: the H.264 decoder (`meson-vdec`) with its firmware, and fixes to it and to
  the HDMI's content type, also in `board/patches/`.
- **The boot** (`boot/`): an initramfs with a static BusyBox that starts the system from the medium
  the bootloader loaded it from, or a rescue shell on telnet when asked (or when the system cannot
  start); a boot splash drawn by U-Boot as it is, a frame per HDMI mode.
- **The system** (`bin/system.sh`, `system/`): Buildroot with systemd, as a squashfs. Root by SSH
  key only, no password, no login prompt. A *product* (a directory with its own files, packages
  and programs) may be built on top of the board's system.

Nothing built is kept in the repository: outputs land in `build/`, sources and keys in
`$X96_HOME` (`~/x96-box` by default).

## What you need

- A Mac on Apple Silicon, or another arm64 host: the builds run in arm64 containers without
  emulation, and the scripts are written against macOS's tools.
- Docker, [`just`](https://github.com/casey/just), Python 3, `fastboot`; `rsvg-convert` for the
  splash.
- An X96 Mini with our bootloader on its eMMC: mainline U-Boot over the box's own BL2/BL30/BL31.
  Those are the vendor's and are not ours to publish, so the bootloader is not in this repository;
  `board/fip.sha256` is the sum of the one we use, `board/bootcmd.txt` what it runs.
- An Ethernet cable from the box straight to the Mac: the box answers at `192.168.2.77`
  (`X96_IP`), the Mac is expected at `192.168.2.2` (`X96_MAC_IP`).

## Using it

`just` lists the recipes. The usual path:

```sh
just kernel          # the kernel, the device tree, the modules, the firmware: build/linux
just boot            # the initramfs: build/initramfs.cpio.gz
just try             # both tried from RAM over fastboot (SD card out, USB cable in): nothing written
just on 'uname -a'   # a command on the box, as root

just image           # the system's squashfs: build/base (or `just image <product directory>`)
just sd              # the SD card's image: build/sd.img
just install         # the card written by the box itself from its rescue, then restarted on it
just update          # a running box brought up to what was built, over SSH
```

`just emmc` makes the eMMC the box's own medium, from a box running off its card. **What the eMMC
held (the vendor's Android) is lost**; its bootloader area, its `reserved` partition and its boot
partitions are kept first in `$X96_HOME/backups/`.

`just splash [picture]` makes the boot splash's frames (Synthèse's S, `board/splash.svg`, when no
picture is given), `just splash-try` tries one from RAM.

Each script says at its top what it does, what it writes and what it leaves alone.

## Licence

MIT (see `LICENCE`) for what is ours here; `board/splash.svg` is Synthèse's mark, there as the
default splash and not under that licence. The patches in `board/patches/` apply to Linux
and follow its licence (GPL-2.0); the device tree says its own in its first line.
