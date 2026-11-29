# NanoPC-T6: Armbian over USB (Maskrom), NVMe-primary boot

Notes and scripts from bringing up a FriendlyElec **NanoPC-T6** from a Linux (Fedora) host
over USB: flashing Armbian Debian 13 to the eMMC in Maskrom mode, then moving the running system to an NVMe
SSD while keeping the eMMC as an automatic fallback.

Everything here was done on 2026-11-28 and is reproducible with the scripts in this repo.

**Boot flow diagrams** (before/after the two U-Boot patches): [docs/boot-flow.md](docs/boot-flow.md)

## Hardware

| Item | Detail |
|---|---|
| Board | FriendlyElec NanoPC-T6, PCB rev **2301** (the original T6, not the LTS 2310) |
| SoC | Rockchip RK3588 |
| RAM | 16 GB LPDDR4X |
| eMMC | 256 GB FORESEE FEMDNN256G (230.5 GiB usable) |
| SPI NOR | 16 MB (`/dev/mtd0`, partition name `loader`), shipped **blank** |
| NVMe | WD Black SN750 500 GB (M.2 M-key, PCIe 3.0 x4) |
| Ethernet | 2× Realtek RTL8125 2.5 GbE (`lan1`, `lan2`) |
| Wi-Fi/BT | mini-PCIe Wi-Fi 6E + BT 5.3 card (MPE-AXE3000H, Intel AX210-class). BT is detected over USB; Wi-Fi is **not yet** detected on PCIe (see Open issues). |

## 1. Identify the board over USB

Connected with a USB-C cable to the T6's USB-C port while it was in Maskrom (hold **MASK**, power on, release after ~3 s).

```
$ lsusb
Bus 003 Device 012: ID 2207:350b Fuzhou Rockchip Electronics Company
```

`2207:350b` is the RK3588 boot ROM in Maskrom (vendor-specific class, `bcdDevice 1.00`, no strings).
Rockchip's Linux `upgrade_tool` (v2.17) sees it:

```
$ upgrade_tool LD
List of rockusb connected(1)
DevNo=1	Vid=0x2207,Pid=0x350b,LocationID=35324	Mode=Maskrom	SerialNo=
```

## 2. Choose and verify an image

Picked **Armbian 26.11.3, Debian 13 (trixie), vendor kernel 6.1.172, minimal (CLI)** for `nanopct6`.
The vendor (Rockchip BSP) kernel has the most complete RK3588 support (GPU, VPU, NPU, HDMI-in);
the alternative is the `current` mainline kernel (6.18.x).

```
https://dl.armbian.com/nanopct6/Trixie_vendor_minimal
  -> Armbian_26.11.3_Friendlyelec-rk3588_trixie_vendor_6.1.172_minimal.img.xz  (346 MB, 2.0 GB raw)
```

Verification:

```
$ sha256sum -c Armbian_26.11.3_..._minimal.img.xz.sha
Armbian_26.11.3_Friendlyelec-rk3588_trixie_vendor_6.1.172_minimal.img.xz: OK

$ gpg --keyserver hkps://keyserver.ubuntu.com --recv-keys DF00FAF1C577104B50BF1D0093D6889F9F0E78D5
$ gpg --verify ...img.xz.asc ...img.xz
gpg: Good signature from "Igor Pecovnik <igor@armbian.com>"
Primary key fingerprint: DF00 FAF1 C577 104B 50BF  1D00 93D6 889F 9F0E 78D5
```

Other images considered (FriendlyElec official): Debian 13 core / GNOME images and
FriendlyWrt from FriendlyElec's download area, with kernel 6.1.y. They are distributed via Google Drive / OneDrive,
so Armbian's direct, signed downloads were used instead.

## 3. Build the Maskrom USB loader

Maskrom needs a small loader (DDR init + usbplug) pushed over USB before it can write storage.
It is built from Rockchip's official [rkbin](https://github.com/rockchip-linux/rkbin) blobs:

```
rkbin/RKBOOT/RK3588MINIALL.ini
rkbin/bin/rk35/rk3588_ddr_lp4_2112MHz_lp5_2400MHz_v1.24.bin
rkbin/bin/rk35/rk3588_usbplug_v1.11.bin
rkbin/bin/rk35/rk3588_spl_v1.14.bin
rkbin/tools/boot_merger

$ ./tools/boot_merger RKBOOT/RK3588MINIALL.ini
********boot_merger ver 1.38********
Info:Pack loader ok.
-> rk3588_loader_v1.24.114.bin (575936 bytes)
```

## 4. Flash the eMMC

