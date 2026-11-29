# U-Boot on the NanoPC-T6: capabilities, inventory, environment, builds

> Our U-Boot is Armbian's v2026.07 build plus four patches (RTL8125 PHY power-up, saved environment, custom boot-method order,
> ESP on NVMe)
> and `CONFIG_PCI_INIT_R`, built natively on the
> T6 with [`u-boot/build-on-t6.sh`](../u-boot/build-on-t6.sh) and written to SPI NOR. Since 2026-11-29 it also has HTTPS
> (`FRAGMENTS=https`). How it boots the system: [boot-process.md](boot-process.md); diagrams: [boot-flow.md](boot-flow.md).

## 1. U-Boot capabilities (network boot, SPI, boot order)

From `/usr/lib/linux-u-boot-vendor-friendlyelec-rk3588/u-boot-config-target-1` (Armbian U-Boot v2026.07):

| Feature | Config | Meaning |
|---|---|---|
| Ethernet in U-Boot | `CONFIG_RTL8169=y`, `PHY_REALTEK`, `DM_ETH`, `NET_LWIP` | Driver for the RTL8125 NICs, lwIP network stack |
| Network boot | `CMD_DHCP`, `CMD_TFTPBOOT`, `CMD_PXE`, `BOOTMETH_EXTLINUX_PXE`, `BOOTMETH_EFILOADER` | PXE (extlinux), TFTP, EFI network boot |
| Default `boot_targets` | `mmc1 mmc0 nvme scsi usb pxe dhcp spi` | Network boot is present, but last. **Saved env now: `nvme mmc0 mmc1 pxe`** (section 3) |
| Persistent environment | `CONFIG_ENV_IS_IN_SPI_FLASH=y`, offset `0xC00000`, size `0x20000` | `saveenv` stores settings in SPI NOR, so the boot order can be made persistent |
| SPI commands | `CMD_SF`, Winbond/Macronix/XMC/XTX | U-Boot can read/write the SPI NOR |
| SPI image | `CONFIG_ROCKCHIP_SPI_IMAGE=y` → `u-boot-rockchip-spi.bin` (3.6 MB) | Fits well below the env at 12 MiB |
| Boot menu | `CMD_BOOTMENU` not set | No interactive menu, the order comes from `boot_targets` |

The environment lives in SPI **regardless of where U-Boot was loaded from**, so even the eMMC copy of U-Boot
reads its saved settings from SPI. While that area is blank, the built-in defaults are used.

## 2. Boot chain inventory (verified 2026-11-28)

Every place the board can boot from or read boot data from, checked by content and checksum rather than assumed.

> **Changes since this inventory (2026-11-29):** SPI now holds `…-r8125phy-env-pci-https` (sha256 `0cebd960…`, section 4); the SPI
> environment is in use (`boot_targets=nvme mmc0 mmc1 pxe`, `bootcmd=bootflow scan -lb`, `tftpserverip=10.37.22.2`, section 3); the NVMe is
> `p1` ESP (GRUB, default boot path) + `p2` root, and its raw area before p1 is still empty. Current layout and boot order:
> [boot-process.md](boot-process.md).

