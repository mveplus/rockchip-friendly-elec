#!/usr/bin/env bash
# Build Armbian-equivalent U-Boot v2026.07 for the NanoPC-T6 + our patches, natively on the T6.
# Output: ~/build/out/u-boot-rockchip.bin (eMMC/SD) and u-boot-rockchip-spi.bin (SPI NOR).
# Mirrors Armbian package linux-u-boot-friendlyelec-rk3588-vendor 26.11.3 (same tag, patches,
# .config, BL31 v1.48 and DDR v1.20_20250926 blobs), plus u-boot/patches/*.patch from this repo.
set -euo pipefail
# Pinned inputs (release t6-u-boot-2026.07-r8125phy-env.1)
UBOOT_COMMIT=ece349ade2973e220f524ce59e59711cc919263f            # v2026.07
ARMBIAN_BUILD_COMMIT=dff8ebe2f9bda19fe3f042f8d7563350602968cd    # armbian/build
RKBIN_COMMIT=98f106532c684c1741c10d027566bfd3662a4698            # armbian/rkbin
BL31_SHA256=ff717807d873ce95e5463ac29e0b5f081f8c5956d57f40376a1a3fe0fb93accf
DDR_SHA256=4986b4711fee4a32f716fcf6e3491291f43193ded98caff7cff3e2f081b506e6
PATCHES=${PATCHES:-$(cd "$(dirname "$0")" && pwd)/patches}
W=~/build; mkdir -p $W/out; cd $W
sudo apt-get install -y -qq git build-essential bc bison flex libssl-dev libgnutls28-dev uuid-dev \
  python3-dev python3-setuptools python3-pyelftools python3-cryptography swig device-tree-compiler
[ -d u-boot ] || git clone -q --depth 1 -b v2026.07 https://github.com/u-boot/u-boot.git u-boot
[ -d armbian-build ] || { git clone -q --filter=blob:none --sparse https://github.com/armbian/build.git armbian-build
  git -C armbian-build sparse-checkout set patch/u-boot/v2026.07; }
git -C armbian-build fetch -q --depth 1 origin $ARMBIAN_BUILD_COMMIT && git -C armbian-build checkout -q $ARMBIAN_BUILD_COMMIT
[ -d rkbin ] || { git clone -q --filter=blob:none --sparse https://github.com/armbian/rkbin.git rkbin
  git -C rkbin sparse-checkout set rk35; }
git -C rkbin fetch -q --depth 1 origin $RKBIN_COMMIT && git -C rkbin checkout -q $RKBIN_COMMIT
echo "$BL31_SHA256  rkbin/rk35/rk3588_bl31_v1.48.elf" | sha256sum -c -
echo "$DDR_SHA256  rkbin/rk35/rk3588_ddr_lp4_2112MHz_lp5_2400MHz_v1.20_20250926.bin" | sha256sum -c -
cd u-boot
git checkout -q -f -B t6-build $UBOOT_COMMIT
git clean -qfdx
P=$W/armbian-build/patch/u-boot/v2026.07
cp -r $P/defconfig/. configs/; cp -r $P/dt_upstream_rockchip/. dts/upstream/src/arm64/rockchip/; cp -r $P/dt_uboot/. arch/arm/dts/
for p in $(ls $P/*.patch | sort) $(ls $P/board_friendlyelec-rk3588/*.patch | sort) $(ls "$PATCHES"/*.patch | sort); do
  patch -p1 -s --no-backup-if-mismatch < "$p"; echo "applied $(basename "$p")"
done
cp "$(dirname "$PATCHES")/armbian-26.11.3-friendlyelec-rk3588.config" .config   # Armbian 26.11.3 package .config
sed -i 's/^CONFIG_LOCALVERSION="\(.*\)"/CONFIG_LOCALVERSION="\1-r8125phy-env-pci"/' .config
# Config fragments from u-boot/config/<name>.config. "t6" (board fixes, e.g. PCI_INIT_R) is always
# applied and is what "-pci" in the version means; optional ones via FRAGMENTS="https" each add -<name>.
# Every option a fragment sets must survive olddefconfig (checked below).
CFG=$(dirname "$PATCHES")/config
for f in t6 ${FRAGMENTS:-}; do
  scripts/kconfig/merge_config.sh -m -O . .config "$CFG/$f.config" >/dev/null
  [ "$f" = t6 ] || sed -i "s/^CONFIG_LOCALVERSION=\"\(.*\)\"/CONFIG_LOCALVERSION=\"\1-$f\"/" .config
done
# A relative WGET_BUILTIN_CACERT_PATH is resolved against u-boot/config/ (kept out of the source tree).
sed -i "s|^CONFIG_WGET_BUILTIN_CACERT_PATH=\"\([^/][^\"]*\)\"|CONFIG_WGET_BUILTIN_CACERT_PATH=\"$CFG/\1\"|" .config
make -s olddefconfig
for f in t6 ${FRAGMENTS:-}; do
  grep -E '^CONFIG_[A-Z0-9_]+=|^# CONFIG_[A-Z0-9_]+ is not set$' "$CFG/$f.config" | while read -r l; do
    case $l in CONFIG_WGET_BUILTIN_CACERT_PATH=*) continue;; esac   # rewritten to an absolute path above
    grep -qxF "$l" .config || { echo "fragment $f: '$l' not in final .config (dependency?)" >&2; exit 1; }
  done
done
R=$W/rkbin/rk35
make -s -j"$(nproc)" BL31=$R/rk3588_bl31_v1.48.elf ROCKCHIP_TPL=$R/rk3588_ddr_lp4_2112MHz_lp5_2400MHz_v1.20_20250926.bin
# The SPL must not use the ARMv8 Crypto Extensions: with CE SHA-256 it hangs while hashing ATF
# (bricked SPI boot on 2026-11-29). U-Boot proper may (patch 0005, AES-GCM for HTTPS).
if nm spl/u-boot-spl | grep -qi armv8_ce; then echo "SPL contains ARMv8 CE code, refusing" >&2; exit 1; fi
cp u-boot-rockchip.bin u-boot-rockchip-spi.bin $W/out/
sha256sum $W/out/*.bin