[`flash-armbian-t6.sh`](flash-armbian-t6.sh) builds the loader if missing, checks the board is in Maskrom,
asks for confirmation, then runs:

```
upgrade_tool DB rk3588_loader_v1.24.114.bin   # load loader into RAM
upgrade_tool WL 0 <image>.img                 # write raw image at LBA 0 of eMMC
upgrade_tool RD                               # reset
```

First attempt: the prompt only accepted a lowercase `y`, so an uppercase `Y` silently aborted
(nothing was written). The script was fixed to accept `y`/`Y` and to say "Aborted, nothing written."

```
$ ./flash-armbian-t6.sh
********boot_merger ver 1.38********
Info:Pack loader ok.
-rw-r--r--. 1 mtl mtl 575936 Nov 28 14:31 .../rkbin/rk3588_loader_v1.24.114.bin
List of rockusb connected(1)
DevNo=1    Vid=0x2207,Pid=0x350b,LocationID=35324    Mode=Maskrom    SerialNo=
Flash Armbian_26.11.3_Friendlyelec-rk3588_trixie_vendor_6.1.172_minimal.img to eMMC (erases everything)? [y/N] Y
$                                   # <- exit 1, aborted (bug, fixed)
```

Successful run:

```
$ ./flash-armbian-t6.sh
-rw-r--r--. 1 mtl mtl 575936 Nov 28 14:31 /home/mtl/Downloads/nanopc-t6-armbian/rkbin/rk3588_loader_v1.24.114.bin
List of rockusb connected(1)
DevNo=1    Vid=0x2207,Pid=0x350b,LocationID=35324    Mode=Maskrom    SerialNo=
Flash Armbian_26.11.3_Friendlyelec-rk3588_trixie_vendor_6.1.172_minimal.img to eMMC (erases everything)? [y/N] Y
Download boot ok.
Start to write Armbian_26.11.3_Friendlyelec-rk3588_trixie_vendor_6.1.172_minimal.img at 0x0...
Write LBA from file (100%)
Reset Device OK.
Done. Board is rebooting into Armbian (default login: root / 1234, forced change on first login).
```

First boot: Armbian's first-login wizard (on HDMI console) created the root password and a regular user.

```
$ uname -r
6.1.172-vendor-rk35xx
$ tr -d '\0' < /proc/device-tree/model
FriendlyElec NanoPC-T6
$ lsblk -d -o NAME,SIZE,MODEL
mtdblock0       16M
mmcblk0      230.5G
nvme0n1      465.8G WDS500G3X0C-00SJG0
```

## 5. SSH hardening

- User's public keys added to `~/.ssh/authorized_keys` (keys are **not** in this repo).
- Password login disabled with a drop-in, [`board/sshd_config.d/10-key-only.conf`](board/sshd_config.d/10-key-only.conf):

```
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
```

Note: Debian's `sshd_config` has `Include /etc/ssh/sshd_config.d/*.conf` at the top and **the first value wins**,
so a drop-in overrides the main file, including making it *less* strict. Armbian ships `PermitRootLogin no`;
keep it that way in the drop-in.

Verified with `sshd -T`, and a password-only login attempt returns `Permission denied (publickey)`.

## 6. Where the bootloader lives

The RK3588 boot ROM looks for a bootloader in this order: **SPI NOR → eMMC → SD card**, otherwise Maskrom.

The SPI NOR on this board is **blank** (first MiB is all `0x00`/`0xFF`), so the boot ROM loads U-Boot
from the eMMC. The Armbian image carries it in the raw area before the first partition:

| eMMC offset | Contents |
|---|---|
| sector 64 (32 KiB) | `idbloader`: DDR init + SPL (starts with Rockchip `RKNS` magic) |
| sector 16384 (8 MiB) | `u-boot.itb`: TF-A (BL31) + U-Boot proper |
| sector 32768 (16 MiB) | partition 1: Armbian root filesystem (ext4) |

Checked on the board: the raw eMMC area from sector 64 is byte-identical to
`/usr/lib/linux-u-boot-vendor-friendlyelec-rk3588/u-boot-rockchip.bin` from package
`linux-u-boot-friendlyelec-rk3588-vendor 26.11.3`.

| | |
|---|---|
| U-Boot | mainline **v2026.07** (git `ece349ade297`), Armbian patches `board_friendlyelec-rk3588` |
| Default `boot_targets` | `mmc1 mmc0 nvme scsi usb pxe dhcp spi` (SD, eMMC, then NVMe) |
| SPI image available | `u-boot-rockchip-spi.bin` (3.6 MB) in the same package, not written yet |
| Newer via apt? | No, `26.11.3` is the current candidate |

## 7. NVMe as primary, eMMC as fallback

