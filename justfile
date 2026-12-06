# The X96 Mini's recipes: its mainline kernel, its boot, its trial from RAM.

# What can be done.
default:
    @just --list --unsorted

# The kernel and the device tree: build/linux.
kernel:
    bin/kernel.sh

# The initramfs's static tools (once): build/tools.
tools:
    boot/tools.sh build/tools

# The bring-up initramfs: build/initramfs.cpio.gz (the box at X96_IP, 192.168.2.77, on a cable to this Mac).
boot:
    #!/usr/bin/env bash
    set -euo pipefail
    [ -x build/tools/busybox ] || just tools
    python3 -I boot/initramfs.py build/tools "${X96_IP:-192.168.2.77}/24" build/initramfs.cpio.gz build/linux/firmware

# The kernel and the initramfs tried from RAM (SD card out, USB cable in): the box untouched.
try:
    bin/try.sh

# A command on the box, as root.
on +command:
    bin/console.sh "{{command}}"

# The system's squashfs from Buildroot: build/<product>/rootfs.squashfs (none: build/base).
image *product:
    bin/system.sh {{product}}

# The boot splash, a picture (SVG, PNG; Synthèse's S if none is given) centred on a ground, `height` of the screen's high, a frame per HDMI mode: build/splash (for sd, update).
splash picture="board/splash.svg" ground="#151a21" height="0.5":
    python3 -I boot/splash.py "{{picture}}" build/splash --ground="{{ground}}" --height="{{height}}"

# The boot splash tried from RAM (SD card out, USB cable in): the box and the card untouched.
splash-try mode="780x438":
    bin/splash-try.sh {{mode}}

# The SD card's image: boot partition (what U-Boot loads) + data partition (the system): build/sd.img.
sd name="base":
    bin/sd.sh {{name}}

# The SD card written by the box from its rescue (`just try`, then the card in), read back, the box restarted on it.
install:
    bin/install.sh

# The eMMC made the box's own medium, from a box running off its card (`just sd`'s image): our bootloader, the card's layout and system; without a card the box then starts on its eMMC.
emmc:
    bin/emmc.sh

# A running box brought up to what was built, over SSH, then restarted: `just update <name>`.
update name="base":
    bin/update.sh {{name}}
