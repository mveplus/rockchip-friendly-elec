#!/usr/bin/env bash
# Run ON THE T6 as root. Clones the running eMMC Armbian onto the NVMe (ext4),
# marks it primary, and installs the nvme-primary hook into both boot scripts.
# eMMC stays a complete, bootable fallback. WIPES /dev/nvme0n1.
# NOTE (2026-11-29): this creates the ORIGINAL one-partition layout (root = p1). The board now uses
# p1 = ESP + p2 = root with GRUB (docs/boot-process.md); the hook expects nvme_root=0:2. Adjust before reuse.
set -euo pipefail

NV=/dev/nvme0n1
PART=${NV}p1
MNT=/mnt/nvme
HOOK=${1:-/tmp/nvme-boot-hook.cmd}
ARM64_ROOT=B921B045-1DF0-41C3-AF44-4C6F280D3FAE

[[ $EUID -eq 0 ]] || { echo "run as root"; exit 1; }
[[ -b $NV && -f $HOOK ]] || { echo "missing $NV or $HOOK"; exit 1; }
if findmnt -rno SOURCE | grep -q "^$NV"; then echo "$NV is mounted, aborting"; exit 1; fi
command -v rsync >/dev/null || apt-get install -y rsync

echo "== wiping $NV"
wipefs -a ${NV}p* 2>/dev/null || true
wipefs -a $NV
printf 'label: gpt\nstart=32768, type=%s, name=armbian-nvme\n' $ARM64_ROOT | sfdisk -q $NV
udevadm settle
mkfs.ext4 -q -F -L armbi_nvme $PART
UUID=$(blkid -s UUID -o value $PART)

echo "== copying system"
mkdir -p $MNT
mount $PART $MNT
rsync -aAXHx --numeric-ids --info=progress2 / $MNT/

echo "== pointing NVMe copy at UUID=$UUID"
OLD=$(findmnt -no UUID /)
sed -i "s/UUID=$OLD/UUID=$UUID/" $MNT/etc/fstab
sed -i "s/^rootdev=.*/rootdev=UUID=$UUID/" $MNT/boot/armbianEnv.txt
touch $MNT/boot/.nvme-primary

echo "== installing hook into boot.cmd (eMMC + NVMe)"
for B in /boot $MNT/boot; do
  if ! grep -q 'nvme-primary hook' $B/boot.cmd; then
    cp $B/boot.cmd $B/boot.cmd.orig
    { cat "$HOOK"; echo; cat $B/boot.cmd.orig; } > $B/boot.cmd
  fi
  mkimage -C none -A arm -T script -d $B/boot.cmd $B/boot.scr >/dev/null
done

grep -H rootdev /boot/armbianEnv.txt $MNT/boot/armbianEnv.txt
grep -HP '\s/\s' /etc/fstab $MNT/etc/fstab
umount $MNT
echo "Done. Reboot: it should come up with / on $PART."