> **Layout changed 2026-11-29:** the NVMe is now `p1` = 512 MiB EFI system partition, `p2` = root (same filesystem UUID),
> and boots by default through **U-Boot UEFI → GRUB**. `boot.scr` on `p2` is the fallback. The eMMC→NVMe handover marker is
> disabled (`/boot/.nvme-primary.disabled`), because `boot_targets` already lists the NVMe first. Details, test switch and
> pitfalls: [docs/boot-process.md](docs/boot-process.md). The text below describes the original one-partition setup.

Because U-Boot checks the eMMC before NVMe, a bootable eMMC always wins. Instead of erasing the eMMC,
a small hook is prepended to Armbian's `/boot/boot.cmd`:
[`board/nvme-boot-hook.cmd`](board/nvme-boot-hook.cmd).

- If `nvme 0:1` contains `/boot/.nvme-primary` and `/boot/boot.scr`, the hook switches
  `devtype/devnum/prefix` to the NVMe and `source`s its boot script.
- If the NVMe is missing or its boot fails, the variables are restored and the eMMC boots normally.
- The same `boot.scr` is used on both devices; on the NVMe the hook is skipped (`devtype == nvme`).

[`board/migrate-to-nvme.sh`](board/migrate-to-nvme.sh), run on the board as root:

1. wipes `/dev/nvme0n1` (it previously held an unrelated EFI + `/boot` + LVM install),
2. creates GPT with one partition at 16 MiB (type *Linux root (ARM-64)*), formats **ext4** (label `armbi_nvme`),
3. `rsync -aAXHx / /mnt/nvme/`,
4. points the copy's `/etc/fstab` and `/boot/armbianEnv.txt` (`rootdev=UUID=...`) at the NVMe UUID,
5. creates `/boot/.nvme-primary` on the NVMe,
6. prepends the hook to `boot.cmd` on both devices and rebuilds `boot.scr` with `mkimage`.

Why ext4: U-Boot must read the kernel/initrd/DTB from the NVMe, and ext4 is its best-supported filesystem.
F2FS is not readable by U-Boot. On an SSD with its own FTL, F2FS offers little over ext4. `fstrim.timer` is enabled
by default for weekly TRIM.

Result after reboot:

```
$ findmnt -no SOURCE,FSTYPE /
/dev/nvme0n1p1 ext4
$ cat /proc/cmdline
root=UUID=ac9633df-... rootwait rootfstype=ext4 ... ubootpart= ...
$ df -h /
/dev/nvme0n1p1  458G  1.7G  433G   1% /
```

(`ubootpart=` is empty because the boot script was loaded from NVMe, not an mmc device.)

### Operating notes

- **Boot the eMMC system on purpose:** on the NVMe system, `sudo rm /boot/.nvme-primary` and reboot.
  Re-create the file (`sudo touch /boot/.nvme-primary`) from the eMMC system to go back.
- The two systems are independent: kernel/package updates on one do not touch the other.
- If an Armbian update regenerates `/boot/boot.scr` on the **eMMC** (only when booted from eMMC), the hook is lost
  and the eMMC becomes the default again. Re-apply the hook (step 6 of the script).

## 8. Hardware accelerators

With the Armbian **vendor** kernel (6.1.172-vendor-rk35xx), all of Rockchip's accelerator drivers load.
Checked via `/sys/module`, `/sys/class/devfreq` and `/dev`:

| Accelerator | Driver on the board | What it does |
|---|---|---|
| **NPU** (6 TOPS INT8, 3 cores) | `rknpu` 0.9.8, `fdab0000.npu` | Neural-network inference |
| **VPU** (video codec) | `mpp_service`, 2× `rkvenc` | Hardware H.264/H.265 encode, H.264/H.265/AV1 decode up to 8K |
| **GPU** Mali-G610 | `mali0` | OpenCL, graphics |
| **RGA** 2D | `rockchip_rga` | Fast resize/colour conversion (camera pipelines) |

### Home-lab uses

| Use | Accelerator | Notes |
|---|---|---|
| **Frigate** NVR | NPU (detector) + VPU (decode) | Built-in Rockchip detector, low-power object detection on several cameras |
| **Immich** photos | NPU | Its machine-learning service supports RKNN (faces, smart search) |
| Local LLMs (**RKLLM**) | NPU | 1–3B models (Qwen, Llama 3.2) at usable speeds |
| Speech-to-text (Whisper RKNN) | NPU | Local voice pipeline, e.g. Home Assistant |
| Custom vision models | NPU | Convert ONNX → RKNN with `rknn-toolkit2` on x86, run with `rknn-toolkit-lite2` / C runtime |
| **Jellyfin** | VPU | Rockchip hardware transcoding |
| Docker / k3s node | CPU (8 cores), 16 GB, NVMe | General low-power server |
| Router / firewall | 2× 2.5 GbE | OpenWrt/FriendlyWrt or nftables on Debian |
| Small NAS | NVMe | OpenMediaVault, Samba, NFS |