| Stage | Location | Contents | Evidence |
|---|---|---|---|
| Boot ROM order | RK3588 mask ROM | **SPI NOR → eMMC → SD**, else Maskrom | SoC behaviour |
| **Bootloader (active)** | **SPI NOR** `mtd0` 0..3.5 MiB | our U-Boot v2026.07 Armbian rebuild + `r8125phy` patch (SPL+TPL/DDR v1.20+BL31 v1.48+U-Boot) | read-back sha256 `3bb80ff2…` = `u-boot/build-on-t6.sh` output; log `Trying to boot from SPI`; Linux `/proc/device-tree/chosen/u-boot,version` = `…-r8125phy+` |
| Bootloader (fallback, unused) | eMMC raw, sector 64 → ~11.7 MiB | Armbian `linux-u-boot-friendlyelec-rk3588-vendor 26.11.3`, unpatched | sha256 `59c52441…` = package `u-boot-rockchip.bin` |
| eMMC hardware boot partitions | `mmcblk0boot0` / `boot1` (4 MiB each) | empty | 0 non-blank bytes |
| SD card | `mmc1` | none inserted | no `mmcblk1` |
| NVMe raw area | before p1 (sectors 34–32767) | empty (stale EFI/GRUB from the old install was zeroed) | 0 non-zero bytes; the boot ROM cannot boot NVMe anyway |
| U-Boot environment | SPI NOR @ `0xC00000`, 128 KiB | **blank**, so built-in defaults are used (`Loading Environment from nowhere`) | Armbian patch 0005: T6 env = `ENVL_SPI_FLASH`; patch 0007: fall back to `ENVL_NOWHERE` when SPI env is invalid. eMMC @12 MiB also blank |
| Device tree selection (SPL) | FIT inside the SPI image | `config-8` = `rk3588-nanopc-t6` (board detected via ADC, `nanopi6_model=t6`) | log `Checking hash(es) for config config-8`, `Model: FriendlyElec NanoPC-T6` |
| Boot order (U-Boot) | built-in default | `boot_targets=mmc1 nvme mmc0 scsi usb pxe dhcp spi`, `bootcmd=bootflow scan -lb` | `printenv` |
| EFI loader (since 2026-11-29) | **NVMe** `nvme0n1p1` FAT32 ESP: `EFI/BOOT/BOOTAA64.EFI` (GRUB 2.12), `ubootefi.var` | default path: bootstd `efi` method → GRUB → kernel EFI stub | log `Booting bootflow 'nvme…part_1' with efi`; cmdline `t6boot=efi-grub` |
| Boot script | **NVMe** `nvme0n1p2:/boot/boot.scr` (was p1) | Armbian `boot.cmd` + our hook (netboot test / NVMe-primary) | log `Boot script loaded from nvme 0:1` |
| Kernel / initrd / DTB | NVMe `/boot` | `vmlinuz-6.1.172-vendor-rk35xx`, `uInitrd`, `dtb/rockchip/rk3588-nanopc-t6.dtb` (`fdtfile` from U-Boot) | boot log `bytes read` from nvme |
| Root filesystem | **NVMe** `nvme0n1p2` (was p1) ext4 `armbi_nvme` | Armbian trixie (main system) | cmdline `root=UUID=ac9633df…`; `findmnt /` |
| Second system (fallback) | eMMC `mmcblk0p1` ext4 `armbi_root` | Armbian trixie (original flash), same hook | bootable if the NVMe is missing |
| Network boot (optional) | Pi 5 `netboot-pxe` (proxyDHCP+TFTP), router DHCP | `pxelinux.cfg/default`, kernel/initrd/DTB, iPXE builds | armed only by `/boot/netboot.env` on the NVMe |

Consequences:
- Removing or erasing the **SPI** image returns the board to the eMMC U-Boot (unpatched NIC driver, same boot flow).
- The first `saveenv` will create the environment in SPI at 12 MiB. From then on it overrides the built-in defaults (including `boot_targets`).
  To return to defaults: `sudo flash_erase /dev/mtd0 0xC00000 32` from Linux (32 × 4 KiB = 128 KiB).

## 3. Saved boot order (U-Boot environment in SPI NOR)

Armbian's T6 board code stores the environment in SPI NOR at `0xC00000` (patch 0005), but two things stopped a saved
environment from ever working: `env_get_location()` needs the board model (an ADC reading) that is not available yet when the
environment is loaded, so it always chose `nowhere`; and `rk_board_late_init()` overwrote `boot_targets`/`fdtfile` on every boot.
[`u-boot/patches/0002-…honour-saved-environment…`](../u-boot/patches/) fixes both.

Set up once from Linux (`libubootenv-tool`, config [`board/fw_env.config`](../board/fw_env.config) → `/etc/fw_env.config`).
Because the SPI env was blank, the first write used the full environment captured from U-Boot's `printenv` as defaults
(`saveenv` at the prompt cannot create the first copy: with no valid env, U-Boot treats `nowhere` as the load location):

```
sudo fw_setenv -f env-default.txt boot_targets "nvme mmc0 mmc1 pxe"
sudo fw_printenv boot_targets
```

Verified on the board:

```
Loading Environment from SPIFlash... SF: Detected w25q128fw with page size 256 Bytes, erase size 4 KiB, total 16 MiB
Scanning bootdev 'nvme#0.blk#1.bootdev':          # boot_targets=nvme mmc0 mmc1 pxe
```

