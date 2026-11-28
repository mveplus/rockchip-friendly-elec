#!/usr/bin/env bash
# Build Armbian-equivalent U-Boot v2026.07 for the NanoPC-T6 + our patches, natively on the T6.
# Output: ~/build/out/u-boot-rockchip.bin (eMMC/SD) and u-boot-rockchip-spi.bin (SPI NOR).
# Mirrors Armbian package linux-u-boot-friendlyelec-rk3588-vendor 26.11.3 (same tag, patches,
# .config, BL31 v1.48 and DDR v1.20_20250926 blobs), plus u-boot/patches/*.patch from this repo.
set -euo pipefail
PATCHES=${PATCHES:-$(cd "$(dirname "$0")" && pwd)/patches}
W=~/build; mkdir -p $W/out; cd $W
sudo apt-get install -y -qq git build-essential bc bison flex libssl-dev libgnutls28-dev uuid-dev \
  python3-dev python3-setuptools python3-pyelftools python3-cryptography swig device-tree-compiler
[ -d u-boot ] || git clone -q --depth 1 -b v2026.07 https://github.com/u-boot/u-boot.git u-boot
[ -d armbian-build ] || { git clone -q --depth 1 --filter=blob:none --sparse https://github.com/armbian/build.git armbian-build
  git -C armbian-build sparse-checkout set patch/u-boot/v2026.07; }
[ -d rkbin ] || { git clone -q --depth 1 --filter=blob:none --sparse https://github.com/armbian/rkbin.git rkbin
  git -C rkbin sparse-checkout set rk35; }
cd u-boot
git checkout -q -f -B t6-build v2026.07 2>/dev/null || git checkout -q -f -B t6-build ece349ade2973e220f524ce59e59711cc919263f
git clean -qfdx
P=$W/armbian-build/patch/u-boot/v2026.07
cp -r $P/defconfig/. configs/; cp -r $P/dt_upstream_rockchip/. dts/upstream/src/arm64/rockchip/; cp -r $P/dt_uboot/. arch/arm/dts/
for p in $(ls $P/*.patch | sort) $(ls $P/board_friendlyelec-rk3588/*.patch | sort) $(ls "$PATCHES"/*.patch | sort); do
  patch -p1 -s --no-backup-if-mismatch < "$p"; echo "applied $(basename "$p")"
done
cp /usr/lib/linux-u-boot-vendor-friendlyelec-rk3588/u-boot-config-target-1 .config
sed -i 's/^CONFIG_LOCALVERSION="\(.*\)"/CONFIG_LOCALVERSION="\1-r8125phy"/' .config
make -s olddefconfig
R=$W/rkbin/rk35
make -s -j"$(nproc)" BL31=$R/rk3588_bl31_v1.48.elf ROCKCHIP_TPL=$R/rk3588_ddr_lp4_2112MHz_lp5_2400MHz_v1.20_20250926.bin
cp u-boot-rockchip.bin u-boot-rockchip-spi.bin $W/out/
sha256sum $W/out/*.bin