The NPU only runs models in **RKNN** format (mostly INT8-quantised). Popular projects ship ready-made RKNN models.
Anything else must be converted first.

*Validation status: drivers confirmed loaded; workloads not yet benchmarked.*

## 9. U-Boot capabilities (network boot, SPI, boot order)

From `/usr/lib/linux-u-boot-vendor-friendlyelec-rk3588/u-boot-config-target-1` (Armbian U-Boot v2026.07):

| Feature | Config | Meaning |
|---|---|---|
| Ethernet in U-Boot | `CONFIG_RTL8169=y`, `PHY_REALTEK`, `DM_ETH`, `NET_LWIP` | Driver for the RTL8125 NICs, lwIP network stack |
| Network boot | `CMD_DHCP`, `CMD_TFTPBOOT`, `CMD_PXE`, `BOOTMETH_EXTLINUX_PXE`, `BOOTMETH_EFILOADER` | PXE (extlinux), TFTP, EFI network boot |
| Default `boot_targets` | `mmc1 mmc0 nvme scsi usb pxe dhcp spi` | Network boot is present, but last |
| Persistent environment | `CONFIG_ENV_IS_IN_SPI_FLASH=y`, offset `0xC00000`, size `0x20000` | `saveenv` stores settings in SPI NOR, so the boot order can be made persistent |
| SPI commands | `CMD_SF`, Winbond/Macronix/XMC/XTX | U-Boot can read/write the SPI NOR |
| SPI image | `CONFIG_ROCKCHIP_SPI_IMAGE=y` → `u-boot-rockchip-spi.bin` (3.6 MB) | Fits well below the env at 12 MiB |
| Boot menu | `CMD_BOOTMENU` not set | No interactive menu, the order comes from `boot_targets` |

The environment lives in SPI **regardless of where U-Boot was loaded from**, so even the eMMC copy of U-Boot
reads its saved settings from SPI. While that area is blank, the built-in defaults are used.

## 10. Network boot test rig (PXE + EFI), work in progress

[`netboot/`](netboot/) is a separate dnsmasq container meant to run next to an existing DNS-only dnsmasq and Caddy
on a home server (here a Raspberry Pi 5 on the same /23 as the T6):

- `port=0`: DNS off, so the existing dnsmasq keeps `:53`.
- `dhcp-range=...,proxy`: **proxyDHCP** only. The router keeps leasing addresses; this only adds boot info.
- Only answers **ARM64 UEFI** clients (`client-arch 11`), so x86 PCs on the LAN are ignored.
- TFTP serves `pxelinux.cfg/default` (U-Boot extlinux), `boot.ipxe`, `arm64/ipxe.efi` (official iPXE build)
  and the Armbian kernel/initrd/DTB copied from the T6 by [`netboot/fetch-artifacts.sh`](netboot/fetch-artifacts.sh).
- Uses only ports 67, 69 and 4011. Verified afterwards that the existing dnsmasq (same PID, `:53`) and Caddy kept working.

U-Boot's DHCP client does not take part in proxyDHCP, so the T6 side is driven by the boot-script hook:
a file `/boot/netboot.env` on the NVMe arms a test.

```
netboot=pxe            # or: efi
netboot_server=<tftp server ip>
```

- `pxe`: `dhcp` (address from the router), set `serverip`, `pxe get && pxe boot`, then Linux with `netboot=pxe-uboot` on the cmdline.
- `efi`: `dhcp`, TFTP the DTB + `ipxe.efi`, `bootefi`. iPXE then does a real PXE DHCP (answered by proxyDHCP),
  chains `boot.ipxe`, and boots the kernel through its EFI stub with `netboot=efi-ipxe`.
- Any failure falls through to the normal local (NVMe) boot.

[`board/apply-boot-hook.sh`](board/apply-boot-hook.sh) re-applies the hook to `boot.cmd` on both NVMe and eMMC.

### Findings (2026-11-28, with a serial console)

Serial console: debug UART pads **GND / TX / RX** on the underside near the DC jack, 3.3 V, **1,500,000 baud**.
A Sipeed sLogic in "UARTx4 HS" mode works (a Bus Pirate v4 cannot do 1.5 Mbaud). [`tools/serial-console.py`](tools/serial-console.py)
owns the port, logs everything (`tail -f` the log to watch), can interrupt autoboot, and sends commands write-only.
Gotchas: an empty Enter at the U-Boot prompt **repeats the previous command**, so send Ctrl-C instead. The sLogic's receive side
occasionally stalls, and re-plugging its USB fixes it.

