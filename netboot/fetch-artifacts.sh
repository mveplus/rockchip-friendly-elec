#!/usr/bin/env bash
# Run from a workstation that can ssh to both the T6 and the netboot host.
# Populates <host>:~/stacks/netboot/tftp with the official snponly.efi (the T6 uses
# arm64/snp.efi from netboot/ipxe/build-on-t6.sh instead) and the
# Armbian kernel/initrd/DTB taken from the T6's running system. Not committed.
set -euo pipefail
T6=${T6:-t6}
HOST=${HOST:-mtl@rpi5-ai.lan}
DEST=${DEST:-stacks/netboot/tftp}
KVER=$(ssh "$T6" uname -r)
ssh "$HOST" "mkdir -p $DEST/arm64 $DEST/armbian && curl -fsSL -o $DEST/arm64/snponly.efi https://boot.ipxe.org/arm64-efi/snponly.efi"
scp -3 -q "$T6:/boot/vmlinuz-$KVER" "$HOST:$DEST/armbian/Image"
scp -3 -q "$T6:/boot/initrd.img-$KVER" "$HOST:$DEST/armbian/initrd.img"
scp -3 -q "$T6:/boot/dtb/rockchip/rk3588-nanopc-t6.dtb" "$HOST:$DEST/armbian/"
ssh "$HOST" "ls -la $DEST/arm64 $DEST/armbian"