`bootcmd` was saved in the env as `pci enum; bootflow scan -lb` on 2026-11-29 (previous value in `~/bootcmd.before-20261129`
on the T6), and set back to the default `bootflow scan -lb` the same evening, once `PCI_INIT_R` was in the build. Enumerating PCIe before the boot scan gives U-Boot's EFI subsystem a network handle; without it, EFI netboot fails with `r = 2`.

With `boot_targets="mmc0 nvme mmc1 pxe"` U-Boot scans the eMMC first, runs its `boot.scr`, and the hook hands over to the NVMe, as expected.
Change the order any time with `sudo fw_setenv boot_targets "..."`. Erase the env to return to the built-in defaults:
`sudo flash_erase /dev/mtd0 0xC00000 32`.

## 4. Published binaries

> **Running on the test board since 2026-11-29 (late evening):** release
> [**`t6-u-boot-2026.07-r8125phy-env-pci-https.2`**](https://github.com/mveplus/rockchip-friendly-elec/releases/tag/t6-u-boot-2026.07-r8125phy-env-pci-https.2),
> SPI image sha256 `8ba3dac5…`, built with `FRAGMENTS=https u-boot/build-on-t6.sh` at commit `f73f406`.

| Release | Contents | SPI image |
|---|---|---|
| [`t6-u-boot-2026.07-r8125phy-env-pci-https.2`](https://github.com/mveplus/rockchip-friendly-elec/releases/tag/t6-u-boot-2026.07-r8125phy-env-pci-https.2) (latest) | patches 0001–0005, `PCI_INIT_R`, HTTPS for `wget` with AES-GCM on the ARMv8 Crypto Extensions (8.3 MiB/s) | `8ba3dac5…`, in SPI |
| [`t6-u-boot-2026.07-r8125phy-env-pci-https`](https://github.com/mveplus/rockchip-friendly-elec/releases/tag/t6-u-boot-2026.07-r8125phy-env-pci-https) | the same without 0005 (HTTPS 1.9 MiB/s) | `0cebd960…` |
| [`t6-u-boot-2026.07-r8125phy-env.1`](https://github.com/mveplus/rockchip-friendly-elec/releases/tag/t6-u-boot-2026.07-r8125phy-env.1) | patches 0001 and 0002 only | `fb270289…` |

Each release has the exact SPI image that ran on the test board, the eMMC/SD image from the same tree (not flashed in
testing), the patches and config fragments, the final `.config`, `fw_env.config`, `BUILDINFO.txt` (every input pinned by
commit and sha256) and `SHA256SUMS` / `SHA512SUMS`, both GPG-signed (`*.asc`, key `41E0 584E 6600 9F77 7118 522B 2EFD E786 19DA 6B85`,
public key at https://github.com/mveplus.gpg). [`u-boot/build-on-t6.sh`](../u-boot/build-on-t6.sh) rebuilds them from the pinned inputs.
Unreleased intermediate builds of 2026-11-29: `…-r8125phy-env-https` (`d67f0d58…`) and `…-pci-https` without 0004 (`94065640…`).
SPI backups from before each flash are in `~/build/out/spi-backup-20261129-*.bin` on the T6.
The build embeds a timestamp, so rebuilt hashes differ.


### Build fragments

`FRAGMENTS="<name> …" u-boot/build-on-t6.sh` merges [`u-boot/config/<name>.config`](../u-boot/config/) into the Armbian
`.config`, adds `-<name>` to the version string, and **fails** if any option in the fragment doesn't survive `olddefconfig`
(a missing dependency would otherwise drop it silently).

| Fragment | Adds | Notes |
|---|---|---|
| `t6` (always) | `PCI_INIT_R` | PCIe enumerated right after relocation, so the RTL8125s exist when UEFI starts; no version suffix of its own, the base version says `-pci` |
| `https` | mbedTLS, `WGET_HTTPS`, built-in ISRG Root X1 (DER), `SHA384`, `ARMV8_CRYPTO` (CE SHA-1/SHA-256 off) | verification required by default; 8.3 MiB/s with patch 0005; see [boot-process.md section 7](boot-process.md#7-network-boot-paths) |

### Testing a build before flashing

Start the new U-Boot proper from the running one (`wget 0x00800000 …/u-boot.bin; go 0x00800000`); SPI stays untouched and
a power cycle undoes it. Details: [boot-process.md](boot-process.md#testing-a-u-boot-build-before-flashing-it).
Flashing: back up `/dev/mtd0` with `dd`, `flashcp -v u-boot-rockchip-spi.bin /dev/mtd0`, compare the read-back sha256.

**The RAM test only covers U-Boot proper.** The SPL, which checks and loads ATF and U-Boot from SPI, only runs from a real
cold boot. If a change can reach the SPL (any config option without an `SPL_` twin, anything under `common/spl`, hashing,
DDR, clocks), flash only with someone at the board or with remote Maskrom available. Recovery: [boot-process.md section 8](boot-process.md#8-recovery-from-least-to-most-drastic).

### Patch 0003: custom boot-method order crash

[`0003-boot-bootmeth-keep-global-bootmeths-last-in-a-custom-order.patch`](../u-boot/patches/0003-boot-bootmeth-keep-global-bootmeths-last-in-a-custom-order.patch)

Found 2026-11-29 while testing `bootmeths="efi_mgr script"`, saved in the environment. The board reset in a loop:

```
** Booting bootflow '<NULL>' with efi_mgr
Boot failed (err=-14)
No more bootdevs
"Synchronous Abort" handler, esr 0x96000010, far 0x30
elr: 000000000083f0dc lr : 000000000080d4a0 (reloc)
Resetting CPU ...
```

- `addr2line` on the build: the crash is in `dev_get_parent()` (`drivers/core/device.c:1084`), called from
  `script_read_bootflow()` (`boot/bootmeth_script.c:157`) with `bflow->dev == NULL`. `far 0x30` is the offset of `parent` in
  `struct udevice`.
- Why: with an explicit order, `bootmeth_setup_iter_order()` copies the list as given and sets `first_glob_method` to the index
  of the first global method. The iterator treats everything from that index on as global, which only holds if global methods
  come last, as in the default order. With `efi_mgr` first, `script` ran as a global method, without a device.
- Not caused by our changes: the previous build (without `PCI_INIT_R`) crashes the same way. Upstream `master` has the same code.
- Fix: keep the user's order within each group, but put the global methods after the normal ones. Global methods still run
  first, as before.
- Tested from RAM, then from SPI: with `bootmeths="efi_mgr script"` saved, the board runs `efi_mgr`, then the hook, then an
  EFI netboot (`netboot=efi-ipxe`).
- Recovering from the loop without the patch: stop at the prompt over serial (the logger's `.interrupt` flag), then
  `env delete bootmeths; saveenv; reset`.

### Patch 0004: UEFI finds the ESP on NVMe

[`0004-efi_loader-scan-NVMe-before-registering-disks.patch`](../u-boot/patches/0004-efi_loader-scan-NVMe-before-registering-disks.patch)

- **Symptom:** a UEFI boot entry created with `efidebug boot add` was ignored on the next boot and then deleted. U-Boot printed
  `Cannot persist EFI variables without system partition`, although the ESP is on the NVMe.
- **Cause:** `efi_init_obj_list()` calls `efi_disks_register()`, which probes the block devices that exist, so that
  `efi_init_variables()` can load `ubootefi.var` from the ESP. An NVMe namespace only gets a block device once its controller is
  probed (`nvme scan`, or bootstd's NVMe hunter), and the global `efi_mgr` method starts UEFI before any device is hunted. UEFI
  then runs with only the automatic boot options, and when the NVMe is scanned later in the same boot, the in-memory variables
  are written back to the ESP, deleting the saved entries.
- **Fix:** `efi_disks_register()` calls `nvme_scan_namespace()` first (when `CONFIG_NVME` is set). It costs nothing unless UEFI
  starts. The same code is in upstream `master`.
- **Workaround before the fix:** `bootcmd=nvme scan; bootflow scan -lb`.
- **Tested:** from RAM with the built-in default `bootcmd` (the first command, `efidebug boot dump`, already lists the saved
  `Boot0002 GRUB`), then from SPI (sha256 `0cebd960…`) with `bootcmd=bootflow scan -lb`: two unattended reboots through
  `Boot0002`, `BootCurrent 0002`, no warning.

### Patch 0005: HTTPS with the ARMv8 crypto instructions

[`0005-mbedtls-use-ARMv8-Crypto-Extensions-for-AES-GCM.patch`](../u-boot/patches/0005-mbedtls-use-ARMv8-Crypto-Extensions-for-AES-GCM.patch),
with `CONFIG_ARMV8_CRYPTO=y` in the `https` fragment.

U-Boot HTTPS ran at 1.9 MiB/s against 22 MiB/s for plain HTTP. Measured, one suspect at a time (2026-11-29):

| Test | Result |
|---|---|
| mbedTLS AES-128-GCM in Linux, on an A55 core, `-Os` | 31 MiB/s software, 135 MiB/s with AESCE |
| Caddy on the Pi serving the file over HTTPS to itself | 300 MiB/s: the server isn't the limit |
| U-Boot with a bigger lwIP pbuf pool (32 instead of 8; a 16 KiB TLS record needs ~12 segments buffered) | 1.9 MiB/s: no change, dropped |
| U-Boot with AESCE | **8.4 MiB/s**, data identical to the plain-HTTP copy (`cmp.b`) |
| AESCE + bigger pool | 8.4 MiB/s: the pool doesn't matter |

- **What it changes:** mbedTLS 3.6 already has AESCE (AESE/AESD for AES, PMULL for GHASH). The patch defines
  `MBEDTLS_AESCE_C` when `CONFIG_ARMV8_CRYPTO` is set, plus `MBEDTLS_AES_USE_HARDWARE_ONLY`, because mbedTLS can only probe the
  CPU on Linux (`getauxval`; U-Boot is built with the native Linux compiler, so `__linux__` is defined and the probe would not
  even compile). It builds `aes.o`, `aesce.o` and `gcm.o` without `-mgeneral-regs-only`; U-Boot enables FP/SIMD in `start.S`.
  Kbuild wants the path in `CFLAGS_REMOVE_$(MBEDTLS_LIB_DIR)/aesce.o`: a bare `CFLAGS_REMOVE_aesce.o` is silently ignored.
- **Result from SPI (`8ba3dac5…`):** HTTPS 8.3 MiB/s (47 MB in 5.4 s), HTTP 22.3, TFTP 9.4 (after a reboot from Linux; see the
  cold-boot link note in [boot-process.md section 7](boot-process.md#7-network-boot-paths)). Default EFI/GRUB boot unchanged.
- **What is left:** 8.3 vs 22 MiB/s is CPU time in the TLS client path (lwIP altcp_tls copies, mbedTLS record handling) on
  the A55 that U-Boot runs on. Not chased further.

#### The SPL hang and the recovery

The first build with `ARMV8_CRYPTO` bricked SPI boot. `ARMV8_CRYPTO` also defaults `ARMV8_CE_SHA1`/`ARMV8_CE_SHA256` to `y`,
and those replace `sha256_process()` for **every** phase, the SPL included (`sha256_armv8_ce_process` in `spl/u-boot-spl`).
The SPL hung while checking the first FIT image:

```
U-Boot SPL 2026.07_armbian-…-r8125phy-env-pci-https-dirty (Nov 29 2026 - 22:15:01 +0000)
Trying to boot from SPI
## Checking hash(es) for config config-8 ... OK
## Checking hash(es) for Image atf-1 ... sha256
```

The RAM test had passed, because it starts U-Boot proper and never runs the new SPL. A valid but hanging SPI loader means
the ROM never tries the eMMC, so the board was recovered over Maskrom from rpi5-ai and rewritten with `0cebd960…`
([boot-process.md section 8](boot-process.md#8-recovery-from-least-to-most-drastic)). Fixes:

- the `https` fragment sets `# CONFIG_ARMV8_CE_SHA1 is not set` and `# CONFIG_ARMV8_CE_SHA256 is not set`;
- `build-on-t6.sh` now also checks `is not set` lines of a fragment, and refuses to produce an image whose SPL contains
  ARMv8 CE code.

The fixed build's SPL checks every image hash (`sha256+ OK`) and boots from a cold power-on.