1. **Live `boot_targets` is `mmc1 nvme mmc0 ...`**, so U-Boot boots the NVMe's `boot.scr` directly, before the eMMC.
   The netboot block therefore must not sit behind the "booted from eMMC" check (fixed).
2. **U-Boot finds both RTL8125s** (`net list`: `eth0` = `02.00.00` = 1st port, `eth1` = `06.00.00` = 2nd port) but gets **no link**:
   no LEDs, `dhcp` fails instantly, and no packets reach the network.
3. **Root cause: the RTL8125 PHY stays powered down.** Read through the PHY OCP window (MMIO `+0xb8`, BMCR = OCP `0xa400`,
   BMSR = `0xa402`): `BMCR = 0x1840` (bit 11 *power-down* set), `BMSR` link = 0. U-Boot's `drivers/net/rtl8169.c` never touches
   the PHY for the RTL8125. The driver is identical in v2026.07 and upstream `master`/v2027.01-rc3, so no newer release fixes it.
4. **Manual fix:** `mw.l <MMIO>+0xb8 0xd2001240` (write BMCR = `0x1240`: power on + restart autonegotiation) brings the link up
   within ~3 s: `BMCR 0x1040`, `BMSR 0x79ad` (link up, autonegotiation complete), LEDs on.
5. With the PHY up: **DHCP (from the main router) works, TFTP works, `pxe get` + `pxe boot` work.** The T6 booted Linux from a
   kernel/initrd/DTB served by the Pi (`netboot=pxe-uboot` on the kernel cmdline, ~6 MiB/s TFTP).
6. TFTP/PXE always use **`eth0`** (both NICs share the name `eth_rtl8169`, and the lwIP stack falls back to the first one), so the
   cable must be in the **first** port for network boot.
