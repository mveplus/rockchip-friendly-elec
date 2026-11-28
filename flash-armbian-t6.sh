#!/usr/bin/env bash
# Flash Armbian Debian 13 (trixie, vendor 6.1 kernel) to the NanoPC-T6 eMMC over USB (Maskrom).
# WARNING: overwrites the whole eMMC.
set -euo pipefail

DIR="$HOME/Downloads/nanopc-t6-armbian"
IMG="$DIR/Armbian_26.11.3_Friendlyelec-rk3588_trixie_vendor_6.1.172_minimal.img"
RKBIN="$DIR/rkbin"
LOADER="$RKBIN/rk3588_loader_v1.24.114.bin"

[[ -f "$IMG" ]] || { echo "missing image: $IMG"; exit 1; }

# 1. Build the Maskrom USB loader from Rockchip's official rkbin blobs (one-off).
if [[ ! -f "$LOADER" ]]; then
  (cd "$RKBIN" && chmod +x tools/boot_merger && ./tools/boot_merger RKBOOT/RK3588MINIALL.ini)
fi
ls -la "$LOADER"

# 2. Check the board is in Maskrom.
sudo upgrade_tool LD

read -rp "Flash $(basename "$IMG") to eMMC (erases everything)? [y/N] " ok
[[ "$ok" =~ ^[Yy]$ ]] || { echo "Aborted, nothing written."; exit 1; }

# 3. Download loader into RAM, write image at sector 0, reset.
sudo upgrade_tool DB "$LOADER"
sleep 2
sudo upgrade_tool WL 0 "$IMG"
sudo upgrade_tool RD
echo "Done. Board is rebooting into Armbian (default login: root / 1234, forced change on first login)."
