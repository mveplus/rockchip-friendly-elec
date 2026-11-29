#!/usr/bin/env bash
# Run ON THE T6 as root: (re)apply nvme-boot-hook.cmd to boot.cmd on NVMe and eMMC.
# Uses boot.cmd.orig (Armbian's original, saved by migrate-to-nvme.sh) as the base.
set -euo pipefail
HOOK=${1:-/tmp/nvme-boot-hook.cmd}
EMMC=/dev/mmcblk0p1; NVME=${NVME:-/dev/nvme0n1p2}   # NVMe root is p2 (p1 = ESP) since 2026-11-29
mounts=()
mp_for() { local dev=$1 mp; mp=$(findmnt -nro TARGET -S "$dev" | head -1 || true)
  if [[ -z $mp ]]; then mp=$(mktemp -d); mount "$dev" "$mp"; mounts+=("$mp"); fi; echo "$mp"; }
trap 'for m in "${mounts[@]}"; do umount "$m"; rmdir "$m"; done' EXIT
for dev in $NVME $EMMC; do
  B=$(mp_for $dev)/boot
  [[ -f $B/boot.cmd.orig ]] || cp $B/boot.cmd $B/boot.cmd.orig
  { cat "$HOOK"; echo; cat $B/boot.cmd.orig; } > $B/boot.cmd
  mkimage -C none -A arm -T script -d $B/boot.cmd $B/boot.scr | grep -E 'Image Name|Data Size' | tr '\n' ' '; echo " <- $dev"
done
