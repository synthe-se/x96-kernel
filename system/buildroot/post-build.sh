#!/bin/sh
# What the overlay cannot say: who may come in, the journal kept on the data partition, the names
# OpenSSH uses, the units enabled. $1 is the target's root; bin/system.sh mounts the SSH keys
# allowed in at /authorized_keys, the product's files (if any) at /staging, and what its
# build-target.sh built against the box's libraries at /target-staging (empty on the first pass).
set -eu
root=$1
# Buildroot keeps its target from one build to the next, and copies the overlay over it: a file
# this repository or the product no longer has would stay in every image. What the last build laid
# there and this one does not is removed first
laid=$BASE_DIR/x96-files
{
	cd /x96/system/rootfs && find . -type f -o -type l
	cd /staging && find . -type f -o -type l
	cd /target-staging && find . -type f -o -type l
} | sort -u >"$laid.new"
[ ! -s "$laid" ] || comm -23 "$laid" "$laid.new" | while read -r gone; do rm -f "$root/$gone"; done
mv "$laid.new" "$laid"
find "$root/etc/systemd/system" -depth -type d -empty -delete
# the product's own files over the board's
cp -a /staging/. "$root/"
cp -a /target-staging/. "$root/"
# the kernel's modules and the firmware they load (bin/kernel.sh's build/linux), as built last
rm -rf "$root/lib/modules"
mkdir -p "$root/lib/modules" "$root/lib/firmware"
cp -a /x96/build/linux/modules/lib/modules/. "$root/lib/modules/"
cp -R /x96/build/linux/firmware/. "$root/lib/firmware/"
# who may come in
install -m 0644 /authorized_keys "$root/etc/ssh/authorized_keys"
# one known board: no table of the world's hardware
rm -f "$root/usr/lib/udev/hwdb.bin"
rm -rf "$root/usr/lib/udev/hwdb.d"
# the initramfs gives a root that writes (a tmpfs over the system): nothing remounts it
sed -i '\|^/dev/root|d' "$root/etc/fstab"
# every name is asked of the box's own resolver (name.local included)
ln -sf ../run/systemd/resolve/stub-resolv.conf "$root/etc/resolv.conf"
# systemd already starts dbus-daemon as its user: asked again, it fails to drop groups and warns
sed -i '/<user>dbus<\/user>/d' "$root/usr/share/dbus-1/system.conf"
# the journal on the data partition, kept across power cuts (the initramfs makes the directory)
mkdir -p "$root/var/log"
rm -rf "$root/var/log/journal"
ln -s /data/x96/journal "$root/var/log/journal"
ln -sf /dev/null "$root/etc/tmpfiles.d/journal-nocow.conf"
# OpenSSH: ours in a drop-in, the host key made on the box
grep -q '^Include /etc/ssh/sshd_config.d/' "$root/etc/ssh/sshd_config" ||
	sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' "$root/etc/ssh/sshd_config"
rm -f "$root"/etc/ssh/ssh_host_*
"$HOST_DIR/bin/systemctl" --root="$root" set-default multi-user.target
"$HOST_DIR/bin/systemctl" --root="$root" mask systemd-firstboot
# nothing reads these on the box: the root is the initramfs's and never remounted, no program
# speaks FUSE, no module asks for a device node made ahead of it
for unit in sys-kernel-debug.mount sys-kernel-tracing.mount sys-fs-fuse-connections.mount modprobe@.service \
	systemd-remount-fs.service systemd-network-generator.service systemd-pcrphase.service \
	systemd-tmpfiles-setup-dev-early.service systemd-tmpfiles-setup-dev.service; do
	ln -sf /dev/null "$root/etc/systemd/system/$unit"
done
# what runs is said as a preset: Buildroot's `preset-all` comes after this script and would undo an
# `enable`. The product's word comes first, the first word wins
{
	[ ! -s /staging/usr/lib/systemd/system-preset/00-product.preset ] || cat /staging/usr/lib/systemd/system-preset/00-product.preset
	cat <<PRESET
enable systemd-networkd.service
enable systemd-resolved.service
enable systemd-timesyncd.service
enable sshd.service
enable x96-ssh-key.service
# no login prompt, no network file systems
disable getty@.service
disable serial-getty@.service
disable remote-fs.target
PRESET
} >"$root/usr/lib/systemd/system-preset/10-x96.preset"
# the clock's floor: never before this image was made
touch "$root/usr/lib/clock-epoch"
