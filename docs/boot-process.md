# How the NanoPC-T6 boots

> **Status: 2026-11-29, verified on the board.** Lines marked *(to verify)* are from vendor documentation and haven't been
> checked on this board yet. Everything else was observed on the serial console or read from the build config
> (`~/build/u-boot/.config`, U-Boot v2026.07 + Armbian patches + this repo's 0001/0002).

From power-on to Linux, in order:

```
Boot ROM (in the RK3588)
  └─ idbloader: DDR init blob → U-Boot SPL                 SPI NOR 0x0
       └─ FIT image: BL31 (TF-A) + U-Boot proper + DTB     SPI NOR 0x60000
            └─ U-Boot: env (SPI 0xC00000) → bootcmd → bootstd
                 ├─ default: efi method on NVMe ESP → GRUB → kernel EFI stub → Linux
                 └─ fallback: script method on NVMe root → boot.scr + hook → booti → Linux
```

## 1. Boot ROM

Mask ROM inside the SoC. It is read-only and can't be updated or broken. It looks for a valid *idbloader* on the boot
media and copies it into the chip's internal SRAM, because DRAM doesn't work yet.

- **SPI NOR comes before eMMC** (verified: with U-Boot in SPI, the eMMC copy is never used).
- The full order is SPI NOR → eMMC → SD → USB *(to verify)*.
- If no media holds a valid loader, the ROM waits on USB in **Maskrom** mode. `upgrade_tool DB rk3588_loader_*.bin` loads
  a loader into RAM from a PC. Because the ROM can't be changed, this recovery path always works ([netboot.md](netboot.md#proper-fix-patched-u-boot-in-spi-nor-done)).

## 2. idbloader: DDR init + U-Boot SPL

Two programs packed into one Rockchip-format image:

| Part | Log line | What it does | Source |
|---|---|---|---|
| DDR init | `DDR b8ce94f14b … fwver: v1.20`, `LPDDR4X, 2112MHz`, training output | trains the 16 GiB LPDDR4X, then returns to the ROM | Rockchip binary (`rk3588_ddr_lp4_2112MHz_lp5_2400MHz_v1.20_20250926.bin`, rkbin, sha256 pinned) |
| U-Boot SPL | `U-Boot SPL 2026.07_armbian-…-r8125phy-env+`, `Trying to boot from SPI` | minimal U-Boot, linked to run from DRAM (`SPL_TEXT_BASE=0x0`); loads and verifies the FIT image | built from source (`u-boot/build-on-t6.sh`) |

## 3. FIT image: BL31, U-Boot, DTB

SPL checks the sha256 of each part (`## Checking hash(es) for Image atf-1 … u-boot … fdt-8 … OK`) and jumps to BL31.

- **BL31 = ARM Trusted Firmware (TF-A), EL3.** Stays resident after Linux boots. Provides:
  - PSCI (CPU on/off, reboot, power-off): `psci: PSCIv1.1 detected in firmware`;
  - SCMI clocks: `arm-scmi … 'rockchip:'`;
  - DDR frequency scaling: `dfs DDR fsp_params…`.

  It's Rockchip's closed binary `rk3588_bl31_v1.48.elf` (`BL31: v2.3()…fwver: v1.48`). Upstream TF-A also supports the
  RK3588 *(not tried)*.
- **BL32 / OP-TEE: not included.** BL31 prints `No OPTEE provided … SMC's destined for OPTEE will return SMC_UNK` and Linux
  prints `optee: probe … failed`. Both are harmless; OP-TEE is only needed for secure-world services (fTPM, secure storage, DRM).
- **U-Boot proper** at `CONFIG_TEXT_BASE=0x800000` (`Entry point address = 0x800000`), running at EL2 (Linux reports
  `CPU: All CPU(s) started at EL2`).

## 4. Where each part is stored

| | SPI NOR (16 MiB, `/dev/mtd0`), used | eMMC (fallback copy) |
|---|---|---|
| idbloader | `0x0` | sector 64 (`0x8000`) |
| FIT (BL31 + U-Boot + DTB) | `0x60000` (`SYS_SPI_U_BOOT_OFFS`) | sector `0x4000` = 8 MiB (`SYS_MMCSD_RAW_MODE_U_BOOT_SECTOR`) |
| U-Boot environment | `0xC00000`, 128 KiB (`ENV_OFFSET`, `ENV_SIZE`) | none |

The SPI image (`u-boot-rockchip-spi.bin`) is 3.5 MiB (3.7 MiB with the `https` fragment; flashed 2026-11-29, sha256 `d67f0d58…`,
version `…-r8125phy-env-https`; since the same evening `…-r8125phy-env-pci-https` with `PCI_INIT_R` and patches 0003/0004,
sha256 `0cebd960…`). Written with `flashcp`; to go back to the eMMC loader, erase SPI ([netboot.md](netboot.md)).

## 5. U-Boot: environment, bootcmd, bootstd

1. `Loading Environment from SPIFlash… OK`: the saved env, editable from Linux with `fw_printenv`/`fw_setenv` (patch 0002 makes it stick).
2. `bootdelay=1`. A key press (or `serial-console.py`'s `.interrupt` flag) stops at the `=>` prompt.
3. `bootcmd=bootflow scan -lb` (U-Boot's default). When UEFI starts, it now scans the NVMe first (patch 0004), so `efi_mgr`
   finds the ESP and can load and save UEFI variables (see the `efi_mgr` notes below). PCIe itself is enumerated earlier, right after U-Boot starts (`CONFIG_PCI_INIT_R`,
   always on in our build): U-Boot's EFI layer registers only network devices that exist when it starts, and the RTL8125s
   are PCIe devices. Until that build, `bootcmd` began with `pci enum;` as a workaround ([netboot.md](netboot.md#efi-netboot-with-ipxe-fixed-2026-11-29)).
4. **bootstd** (`bootflow scan`) first runs the *global* boot methods once, then walks `boot_targets` (`nvme mmc0 mmc1 pxe`)
   and tries each boot method on each device. The first one that boots wins.

### Boot methods compiled in

`bootmeths` isn't set in the env, so all of these are active. Verified with `bootmeth list` (2026-11-29):

```
Order  Seq  Name                Description
    0    0  extlinux            Extlinux boot from a block device
    1    1  script              Script boot from a block device
 glob    2  efi_mgr             EFI bootmgr flow
    3    3  efi                 EFI boot from an .efi file
    4    4  pxe                 PXE boot from a network device
 glob    5  vbe_simple          VBE simple
```

| Method | Kind | Boots | On this board |
|---|---|---|---|
| `efi_mgr` | global, runs first | UEFI boot entries (`BootOrder`, `Boot####`) via U-Boot's UEFI layer | **default since 2026-11-29**: boots entry `Boot0002 GRUB` (tested) |
| `vbe_simple` | global | Verified Boot for Embedded | not configured, does nothing |
| `extlinux` | per partition | `extlinux/extlinux.conf` | tested with [an example](../board/extlinux/extlinux.conf.example), not installed |
| `script` | per partition | `boot.scr` | fallback: Armbian `boot.scr` + hook on NVMe p2, then eMMC |
| `efi` | per partition | `EFI/BOOT/BOOTAA64.EFI` (removable-media path) | **default: GRUB on the NVMe ESP** |
| `pxe` | network | `pxelinux.cfg/…` over DHCP + TFTP | last in `boot_targets`; tested, needs `tftpserverip` (below) |

bootstd walks devices in `boot_targets` order, and on each device the partitions in number order, trying every method on
each partition. On the NVMe, p1 (ESP) is tried first, and `efi` finds GRUB there before `script` ever looks at p2.

**`efi_mgr` is not a separate program.** It's built into U-Boot (`CONFIG_BOOTMETH_EFI_BOOTMGR=y`): U-Boot's implementation
of the UEFI Boot Manager. UEFI variables live in a file, `ubootefi.var`, on the EFI system partition (`EFI_VARIABLE_FILE_STORE`).
U-Boot can only load and save that file if the ESP's disk is known when UEFI starts.

**Tested 2026-11-29, with a real boot entry:**
1. At the prompt: `nvme scan; efidebug boot add -b 2 GRUB nvme 0:1 /EFI/BOOT/BOOTAA64.EFI; efidebug boot order 2 0 1`.
   `bootefi bootmgr` then prints `Booting: Label: GRUB …\EFI\BOOT\BOOTAA64.EFI`, and `ubootefi.var` grows from 496 to 664 bytes.
2. **Pitfall:** with `bootcmd=bootflow scan -lb`, `efi_mgr` starts UEFI *before* the NVMe is scanned (`Cannot persist EFI
   variables without system partition`). It sees only automatic entries, and later in the same boot, once the NVMe is scanned,
   it writes those in-memory variables back to the ESP. **That deleted `Boot0002`.**
3. First workaround: `bootcmd=nvme scan; bootflow scan -lb`. **Firmware fix:** patch 0004 makes UEFI scan the NVMe before it
   registers disks and loads the variables. With the default `bootcmd=bootflow scan -lb`, two unattended reboots booted
   through the entry (`Booting: Label: GRUB`), with no `Cannot persist` warning. Linux reports `BootCurrent 0002`,
   `BootOrder 0002 0000 0001` (`/sys/firmware/efi/efivars`).

Entries can only be made at the prompt: Linux can read them but not write them, because U-Boot doesn't support setting
variables at runtime. That's why GRUB is also installed with `--no-nvram` at the removable path, which the `efi` method finds
if there's no entry.

**`extlinux`, tested 2026-11-29:** with [`board/extlinux/extlinux.conf.example`](../board/extlinux/extlinux.conf.example)
at `/boot/extlinux/extlinux.conf` on p2 and `bootmeths=extlinux`, U-Boot listed `extlinux ready nvme 2
/boot/extlinux/extlinux.conf`, showed the menu title, loaded `Image`, initrd and DTB, and Linux came up with
`t6boot=extlinux` (booted with `booti`, so no `/sys/firmware/efi`). The file was removed after the test: on each partition
`extlinux` is tried before `script`, so it would take over the `boot.scr` fallback.

**U-Boot's own `pxe` method, tested 2026-11-29:** as configured it fails. U-Boot's lwIP DHCP sets `serverip` to the DHCP
server (the router) and only sets `tftpserverip` if the reply names a *different* next-server, which the router doesn't. So
every `pxelinux.cfg` lookup goes to `10.37.22.1` and times out. TFTP prefers `tftpserverip`, and DHCP never clears it, so
`setenv tftpserverip 10.37.22.2` is enough (no router change needed). U-Boot then walks the standard search
(`pxelinux.cfg/01-<mac>`, the hex IP shortened step by step, `default`), loads `default` from the Pi and boots
(`netboot=pxe-uboot`). **Saved in the environment** (`tftpserverip=10.37.22.2`); it needs `netboot-pxe` (TFTP) running on
rpi5-ai, which now runs permanently.

**Pitfall: "bootable" GPT partitions.** U-Boot treats a GPT partition as bootable if it is an EFI system partition *or* has
the `LegacyBIOSBootable` attribute. If any partition is bootable, bootstd scans **only** the bootable ones; if none is, it
scans **only partition 1**. After adding the ESP, U-Boot found nothing on the NVMe until root (p2) was marked
`LegacyBIOSBootable` (`sfdisk --part-attrs /dev/nvme0n1 2 LegacyBIOSBootable`). Source: `boot/bootdev-uclass.c`
(`first_bootable`) and `disk/part_efi.c` (`get_bootable`).

## 6. Linux handover

### 6a. Default: UEFI → GRUB (since 2026-11-29)

NVMe layout: `p1` 512 MiB FAT32 ESP (`/boot/efi`, `EFI/BOOT/BOOTAA64.EFI` + `ubootefi.var`), `p2` ext4 root (`/`, contains `/boot`).

1. bootstd `efi` method loads `BOOTAA64.EFI` from p1 (`Booting bootflow 'nvme#0.blk#1.bootdev.part_1' with efi`).
2. GRUB 2.12 (Debian `grub-efi-arm64`, installed `--removable --no-nvram`) reads `/boot/grub/grub.cfg` from p2 (ext4).
3. A `/etc/grub.d/09_nanopc-t6-devicetree` snippet ([`board/grub/`](../board/grub/)) loads the vendor DTB
   (`devicetree /boot/dtb-<kver>/rockchip/rk3588-nanopc-t6.dtb`). Debian's `10_linux` has no devicetree support, and U-Boot's
   built-in (upstream) DT doesn't match the Rockchip vendor kernel. GRUB hands it to U-Boot's `EFI_DT_FIXUP` protocol, so
   U-Boot still fills in the MAC addresses and memory.
4. `linux /boot/vmlinuz-…` + `initrd /boot/initrd.img-…`. The kernel's EFI stub starts (`EFI stub: Using DTB from configuration table`).
   Kernel arguments are in `/etc/default/grub.d/50-nanopc-t6.cfg`, matching what Armbian's `boot.scr` passes, plus a
   `t6boot=efi-grub` marker. Linux then has `/sys/firmware/efi` (UEFI runtime services from U-Boot).
5. Kernel updates: Debian's `/etc/kernel/postinst.d/zz-update-grub` regenerates the menu; the grub package keeps
   `BOOTAA64.EFI` current (`grub2/force_efi_extra_removable=true`, `grub2/update_nvram=false`).

**Pitfall: never use `boot=` as a marker.** initramfs-tools runs `/scripts/${boot}` to mount root. `boot=efi-grub`
made `/init` exit with status 2 and the kernel panicked (`Attempted to kill init! exitcode=0x00000200`). Use another name.

### 6b. Fallback: `boot.scr`

If the ESP or GRUB fails, bootstd moves on to `script` on p2 (or forced with `bootmeths=script`). `script` on `nvme 0:2` runs `/boot/boot.scr`, built from `boot.cmd` plus this repo's hook (`board/nvme-boot-hook.cmd`):

1. If `/boot/netboot.env` exists, do a network boot test (below). On any failure, continue.
2. If running from eMMC/SD and an NVMe system is marked with `/boot/.nvme-primary`, hand over to it (disabled since
   2026-11-29: `boot_targets` already lists the NVMe first).
3. Armbian's script: load `Image`, `uInitrd` and the DTB from `/boot`, apply overlays, `booti`. U-Boot patches the DTB
   (MAC addresses via `fdt_fixup_ethernet`) and Linux starts with `root=UUID=…`.

### 6c. Choosing the path for a test (no serial needed)

`bootmeths` restricts bootstd to the listed methods. Set from Linux, it takes effect at the next boot:

| `sudo fw_setenv bootmeths …` | Boots | Tested |
|---|---|---|
| *(unset: `sudo fw_setenv bootmeths`)* | default: `efi_mgr` → `efi` (GRUB) → `script` | yes, `t6boot=efi-grub` |
| `script` | `boot.scr` + hook (netboot.env tests, `booti`) | yes, one-shot at the prompt |
| `efi` | only the removable-path EFI loader (GRUB) | |
| `efi_mgr` | only UEFI boot entries (`efidebug boot add` at the prompt) | yes, `Boot0002 GRUB` |
| `extlinux` | `extlinux.conf` ([example](../board/extlinux/extlinux.conf.example)) | yes, `t6boot=extlinux` |
| `pxe` | U-Boot's own PXE (uses the saved `tftpserverip=10.37.22.2`) | yes, `netboot=pxe-uboot` |

For one boot only, at the prompt: `setenv bootmeths script; bootflow scan -lb`.

Any order works since patch 0003 (for example `efi_mgr script`, which starts UEFI before the hook, like the default path does).
Without that patch, an order that lists a global method (`efi_mgr`, `vbe_simple`) before a normal one crashes U-Boot, and
saved in the environment it makes the board reset in a loop: see [u-boot.md](u-boot.md#patch-0003-custom-boot-method-order-crash).
`boot_targets` picks the devices the same way, for example `setenv boot_targets mmc0` for the eMMC system.

### 6d. EFI bootloader options

| Option | How | Pros | Cons |
|---|---|---|---|
| **GRUB** (in use) | `grub-efi-arm64`, removable path on the ESP, kernel stays on ext4 `/boot` | Debian kernel hooks keep the menu current; menu on serial and HDMI; can netboot itself (HTTP/TFTP via U-Boot's SNP) | Debian has no devicetree support in `10_linux`, so it needs the small snippet |
| systemd-boot | `systemd-boot` + `kernel-install`; Type 1 entries with a `devicetree` key | simple, native DTB support | kernels must be on the ESP (or an XBOOTLDR partition); Armbian's kernel packages don't use `kernel-install` out of the box |
| Kernel EFI stub only | a `Boot####` entry *(untested)* (`efidebug boot add -b 1 linux nvme 0:2 /boot/vmlinuz-… -i nvme 0:2 /boot/initrd.img-… -s '…'`) | no extra bootloader | no menu; every kernel update needs the entry or a symlink updated; entries can only be made at the U-Boot prompt |

## 7. Network boot paths

Server: rpi5-ai, stack `~/stacks/netboot` ([`netboot/`](../netboot/)):
- `netboot-pxe`: proxyDHCP + TFTP, answers ARM64 UEFI clients only;
- `netboot-http`: busybox `httpd` on `:8081`, the same read-only file tree;
- `https://netboot.lambev.pro`: Caddy with the Let's Encrypt wildcard, proxying to `:8081` (lambev-pro-tls repo).

Arm with `/boot/netboot.env` (needs the `script` path: `sudo fw_setenv bootmeths script` while the EFI/GRUB path is the default).

| `netboot=` | Path | Speed (47 MB kernel) | Linux sees |
|---|---|---|---|
| `pxe` | U-Boot `dhcp` → `pxe get`/`pxe boot` (`pxelinux.cfg/default`) → `booti` | 9.4 MiB/s (TFTP) | `netboot=pxe-uboot` |
| `efi` | U-Boot TFTP `arm64/snp.efi` (iPXE, `NAP_NULL` build) → `bootefi` → iPXE DHCP → `boot.ipxe` → kernel EFI stub | TFTP | `netboot=efi-ipxe`, `/sys/firmware/efi` |
| `http` | U-Boot `wget` from `netboot_url` (default `http://<netboot_server>:8081`) → `booti` | **22.3 MiB/s** (2.0 s) | `netboot=http-uboot` |
| `https` | U-Boot `wget` with TLS, `netboot_url=https://netboot.lambev.pro` → `booti` | **8.3 MiB/s** (5.4 s; 1.9 MiB/s before patch 0005) | `netboot=https-uboot` |

`netboot.env` for HTTPS:
```
netboot=https
netboot_server=10.37.22.2
netboot_url=https://netboot.lambev.pro
```
Optional: `netboot_bootargs=` replaces the default kernel arguments (root on the NVMe).

### Plain HTTP: works with the stock build

`CMD_WGET` and lwIP TCP are already in the build (`LWIP_TCP_WND=3000000`). URLs can include a port. Tested by hand and
through the hook (2026-11-29). Nothing about the server is verified, so use it only on a trusted LAN.

### HTTPS: needs a rebuild (`FRAGMENTS=https u-boot/build-on-t6.sh`)

[`u-boot/config/https.config`](../u-boot/config/https.config) switches U-Boot to mbedTLS and turns on `WGET_HTTPS`,
`WGET_CACERT` and a built-in CA (`WGET_BUILTIN_CACERT`). That makes verification *required* by default.

- **CA:** ISRG Root X1 as one DER certificate ([`u-boot/config/isrg-root-x1.der`](../u-boot/config/isrg-root-x1.der),
  SHA-256 `96:BC:EC:06…:DF:08:C6`, taken from the system trust store and checked against the X2 cross-certificate the server
  sends). U-Boot's mbedTLS has no PEM parser, so only one DER certificate fits. Let's Encrypt's served chain
  `*.lambev.pro → YE2 → Root YE → ISRG Root X2 → (cross) ISRG Root X1` reaches it.
- **SHA-384 is required.** Every ECDSA signature in that chain is `ecdsa-with-SHA384`. Without `CONFIG_SHA384`, mbedTLS
  can't even parse YE2 or Root YE (`Could not parse certificates (-9774)` = `-0x262E`, unknown signature algorithm), and every
  HTTPS download fails with `Certificate verification failed`. Found by loading each chain certificate in turn as the trust
  anchor (`wget cacert <addr> <size>`).
- **No date checks:** U-Boot's mbedTLS has no `MBEDTLS_HAVE_TIME_DATE` (no trusted clock), so expired certificates
  are not rejected. The chain and the hostname are checked.
- **Speed:** 8.3 MiB/s with patch 0005 (AES-GCM on the ARMv8 Crypto Extensions), 1.9 MiB/s before. Plain HTTP does 22.3 MiB/s
  and TFTP 9.4 MiB/s, so HTTPS is now about as fast as TFTP. Kernel plus initrd take about 8 s (32 s before). How it was
  found: [u-boot.md, patch 0005](u-boot.md#patch-0005-https-with-the-armv8-crypto-instructions).
- **Link speed after a cold power-on:** the numbers above are after a reboot from Linux. After DC power-on, U-Boot's RTL8125
  link only reaches 100 Mbit (HTTP 11.3, TFTP 4 MiB/s; HTTPS unchanged at 8.3, it is CPU-bound). Linux gets gigabit on the same
  cable. Not investigated yet.
- At the prompt: `wget cacert none|optional|required` changes the mode; `wget cacert <addr> <size>` loads another DER CA.

Tests with this build (2026-11-29):

| Test | Result |
|---|---|
| `https://netboot.lambev.pro/…` with the built-in root | OK, 47 MB in 23 s |
| UniFi console `https://10.37.22.1/` (self-signed) | `Certificate verification failed` |
| `https://rpi5-ai.lan/` (name on no certificate) | `HTTP client error 4` (handshake refused) |
| the same self-signed host after `wget cacert none` | downloads, so verification is what blocked it |
| `netboot=https` through the hook, U-Boot from SPI | Linux with `netboot=https-uboot` |
| default EFI/GRUB boot on the HTTPS build | unchanged (`t6boot=efi-grub`) |

### Testing a U-Boot build before flashing it

The running U-Boot can start a new U-Boot proper from RAM. The SPI flash is untouched and a power cycle undoes it:

```
=> pci enum; setenv autoload no; dhcp
=> wget 0x00800000 http://10.37.22.2:8081/uboot/u-boot-https.bin     # u-boot.bin from the build tree
=> go 0x00800000
```

`0x800000` is `CONFIG_TEXT_BASE`, and the running copy has already relocated itself to the top of RAM (`bdinfo`:
`relocaddr = 0xefec1000`). Differences when started this way: it can't reach the SPI environment (built-in defaults instead),
and the model reads "NanoPi 6 series", because board detection happens in the SPL. Neither matters for network tests.

### Other routes to HTTP(S)

- iPXE (`snp.efi`) supports HTTP and HTTPS with public CAs. Changing `boot.ipxe` to `https://netboot.lambev.pro/…` is enough.
- GRUB can also fetch over HTTP through U-Boot's network interface *(not tried)*.
- UEFI HTTP Boot (`EFI_HTTP_BOOT`) is still off; it would let `efi_mgr` boot an EFI image straight from a URL.

## 8. Recovery, from least to most drastic

1. **EFI/GRUB path broken:** `sudo fw_setenv bootmeths script` from Linux, or one-shot at the prompt
   (`setenv bootmeths script; bootflow scan -lb`). `boot.scr` is independent of the ESP.
2. **Wrong netboot:** delete `/boot/netboot.env`. A failed netboot always falls back to the local boot.
3. **NVMe Linux broken but U-Boot fine:** stop at the prompt over serial
   (`touch ~/t6-console/t6-console.log.interrupt` on rpi5-ai, then `tools/jetkvm.sh cycle`), then
   `setenv boot_targets mmc0; bootflow scan -lb` boots the eMMC system once.
4. **Bad env:** at the prompt, `env default -a`, or from Linux `sudo flash_erase /dev/mtd0 0xC00000 32`.
5. **Bad SPI U-Boot that still reaches Linux:** reflash the previous image (`~/build/out/spi-backup-*.bin`) with `flashcp`,
   or erase the SPI: the ROM then falls back to the eMMC loader.
6. **SPI U-Boot that hangs (nothing boots):** the ROM only moves to the eMMC when the SPI holds *no valid* loader. A loader
   that is valid but hangs (the SPL hang of 2026-11-29) stops every boot, so a known-good U-Boot on the eMMC doesn't help.
   Maskrom over USB is the way back. The T6's USB-C is cabled to rpi5-ai; tested procedure, everything in `~/t6-recovery/` on the Pi:
   1. Hold **MASK**, power-cycle (`tools/jetkvm.sh cycle`), release after ~3 s. `lsusb` on the Pi shows `2207:350b`.
   2. Use upstream [rkdeveloptool](https://github.com/rockchip-linux/rkdeveloptool) (built on the Pi). Debian's package
      (Pine64 fork) has no `cs`, and its default target is the **eMMC**, so don't write with it.
   3. `rkdeveloptool db rk3588_loader_v1.24.114.bin`, `cs 9` (SPI NOR), `rfi` (must say 16 MB), `wl 0 u-boot-rockchip-spi.bin`,
      `rl 0 <sectors> readback.bin` and compare the sha256, `rd`. The environment at 0xC00000 is outside the image and survives.
   The one step that still needs a person is holding MASK.

## 9. Boot timing: every path, measured

Measured 2026-11-29 on SPI firmware `8ba3dac5…`. Every path boots the same Armbian kernel and initrd
(6.1.172-vendor-rk35xx, `Image` sha256 `6c8a0255…`); netboot paths mount root from the NVMe, `emmc-script` from the eMMC.
Each path: 2 cold boots (DC power off/on via the JetKVM, t0 = power on) and 1 warm reboot (t0 = `reboot: Restarting system`).
Tools: [`tools/boot-bench.sh`](../tools/boot-bench.sh) drives the runs,
[`tools/rpi5/t6-boottime.py`](../tools/rpi5/t6-boottime.py) on the Pi stamps every serial line (about 50 ms accuracy) and
detects SSH by its banner. Raw data: [`data/boot-timing-2026-11-29.jsonl`](data/boot-timing-2026-11-29.jsonl).

### Cold boot (seconds after DC power on, mean of 2)

| Path | Method found | Kernel starts | Serial login | SSH up | U-Boot: autoboot → kernel |
|---|---|---|---|---|---|
| NVMe `extlinux` | 8.8 | **10.1** | 20.2 | **24.2** | 3.9 |
| NVMe `efi_mgr` → GRUB (default) | 6.9 | 10.8 | 21.9 | 26.6 | 4.7 |
| NVMe `script` (`boot.scr`) | 8.8 | 11.8 | 21.4 | 25.2 | 5.7 |
| NVMe `efi` (removable path) → GRUB | 8.8 | 13.4 | 23.9 | 28.1 | 7.3 |
| eMMC `script` | 7.2 | 11.3 | 24.4 | 26.1 | 5.1 |
| Net `http` (U-Boot `wget`) | 8.8 | 21.1 | 32.0 | 35.5 | 15.0 |
| Net `https` (U-Boot `wget`, TLS) | 8.8 | 24.9 | 35.5 | 39.5 | 18.8 |
| Net `pxe` (U-Boot TFTP) | 8.8 | 31.0 | 43.9 | 45.1 | 24.9 |
| Net `efi` (iPXE, TFTP) | 8.8 | 68.6 | 80.0 | 83.2 | 62.5 |

Fixed part of every cold boot, identical to ±10 ms on all 18 cold runs:

| Stage | Starts at | Takes |
|---|---|---|
| Boot ROM, then DDR blob (first line `DDR …`) | 0.06 s | 0.25 s (LPDDR4X training, 4 channels) |
| U-Boot SPL: loads and hash-checks the FIT from SPI | 0.33 s | 0.25 s |
| BL31 (TF-A) | 0.58 s | 1.05 s |
| U-Boot proper: DM, env from SPI | 1.65 s | 0.25 s |
| `PCI_INIT_R`: waits for a link on the **empty M.2 E-key slot** (`pcie@fe180000: PCIe-0 Link Fail`) | 1.9 s | **2.6 s** |
| rest of init, NICs (`Net:`) | 4.5 s | 0.6 s |
| `bootdelay=1` countdown | 5.1 s | 1.0 s |
| autoboot | **6.1 s** | |

After that, per path: `efi_mgr` probes the empty SD slot (`Card did not respond to voltage select`, 0.6 s), then GRUB
shows its menu for **3 s** (`GRUB_TIMEOUT`) and loads kernel and initrd from the ESP's partner partition in 0.7 s. The
other methods run a bootdev scan, which hits the empty E-key slot's 2.6 s link timeout **a second time** (method found at
8.8 s instead of 6.9 s), then load from disk: NVMe reads at ~900 MiB/s (kernel in 50 ms), eMMC at ~157 MiB/s (285 ms).
Network paths spend their time in transfers: kernel + initrd (63 MB) over HTTP 5.4 s, HTTPS 7.3 s, U-Boot TFTP ~16 s;
iPXE's TFTP is the slowest by far (~52 s from iPXE start to kernel).

Linux, from kernel start: kernel 3.4–4.7 s (median 3.7), userspace to `multi-user.target` median 3.8 s, so SSH is ready
about 7–8 s after the kernel starts; the serial login prompt and DHCP come within the same few seconds. In 5 of 27 boots
`systemd-analyze` reported 12–13 s of userspace: all from `armbian-led-state.service` (~10 s), which is not on SSH's
critical chain (`ssh.service` started at ~3 s every time).

### Warm reboot: 22 s lost in U-Boot's NIC probe

| Path | Autoboot | Kernel starts | SSH up |
|---|---|---|---|
| NVMe `extlinux` | 28.5 | 32.4 | 47.5 |
| NVMe `efi_mgr` → GRUB | 28.5 | 33.1 | 48.2 |
| Net `http` | 28.5 | 43.2 | 57.1 |
| Net `efi` (iPXE) | 28.5 | 84.3 | 98.4 |

Line-by-line timestamps of a warm and a cold boot of the same path:

```
                       cold      warm
U-Boot 2026.07 …       1.65      1.63
PCIe-0 Link Fail       4.49      4.47     (empty E-key slot, both)
SoC: RK3588            5.11      5.09
Net: eth0 …, eth1 …    5.11     27.47     <- 22.4 s in the RTL8125 probe after Linux used the NICs
Hit any key …          6.12     28.47
```

Downloads are faster after a warm reboot (gigabit: HTTP 22 MiB/s, TFTP 9.4) than after a cold power-on (100 Mbit:
HTTP 11.3 MiB/s, TFTP 4); HTTPS is CPU-bound at 8.3 MiB/s either way. Both look like U-Boot's RTL8125 handling of the PHY
state; open issue.

### Where the time could be won (not done)

| Change | Saves | Cost |
|---|---|---|
| Fix the warm-reboot NIC stall | ~22 s on every reboot | driver work in `rtl8169.c` |
| Disable `pcie@fe180000` (empty E-key slot) in U-Boot's DT only | 2.6 s (`efi_mgr`), 5.2 s (other methods) | U-Boot can't use a card there; Linux unaffected. RAM-testable (no SPL change) |
| `GRUB_TIMEOUT=0` (menu still on Esc/Shift) | 3 s on the default path | none in practice; serial access to U-Boot is unaffected |
| Default to `extlinux` instead of GRUB | ~0.7 s more | loses the UEFI path that the setup was built for |
| `bootdelay=0` | 1 s | harder to stop autoboot over serial (the logger needs the countdown) |

With the first three, a cold boot to SSH on the default path would drop from ~26.6 s to about 21 s, and a warm reboot
from ~48 s to about 21 s.
