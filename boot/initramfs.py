#!/usr/bin/env python3
"""The initramfs (newc cpio, gzip, reproducible), static BusyBox: it starts the system from the
data partition (a squashfs under a tmpfs) of the medium the bootloader loaded it from, the SD card
or the eMMC. Asked for a rescue (x96.rescue on the command
line), or when the system cannot start: Ethernet at the address given (a direct cable to the
Mac), a root shell on telnet 2323, and on the TV what the box sees of itself; the rescue writes
nothing.

The Wi-Fi's law (regulatory.db and its signature, from the firmware dir) rides along: cfg80211 is
built in and reads it before the system is there.

usage: initramfs.py <tools dir (busybox)> <address/prefix> <out.cpio.gz> [firmware dir]
"""
import gzip
import os
import sys

INIT = r"""#!/bin/busybox sh
/bin/busybox --install -s /bin
export PATH=/bin
mkdir -p /proc /sys /dev /tmp /run
mount -t proc proc /proc
mount -t sysfs sys /sys
mount -t devtmpfs dev /dev
say() { echo "x96: $*" > /dev/kmsg; echo "x96: $*" > /dev/tty0 2>/dev/null; }

# The rescue: Ethernet at @ADDR@ (a direct cable to the Mac), a root shell on telnet 2323 and on
# the TV, and what the box sees of itself. Asked for (x96.rescue), or what is left when the system
# cannot start.
rescue() {
  say "rescue: $*"
  mkdir -p /dev/pts && mount -t devpts devpts /dev/pts
  hostname x96-rescue
  for i in $(seq 1 20); do [ -e /sys/class/net/eth0 ] && break; sleep 0.5; done
  ip link set lo up
  ip addr add @ADDR@ dev eth0 && ip link set eth0 up
  telnetd -l /bin/sh -p 2323
  say "eth0 @ADDR@, telnet 2323"
  ( while true; do setsid -c sh </dev/tty1 >/dev/tty1 2>&1; sleep 1; done ) &
  sleep 8
  {
    echo "== $(cut -d' ' -f1 /proc/uptime) s"
    echo "cpu: $(grep -c ^processor /proc/cpuinfo), $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null || echo 'no cpufreq') kHz"
    echo "mem: $(grep MemTotal /proc/meminfo)"
    echo "eth0: carrier $(cat /sys/class/net/eth0/carrier 2>/dev/null), $(cat /sys/class/net/eth0/address 2>/dev/null)"
    for b in /sys/block/mmcblk*; do [ -e "$b" ] && echo "$(basename $b): $(cat $b/device/type) $(cat $b/device/name) $(( $(cat $b/size) / 2048 )) MiB"; done
    for d in /sys/bus/usb/devices/*; do [ -e "$d/idVendor" ] && echo "usb $(basename $d): $(cat $d/idVendor):$(cat $d/idProduct) $(cat $d/product 2>/dev/null)"; done
    for c in /sys/class/drm/card*-*; do [ -e "$c/status" ] && echo "$(basename $c): $(cat $c/status) $(head -1 $c/modes 2>/dev/null)"; done
    for s in /sys/bus/sdio/devices/*; do [ -e "$s/vendor" ] && echo "sdio $(basename $s): $(cat $s/vendor):$(cat $s/device)"; done
  } > /tmp/state 2>&1
  cat /tmp/state > /dev/tty0
  while read -r l; do echo "x96: $l" > /dev/kmsg; done < /tmp/state
  while true; do sleep 3600; done
}

say "initramfs up, $(uname -r)"
grep -qw x96.rescue /proc/cmdline && rescue "asked for"

# The system: the data partition (label x96-data), its squashfs read-only under a tmpfs that takes
# the writes; the data partition stays mounted at /data. Nothing here writes the medium but the
# directories the system keeps there.
# A box may carry the label twice, on its eMMC and on an SD card in the slot: the bootloader that
# tries both (the card first) says where it loaded this from (x96.boot=mmcblkN, its `mmc N`: the
# board's device tree numbers them alike), and the system is that medium's. A bootloader that
# knows one medium says nothing: the first partition with the label, as there is one.
boot=""
for w in $(cat /proc/cmdline); do case "$w" in x96.boot=*) boot=${w#x96.boot=} ;; esac; done
dev=""
for i in $(seq 1 50); do
  if [ -n "$boot" ]; then
    for p in /dev/"$boot"p*; do
      [ -b "$p" ] && blkid "$p" 2>/dev/null | grep -q 'LABEL="x96-data"' && dev=$p && break
    done
  else
    dev=$(findfs LABEL=x96-data 2>/dev/null)
  fi
  [ -n "$dev" ] && break
  sleep 0.1
done
# the medium named carries no system: another's, rather than none
[ -n "$dev" ] || dev=$(findfs LABEL=x96-data 2>/dev/null)
[ -n "$dev" ] || rescue "no partition labelled x96-data"
mkdir -p /data /lower /rw /newroot
mount -t ext4 -o noatime "$dev" /data || rescue "$dev does not mount"
[ -s /data/system/rootfs.squashfs ] || rescue "no /data/system/rootfs.squashfs on $dev"
mount -t squashfs -o ro,loop /data/system/rootfs.squashfs /lower || rescue "the squashfs does not mount"
mount -t tmpfs -o mode=0755,size=256M tmpfs /rw && mkdir -p /rw/upper /rw/work
mount -t overlay overlay -o lowerdir=/lower,upperdir=/rw/upper,workdir=/rw/work /newroot || rescue "no overlay"
mkdir -p /data/x96/journal /data/x96/ssh && chmod 700 /data/x96/ssh
mkdir -p /newroot/data
mount --move /data /newroot/data
for m in dev proc sys; do mount --move /$m /newroot/$m; done
say "system from $dev"
exec switch_root /newroot /sbin/init
"""