7. **EFI path:** U-Boot loads `ipxe.efi` over TFTP and `bootefi` starts it, but iPXE hangs right after its banner.
   With the full build the link stays up (iPXE's own driver hangs). With `snponly.efi` iPXE uses U-Boot's EFI network, which
   re-initialises the NIC, and **the reset powers the PHY down again** (link LED goes off). Needs the driver fix below.

The hook now powers up both PHYs before `dhcp` (fixed BAR addresses, overridable with `netboot_phy_regs` in `netboot.env`).
**Automatic PXE boot from the hook is verified.** Serial excerpts: [`docs/serial-console-excerpts.log`](docs/serial-console-excerpts.log).

### Proper fix: patched U-Boot in SPI NOR (done)

[`u-boot/patches/0001-net-rtl8169-power-up-RTL8125-PHY-on-start.patch`](u-boot/patches/0001-net-rtl8169-power-up-RTL8125-PHY-on-start.patch):
in `rtl8169_eth_start()`, for device `0x8125`, read BMCR through the PHY OCP window. If `BMCR_PDOWN` is set, clear it, enable and
restart autonegotiation, then wait up to 4 s for link (BMSR read twice, latched-low).

[`u-boot/build-on-t6.sh`](u-boot/build-on-t6.sh) rebuilds Armbian's U-Boot **natively on the T6** (~1 min, 8 cores):
same tag (`v2026.07`, `ece349ad`), the same 14 Armbian patches (root + `board_friendlyelec-rk3588`) and DT overlays, Armbian's exact
`.config`, the same compiler (Debian GCC 14.2.0-19), BL31 `rk3588_bl31_v1.48.elf` and DDR `..._v1.20_20250926.bin`, plus our patch.
Version tag: `-r8125phy`.

Written to SPI from Linux:

```
sudo dd if=/dev/mtd0 of=spi-backup-before.bin bs=1M      # backup (was all blank)
sudo flashcp -v u-boot-rockchip-spi.bin /dev/mtd0         # erase + write + verify
# read-back sha256 == file sha256; env area at 12 MiB untouched
```

Result:

```
U-Boot SPL 2026.07_armbian-...-r8125phy+ (Nov 28 2026 - 16:55:49 +0000)
Trying to boot from SPI
U-Boot 2026.07_armbian-...-r8125phy+ ...
...
netboot: mode=pxe server=10.37.22.2
eth_rtl8169: RTL8125 PHY was powered down, powering up
DHCP client bound to address 10.37.23.13 (28 ms)
Bytes transferred = 47108608 ...            # kernel, initrd, DTB over TFTP
Starting kernel ...
Unknown kernel command line parameters "netboot=pxe-uboot" ...
```

- The boot ROM now loads U-Boot from **SPI**. The eMMC copy is still there as fallback (erase SPI to return to it).
- **PXE boot works with no script workaround.** The hook's manual PHY write is now opt-in (`netboot_phy_regs`, for unpatched U-Boot).
- **EFI path: works since 2026-11-29**, see [EFI netboot with iPXE](#efi-netboot-with-ipxe-fixed-2026-11-29) below.
- Recovery if a future SPI U-Boot fails: Maskrom (hold MASK, power on), `upgrade_tool DB rk3588_loader_v1.24.114.bin`,
  then erase the SPI. The board falls back to the eMMC U-Boot.

### EFI netboot with iPXE (fixed 2026-11-29)

`netboot=efi` now boots unattended: the hook starts iPXE's `snp.efi`, which uses U-Boot's EFI network interface, runs a real
PXE DHCP (answered by the proxyDHCP), chains `boot.ipxe` and starts Linux through its EFI stub (`netboot=efi-ipxe` on the
kernel command line, `/sys/firmware/efi` present). Debugged over serial with iPXE debug builds (`DEBUG=efi_init,snpnet,...`)
and a throwaway trace patch. There were two separate bugs:

1. **The hang after the banner was iPXE's idle instruction.** On EFI, iPXE idles with `cpu_halt()`, which is `wfi` on ARM.
   That's fine on EDK2, where the timer interrupt wakes the CPU, but U-Boot runs EFI applications with interrupts disabled, so
   `wfi` never returns. Proof: an embedded `echo T0; sleep 1; echo T1` printed T0 only, Ctrl-C was ignored, and a trace
   showed the first network poll complete and then nothing. iPXE's tick count also stayed at 0 throughout.
   **Fix:** build with `NAP_NULL` ([`netboot/ipxe/config/local/nap.h`](netboot/ipxe/config/local/nap.h)). The timer and
   DHCP then work at once. This also explains the "full `ipxe.efi` hangs in its Realtek driver" note above: same idle loop.
2. **`## Application failed, r = 2` was U-Boot starting EFI before PCIe existed.** `bootcmd` is `bootflow scan`, and its
   EFI boot-manager method initialises U-Boot's EFI subsystem *before* the hook's `pci enum`. `efi_net_register(eth_get_dev())`
   runs only at that point, so with no NIC yet there is no EFI network handle, U-Boot can't resolve the image's device path,
   and iPXE's `efi_init` fails with `could not get loaded image's device path` (`EFI_INVALID_PARAMETER` = 2). Reproduced at the
   prompt with `efidebug dh` before `pci enum` (0 network handles, same `r = 2`).
   **Fix:** saved env `bootcmd=pci enum; bootflow scan -lb` (see section 12). Local boots are unaffected.

Smaller fixes: the main DHCP's `next-server` is the router, so [`boot.ipxe`](netboot/tftp/boot.ipxe) and the embedded script
prefer `${proxydhcp/next-server}`. The U-Boot SNP rejects `StationAddress`/`ReceiveFilters` (`Unsupported`), which iPXE tolerates.
Under EFI the NIC is named `end0` rather than `lan1`, and gets the same address.

Build: [`netboot/ipxe/build-on-t6.sh`](netboot/ipxe/build-on-t6.sh) (iPXE `21f9cda`, `CONFIG=t6`, embedded
[`t6-embed.ipxe`](netboot/ipxe/t6-embed.ipxe), ~7 min clean on the T6; it refuses an output that still contains `wfi`).
Copy `~/build/out/snp-t6.efi` to the netboot server as `tftp/arm64/snp.efi`.

### Running a netboot test

Everything runs on **rpi5-ai** (10.37.22.2): the `netboot-pxe` container (proxyDHCP + TFTP), the serial logger and the MQTT
power control. Steps:

```bash
# 1. Server: the container runs permanently (restart: unless-stopped). Check it:
ssh mtl@rpi5-ai.lan 'docker ps --filter name=netboot-pxe --format "{{.Status}}"'
#    Refresh the kernel/initrd/DTB served over TFTP after a kernel update on the T6:
netboot/fetch-artifacts.sh            # copies Image/initrd/DTB from the T6 straight to the Pi's tftp/armbian

# 2. Arm the T6 (file on the NVMe /boot; any failure falls back to the local boot).
#    The hook lives in boot.scr, so while EFI/GRUB is the default, select the script path first:
ssh t6 'sudo fw_setenv bootmeths script'
ssh t6 'printf "netboot=efi\nnetboot_server=10.37.22.2\n" | sudo tee /boot/netboot.env'   # or pxe | http | https
#    https also needs netboot_url=https://netboot.lambev.pro (see docs/boot-process.md, section 7)

# 3. Reboot and watch
ssh mtl@rpi5-ai.lan 'tail -f ~/t6-console/t6-console.log' &
ssh t6 sudo systemctl reboot          # or tools/jetkvm.sh cycle 5 for a cold start

# 4. Check, then disarm (otherwise every boot is a netboot)
ssh t6 'grep -o "netboot=[a-z-]*" /proc/cmdline'   # efi-ipxe or pxe-uboot
ssh t6 'sudo rm /boot/netboot.env; sudo fw_setenv bootmeths'
```

In this test the kernel and initrd come from the Pi, but the root filesystem is still the NVMe (`root=UUID=…` in `boot.ipxe` and
`pxelinux.cfg/default`). For a fully diskless boot, point `root=` at NFS or iSCSI. The proxyDHCP answers only ARM64 UEFI
clients (`client-arch 11`). Other machines on the LAN are ignored unless `dnsmasq.conf` gets matching `pxe-service` lines.

## 11. Boot chain inventory (verified 2026-11-28)

Every place the board can boot from or read boot data from, checked by content and checksum rather than assumed.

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

## 12. Saved boot order (U-Boot environment in SPI NOR)

Armbian's T6 board code stores the environment in SPI NOR at `0xC00000` (patch 0005), but two things stopped a saved
environment from ever working: `env_get_location()` needs the board model (an ADC reading) that is not available yet when the
environment is loaded, so it always chose `nowhere`; and `rk_board_late_init()` overwrote `boot_targets`/`fdtfile` on every boot.
[`u-boot/patches/0002-…honour-saved-environment…`](u-boot/patches/) fixes both.

Set up once from Linux (`libubootenv-tool`, config [`board/fw_env.config`](board/fw_env.config) → `/etc/fw_env.config`).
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

`bootcmd` is also saved in the env, as `pci enum; bootflow scan -lb` (2026-11-29; the previous value is in `~/bootcmd.before-20261129`
on the T6). Enumerating PCIe before the boot scan gives U-Boot's EFI subsystem a network handle; without it, EFI netboot fails with `r = 2`.

With `boot_targets="mmc0 nvme mmc1 pxe"` U-Boot scans the eMMC first, runs its `boot.scr`, and the hook hands over to the NVMe, as expected.
Change the order any time with `sudo fw_setenv boot_targets "..."`. Erase the env to return to the built-in defaults:
`sudo flash_erase /dev/mtd0 0xC00000 32`.

## 13. Published binaries

> **Running since 2026-11-29: `…-r8125phy-env-https`** (`FRAGMENTS=https u-boot/build-on-t6.sh`, SPI image sha256 `d67f0d58…`):
> the release below plus HTTPS for `wget` (mbedTLS, built-in ISRG Root X1, SHA-384). Not published as a release yet, because releases
> are GPG-signed by the maintainer. Previous SPI content: `~/build/out/spi-backup-20261129-before-https.bin` on the T6.
> Details and tests: [docs/boot-process.md](docs/boot-process.md), section 7.

GitHub release **`t6-u-boot-2026.07-r8125phy-env.1`**: the exact SPI image running on the test board, the eMMC/SD image from
the same tree, both patches, the final `.config`, `fw_env.config`, `BUILDINFO.txt` (every input pinned by commit and sha256)
and `SHA256SUMS` / `SHA512SUMS`, both GPG-signed (`*.asc`, key `41E0 584E 6600 9F77 7118 522B 2EFD E786 19DA 6B85`,
public key at https://github.com/mveplus.gpg). [`u-boot/build-on-t6.sh`](u-boot/build-on-t6.sh) rebuilds it from the pinned inputs.
The build embeds a timestamp, so rebuilt hashes differ.

## 14. Remote lab: power, video and serial without touching the board

Since 2026-11-29 the board sits on the switch, and nothing is plugged into the laptop:

| What | Where | How |
|---|---|---|
| SSH | `ssh t6` (10.37.23.13, first port) | as before |
| Serial console | sLogic UART0 on **rpi5-ai** (10.37.22.2), `/dev/ttyACM0` @1.5M | user service `t6-console` on the Pi logs everything to `~/t6-console/t6-console.log` |
| Power, HDMI, keyboard | **JetKVM** at http://10.37.22.50 with the DC power extension | web UI; power also over MQTT |
| Power over MQTT | `mqtt.lambev.pro:8883` (TLS), broker on rpi5-ai | [`tools/jetkvm.sh`](tools/jetkvm.sh) `status` / `on` / `off` / `cycle` |

```bash
tools/jetkvm.sh status                                     # online, DC V/A/W, HDMI signal
ssh mtl@rpi5-ai.lan 'tail -f ~/t6-console/t6-console.log'  # watch the console
tools/jetkvm.sh cycle 5                                    # cold boot, captured by the logger
ssh mtl@rpi5-ai.lan 'python3 -I ~/t6-console/serial-console.py ctrlc /dev/ttyACM0'
ssh mtl@rpi5-ai.lan 'touch ~/t6-console/t6-console.log.interrupt'   # stop the next autoboot
```

`send`/`ctrlc` work while the logger owns the port, because they only write. **Check the console before a power test**
(`send ... ""` should print a login prompt in the log): the sLogic's receive side can stall silently, as it did before the first
test cycle on 2026-11-29. Re-plug it from software instead of by hand:
`ssh mtl@rpi5-ai.lan 'systemctl --user stop t6-console; echo 0 | sudo tee /sys/bus/usb/devices/3-1/authorized; sleep 2; echo 1 | sudo tee /sys/bus/usb/devices/3-1/authorized; sleep 3; systemctl --user start t6-console'`
(3-1 is the sLogic's USB port on the Pi: `cat /sys/bus/usb/devices/3-1/product` prints `UARTx4 HS`).

Verified 2026-11-29: `tools/jetkvm.sh cycle 5` gave DDR training, then SPL and patched U-Boot from SPI, then env from SPI, then the NVMe bootflow,
then `Starting kernel`, then `nanopct6 login:` on serial. SSH answered about 25 s after power-on. Install or update the logger on the Pi:
`scp tools/serial-console.py rpi5-ai.lan:t6-console/`, `scp tools/rpi5/t6-console.service rpi5-ai.lan:.config/systemd/user/`,
then `systemctl --user daemon-reload && systemctl --user enable --now t6-console` (linger is on, so it runs without a login).

The broker, its users and ACLs (the `claude` user may only switch DC power), and how the logins are kept in
pi-fleet's age-encrypted secrets are documented in the lambev-pro-tls repo, `docs/mqtt.md`.

## Open issues / next steps

- **Wi-Fi not detected.** `lspci`-equivalent shows only the NVMe and two RTL8125. The card's Bluetooth
  (Intel, over USB) works, so the mini-PCIe slot on the 2301 board is probably not enabled in the
  device tree used by this image.
- **Report upstream:** iPXE's EFI `cpu_nap` uses `wfi`, which hangs under U-Boot (interrupts off). U-Boot registers only the
  EFI network device that exists at EFI init, so a NIC probed later gets no handle.
- **Upstream the patches** to U-Boot (rtl8169) and Armbian (both). For 0002, check the other nanopi6-series boards,
  which now also try SPI env first.

## Gotchas hit along the way

- `upgrade_tool LD` works without root, but writing needs `sudo` (the USB node is `root:root 0664`).
- A shell alias `sshpass='ssh -o ...'` on the host broke `sshpass` invocations: call `/usr/bin/sshpass` directly.
- `/etc/fstab` on Armbian is tab-separated: `grep ' / '` does not match.

## Repo layout

```
flash-armbian-t6.sh          host: build loader + flash eMMC in Maskrom
board/migrate-to-nvme.sh     board: clone system to NVMe, install hook
board/nvme-boot-hook.cmd     U-Boot script hook (prepended to /boot/boot.cmd); NVMe root is nvme ${nvme_root}=0:2
board/grub/                  GRUB on the ESP: kernel args + vendor-DTB snippet (/etc/default/grub.d, /etc/grub.d)
docs/boot-process.md         how the board boots: ROM to Linux, boot methods, EFI/GRUB, test switch (draft)
board/apply-boot-hook.sh     board: re-apply hook to NVMe + eMMC boot.cmd
tools/serial-console.py      host: 1.5 Mbaud serial logger / U-Boot command sender
tools/rpi5/t6-console.service  rpi5-ai: user service running the logger above
tools/jetkvm.sh              host: T6 DC power via JetKVM over MQTT (status/on/off/cycle)
docs/serial-console-excerpts.log  key serial console captures
docs/boot-flow.md            boot chain flowcharts, before/after patches 0001 + 0002
board/sshd_config.d/         sshd key-only drop-in
netboot/                     proxyDHCP + TFTP container for PXE / EFI netboot tests
netboot/ipxe/                iPXE snp.efi build for U-Boot EFI (NAP_NULL, embedded chain script)
u-boot/                      RTL8125 PHY patch + native T6 build script (SPI U-Boot)
```

Images, loader binaries and downloads are not committed (see `.gitignore`).
