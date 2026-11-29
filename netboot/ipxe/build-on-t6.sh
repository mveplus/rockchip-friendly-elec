#!/usr/bin/env bash
# Build iPXE snp.efi for EFI netboot of the NanoPC-T6 under U-Boot, natively on the T6.
# Output: ~/build/out/snp-t6.efi -> copy to the netboot server as tftp/arm64/snp.efi.
#
# Differences from a stock snp.efi (see README section 10):
#   config/local/nap.h        NAP_NULL: stock EFI nap is "wfi", which never returns under
#                             U-Boot (interrupts off) -> iPXE froze in its first idle loop
#   config/local/t6/general.h no Ctrl-B pause
#   t6-embed.ipxe             dhcp, then chain boot.ipxe from the proxyDHCP server
set -euo pipefail
IPXE_COMMIT=21f9cda4d5fdaa3ccb211bdc1e19ecad391fd6af   # ipxe master, 2026-11 ("[realtek] Fix RX after Linux warm reboot")
HERE=$(cd "$(dirname "$0")" && pwd)
W=~/build; mkdir -p $W/out; cd $W
sudo apt-get install -y -qq git build-essential liblzma-dev
[ -d ipxe ] || git clone -q https://github.com/ipxe/ipxe.git ipxe
git -C ipxe fetch -q origin "$IPXE_COMMIT"
git -C ipxe checkout -q -f "$IPXE_COMMIT"
cp -r "$HERE/config/local/." ipxe/src/config/local/
cd ipxe/src
# Header changes under config/local are not always picked up by the dependency
# tracking; build from clean so the nap override can't be silently missed.
rm -rf bin-arm64-efi
make -j"$(nproc)" bin-arm64-efi/snp.efi CONFIG=t6 EMBED="$HERE/t6-embed.ipxe"
# Guard: no wfi (0xd503207f) may remain, or the build will hang under U-Boot.
python3 -I -c 'import sys; d=open(sys.argv[1],"rb").read(); n=d.count(bytes.fromhex("7f2003d5")); sys.exit(f"wfi found {n}x: NAP_NULL not applied" if n else 0)' bin-arm64-efi/snp.efi
cp bin-arm64-efi/snp.efi $W/out/snp-t6.efi
sha256sum $W/out/snp-t6.efi