class Cpio:
    """newc, every entry owned by root, time 0: the same inputs give the same bytes."""

    def __init__(self):
        self.out = bytearray()
        self.ino = 1

    def add(self, name, mode, data=b""):
        fields = (self.ino, mode, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(name) + 1, 0)
        self.ino += 1
        self.out += ("070701" + "".join(f"{v:08X}" for v in fields)).encode()
        self.out += name.encode() + b"\0"
        self.out += b"\0" * (-len(self.out) % 4)
        self.out += data
        self.out += b"\0" * (-len(self.out) % 4)

    def dir(self, name):
        self.add(name, 0o040755)

    def file(self, name, data, mode=0o644):
        self.add(name, 0o100000 | mode, data)

    def node(self, name, mode, major, minor):
        fields = (self.ino, mode, 0, 0, 1, 0, 0, 0, 0, major, minor, len(name) + 1, 0)
        self.ino += 1
        self.out += ("070701" + "".join(f"{v:08X}" for v in fields)).encode()
        self.out += name.encode() + b"\0"
        self.out += b"\0" * (-len(self.out) % 4)

    def bytes(self):
        self.add("TRAILER!!!", 0)
        return bytes(self.out)


def main():
    tools, addr, out = sys.argv[1], sys.argv[2], sys.argv[3]
    busybox = open(os.path.join(tools, "busybox"), "rb").read()
    c = Cpio()
    for d in ("bin", "dev", "proc", "sys", "tmp", "run", "etc"):
        c.dir(d)
    # the console before devtmpfs is mounted: the kernel opens it for /init's output
    c.node("dev/console", 0o020600, 5, 1)
    c.file("bin/busybox", busybox, 0o755)
    c.file("init", INIT.replace("@ADDR@", addr).encode(), 0o755)
    c.file("etc/passwd", b"root:x:0:0:root:/:/bin/sh\n")
    c.file("etc/group", b"root:x:0:\n")
    if len(sys.argv) > 4:
        for d in ("lib", "lib/firmware"):
            c.dir(d)
        for name in ("regulatory.db", "regulatory.db.p7s"):
            c.file("lib/firmware/" + name, open(os.path.join(sys.argv[4], name), "rb").read())
    data = c.bytes()
    with open(out, "wb") as f:
        f.write(gzip.compress(data, compresslevel=9, mtime=0))
    print(f"{out}: {len(data)} bytes of cpio, {os.path.getsize(out)} gzipped")


if __name__ == "__main__":
    main()
