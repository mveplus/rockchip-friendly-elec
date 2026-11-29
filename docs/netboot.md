# Network boot: PXE, iPXE/EFI, HTTP and HTTPS

> The test rig and its history. The current list of modes, speeds and the `netboot.env` format are in
> [boot-process.md section 7](boot-process.md#7-network-boot-paths); the lab layout is in [lab-setup.md](lab-setup.md).

## Network boot test rig (PXE, EFI, HTTP, HTTPS)

Since 2026-11-29 there are four modes, all armed by `/boot/netboot.env` and run by the `boot.scr` hook:

| Mode | Server side | Status |
|---|---|---|
| `pxe` | `netboot-pxe` proxyDHCP + TFTP, `pxelinux.cfg/default` | works (patch 0001) |
| `efi` | TFTP `arm64/snp.efi` (iPXE, `NAP_NULL`) → `boot.ipxe` | works (below: two bugs fixed) |
| `http` | `netboot-http` busybox httpd `:8081` | works with the stock U-Boot, 22 MiB/s |
| `https` | Caddy `https://netboot.lambev.pro` → `:8081` | needs the `https` U-Boot build (in SPI), 8.3 MiB/s (patch 0005), verified TLS |

While EFI/GRUB is the default boot path, run `sudo fw_setenv bootmeths script` first, because the hook lives in `boot.scr`.
Formats, speeds and the HTTPS details: [boot-process.md section 7](boot-process.md#7-network-boot-paths).

The original rig, as first built:

[`netboot/`](../netboot/) is a separate dnsmasq container meant to run next to an existing DNS-only dnsmasq and Caddy
on a home server (here a Raspberry Pi 5 on the same /23 as the T6):

- `port=0`: DNS off, so the existing dnsmasq keeps `:53`.
- `dhcp-range=...,proxy`: **proxyDHCP** only. The router keeps leasing addresses; this only adds boot info.
- Only answers **ARM64 UEFI** clients (`client-arch 11`), so x86 PCs on the LAN are ignored.
- TFTP serves `pxelinux.cfg/default` (U-Boot extlinux), `boot.ipxe`, `arm64/ipxe.efi` (official iPXE build)
  and the Armbian kernel/initrd/DTB copied from the T6 by [`netboot/fetch-artifacts.sh`](../netboot/fetch-artifacts.sh).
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

[`board/apply-boot-hook.sh`](../board/apply-boot-hook.sh) re-applies the hook to `boot.cmd` on both NVMe and eMMC.

### Findings (2026-11-28, with a serial console)

Serial console: debug UART pads **GND / TX / RX** on the underside near the DC jack, 3.3 V, **1,500,000 baud**.
A Sipeed sLogic in "UARTx4 HS" mode works (a Bus Pirate v4 cannot do 1.5 Mbaud). [`tools/serial-console.py`](../tools/serial-console.py)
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
**Automatic PXE boot from the hook is verified.** Serial excerpts: [`docs/serial-console-excerpts.log`](serial-console-excerpts.log).

### Proper fix: patched U-Boot in SPI NOR (done)

[`u-boot/patches/0001-net-rtl8169-power-up-RTL8125-PHY-on-start.patch`](../u-boot/patches/0001-net-rtl8169-power-up-RTL8125-PHY-on-start.patch):
in `rtl8169_eth_start()`, for device `0x8125`, read BMCR through the PHY OCP window. If `BMCR_PDOWN` is set, clear it, enable and
restart autonegotiation, then wait up to 4 s for link (BMSR read twice, latched-low).

[`u-boot/build-on-t6.sh`](../u-boot/build-on-t6.sh) rebuilds Armbian's U-Boot **natively on the T6** (~1 min, 8 cores):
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
- Recovery if a future SPI U-Boot fails: Maskrom over USB, then rewrite the SPI with a known-good image. Done for real on
  2026-11-29 from rpi5-ai: [boot-process.md section 8](boot-process.md#8-recovery-from-least-to-most-drastic).

### EFI netboot with iPXE (fixed 2026-11-29)

`netboot=efi` now boots unattended: the hook starts iPXE's `snp.efi`, which uses U-Boot's EFI network interface, runs a real
PXE DHCP (answered by the proxyDHCP), chains `boot.ipxe` and starts Linux through its EFI stub (`netboot=efi-ipxe` on the
kernel command line, `/sys/firmware/efi` present). Debugged over serial with iPXE debug builds (`DEBUG=efi_init,snpnet,...`)
and a throwaway trace patch. There were two separate bugs:

1. **The hang after the banner was iPXE's idle instruction.** On EFI, iPXE idles with `cpu_halt()`, which is `wfi` on ARM.
   That's fine on EDK2, where the timer interrupt wakes the CPU, but U-Boot runs EFI applications with interrupts disabled, so
   `wfi` never returns. Proof: an embedded `echo T0; sleep 1; echo T1` printed T0 only, Ctrl-C was ignored, and a trace
   showed the first network poll complete and then nothing. iPXE's tick count also stayed at 0 throughout.
   **Fix:** build with `NAP_NULL` ([`netboot/ipxe/config/local/nap.h`](../netboot/ipxe/config/local/nap.h)). The timer and
   DHCP then work at once. This also explains the "full `ipxe.efi` hangs in its Realtek driver" note above: same idle loop.
2. **`## Application failed, r = 2` was U-Boot starting EFI before PCIe existed.** `bootcmd` is `bootflow scan`, and its
   EFI boot-manager method initialises U-Boot's EFI subsystem *before* the hook's `pci enum`. `efi_net_register(eth_get_dev())`
   runs only at that point, so with no NIC yet there is no EFI network handle, U-Boot can't resolve the image's device path,
   and iPXE's `efi_init` fails with `could not get loaded image's device path` (`EFI_INVALID_PARAMETER` = 2). Reproduced at the
   prompt with `efidebug dh` before `pci enum` (0 network handles, same `r = 2`).
   **Workaround (first):** saved env `bootcmd=pci enum; bootflow scan -lb`.
   **Fix (since 2026-11-29 evening):** `CONFIG_PCI_INIT_R=y` in the always-on `t6` build fragment, so PCIe is enumerated right
   after U-Boot starts. U-Boot now prints `Net: eth0: eth_rtl8169, eth1: eth_rtl8169` (was `No ethernet found`), `efidebug dh`
   shows the network handle before anything else has run, and `bootcmd` is back to the default `bootflow scan -lb`.
   Verified with `bootmeths="efi_mgr script"` (EFI started by `efi_mgr` before the hook): iPXE configures `net0`, Linux has
   `netboot=efi-ipxe`.

Smaller fixes: the main DHCP's `next-server` is the router, so [`boot.ipxe`](../netboot/tftp/boot.ipxe) and the embedded script
prefer `${proxydhcp/next-server}`. The U-Boot SNP rejects `StationAddress`/`ReceiveFilters` (`Unsupported`), which iPXE tolerates.
Under EFI the NIC is named `end0` rather than `lan1`, and gets the same address.

Build: [`netboot/ipxe/build-on-t6.sh`](../netboot/ipxe/build-on-t6.sh) (iPXE `21f9cda`, `CONFIG=t6`, embedded
[`t6-embed.ipxe`](../netboot/ipxe/t6-embed.ipxe), ~7 min clean on the T6; it refuses an output that still contains `wfi`).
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
