# NanoPC-T6: Armbian, a patched U-Boot, EFI/GRUB and network boot, run as a remote lab

Bring-up and boot work on a FriendlyElec **NanoPC-T6** (Rockchip RK3588). Starting from a board with a blank SPI flash,
this repo covers:
- flashing Debian 13 (Armbian) over USB;
- moving the system to an NVMe SSD;
- fixing two U-Boot bugs (network and saved settings) and running the patched U-Boot from SPI flash;
- booting like a PC (U-Boot UEFI → GRUB);
- network booting four ways (PXE, iPXE/EFI, HTTP, verified HTTPS);
- running it all as a remote lab with serial console, KVM and power control.

Everything was done on the board itself (2026-11-28 and 2026-11-29). Every result here was checked on the hardware, and the
scripts reproduce it.

## Status at a glance (2026-11-29)

| | Current state |
|---|---|
| **Firmware** | Our U-Boot v2026.07 in SPI NOR: Armbian's build + patches [0001](u-boot/patches/0001-net-rtl8169-power-up-RTL8125-PHY-on-start.patch) (RTL8125 PHY power-up), [0002](u-boot/patches/0002-board-nanopi6-series-honour-saved-environment-on-the.patch) (saved environment), [0003](u-boot/patches/0003-boot-bootmeth-keep-global-bootmeths-last-in-a-custom-order.patch) (custom boot-method order crash), [0004](u-boot/patches/0004-efi_loader-scan-NVMe-before-registering-disks.patch) (UEFI finds the ESP on NVMe), [0005](u-boot/patches/0005-mbedtls-use-ARMv8-Crypto-Extensions-for-AES-GCM.patch) (HTTPS with the ARMv8 crypto instructions) + `PCI_INIT_R` (NICs visible to UEFI) + HTTPS for `wget`. Version `…-r8125phy-env-pci-https`, signed release [`….2`](https://github.com/mveplus/rockchip-friendly-elec/releases/tag/t6-u-boot-2026.07-r8125phy-env-pci-https.2) |
| **Settings** | Saved in SPI: `boot_targets=nvme mmc0 mmc1 pxe`, `bootcmd=bootflow scan -lb` (U-Boot's default), `tftpserverip=10.37.22.2` (U-Boot's own PXE fallback); edit from Linux with `fw_setenv` |
| **NVMe** | `p1` 512 MiB EFI system partition (GRUB), `p2` ext4 root: the main Armbian (Debian 13, vendor kernel 6.1) |
| **Default boot** | U-Boot UEFI boot manager → entry `Boot0002 GRUB` (ESP `EFI/BOOT/BOOTAA64.EFI`) → kernel EFI stub. Fallbacks: the removable path, then `boot.scr` |
| **Fallbacks** | NVMe → eMMC system → SD → PXE (`boot_targets`); the eMMC also keeps the original Armbian U-Boot |
| **Network boot** | `pxe`, `efi` (iPXE), `http` (22 MiB/s), `https` (verified, 8.3 MiB/s); armed per boot with `/boot/netboot.env` |
| **Boot time** | Cold power-on to SSH: 24–28 s from NVMe or eMMC, 35–45 s over HTTP/HTTPS/PXE, 83 s via iPXE. Kernel starts at 10–13 s; the hardware stages up to U-Boot take 1.7 s. [Every path measured](docs/boot-process.md#9-boot-timing-every-path-measured) |
| **Remote lab** | Serial console logged on a Raspberry Pi 5; JetKVM for screen, keyboard and DC power; power scriptable over MQTT/TLS |

## How it fits together

The boot chain ([details](docs/boot-process.md), [diagrams](docs/boot-flow.md)):

```mermaid
flowchart LR
    rom["Boot ROM<br>(in the SoC)"] --> idb["DDR init + U-Boot SPL<br>SPI 0x0"]
    idb --> fit["BL31 (TF-A) + U-Boot<br>SPI 0x60000"]
    fit --> env["saved env<br>SPI 0xC00000"]
    env --> scan["bootflow scan<br>nvme mmc0 mmc1 pxe"]
    scan -->|"default: efi"| grub["GRUB on NVMe ESP"] --> linux["Linux<br>(EFI stub)"]
    scan -.->|"fallback / tests: script"| scr["boot.scr + hook"]
    scr -.->|"booti"| linux
    scr -.->|"netboot.env"| net["PXE · iPXE · HTTP · HTTPS<br>from rpi5-ai"] -.-> linux
```

The test setup on the Dev network ([details](docs/lab-setup.md)):

```mermaid
flowchart LR
    laptop["Laptop<br>SSH, age keys"]
    subgraph pi["rpi5-ai 10.37.22.2"]
        con["serial logger"]
        netb["proxyDHCP + TFTP<br>HTTP :8081"]
        caddy["Caddy<br>HTTPS netboot.lambev.pro"]
        mqtt["Mosquitto<br>mqtt.lambev.pro"]
    end
    kvm["JetKVM<br>HDMI, keyboard,<br>DC power"]
    t6["NanoPC-T6<br>10.37.23.13"]
    laptop -- SSH --> t6
    laptop -- SSH --> pi
    con -- "USB serial 1.5 Mbaud" --> t6
    kvm -- "HDMI, USB, power" --> t6
    kvm <-- "MQTT/TLS" --> mqtt
    netb -- "boot files" --> t6
    caddy -- "boot files (TLS)" --> t6
```

## Everyday tasks

```bash
ssh t6                                                        # shell (key only)
ssh mtl@rpi5-ai.lan 'tail -f ~/t6-console/t6-console.log'     # serial console
tools/jetkvm.sh status | on | off | cycle 5                   # power (JetKVM over MQTT)
ssh mtl@rpi5-ai.lan 'touch ~/t6-console/t6-console.log.interrupt'   # stop at the U-Boot prompt on the next boot

ssh t6 'sudo fw_setenv bootmeths script'                      # next boots: boot.scr path (needed for netboot tests)
ssh t6 'sudo fw_setenv bootmeths'                             # back to the default EFI/GRUB path
ssh t6 'printf "netboot=http\nnetboot_server=10.37.22.2\n" | sudo tee /boot/netboot.env'   # arm a netboot test
ssh t6 'sudo rm /boot/netboot.env'                            # disarm
```

Rebuilding U-Boot (`u-boot/build-on-t6.sh`, ~1 min on the T6; `FRAGMENTS=https` for HTTPS), testing a build from RAM before
flashing it, and flashing SPI: [docs/u-boot.md](docs/u-boot.md). Recovery, from deleting `netboot.env` to Maskrom:
[docs/boot-process.md section 8](docs/boot-process.md#8-recovery-from-least-to-most-drastic).

## Problems found and fixed

Each was traced to its cause on the board (serial console, register reads, debug builds, source) before being fixed.

| Symptom | Cause | Fix | Details |
|---|---|---|---|
| U-Boot sees both NICs but never gets a link | U-Boot's `rtl8169` driver never powers up the RTL8125 PHY (BMCR power-down bit stays set) | patch **0001**, U-Boot in SPI | [netboot.md](docs/netboot.md#findings-2026-11-28-with-a-serial-console) |
| Saved U-Boot settings are ignored | board code picks the env location before the board model is known, then overwrites `boot_targets` | patch **0002** | [u-boot.md](docs/u-boot.md#3-saved-boot-order-u-boot-environment-in-spi-nor) |
| iPXE hangs after its banner | iPXE idles with `wfi`; U-Boot runs EFI apps with interrupts off, so it never wakes | iPXE built with `NAP_NULL` | [netboot.md](docs/netboot.md#efi-netboot-with-ipxe-fixed-2026-11-29) |
| iPXE exits with `Application failed, r = 2` | U-Boot's EFI starts during the boot scan, before PCIe exists, so the NIC gets no EFI handle | `CONFIG_PCI_INIT_R` in the build (always-on `t6` fragment; first worked around with `pci enum` in `bootcmd`) | [netboot.md](docs/netboot.md#efi-netboot-with-ipxe-fixed-2026-11-29) |
| After adding an ESP, U-Boot finds nothing on the NVMe | an ESP counts as "bootable", and then U-Boot scans only bootable partitions | root partition marked `LegacyBIOSBootable` | [boot-process.md](docs/boot-process.md#boot-methods-compiled-in) |
| Kernel panic `Attempted to kill init! exitcode=0x00000200` | a `boot=` marker on the kernel command line makes initramfs-tools run a missing script | marker renamed `t6boot=` | [boot-process.md](docs/boot-process.md#6a-default-uefi--grub-since-2026-11-29) |
| U-Boot HTTPS: `Certificate verification failed` | Let's Encrypt's ECDSA chain is signed with SHA-384, which U-Boot's mbedTLS lacked | `CONFIG_SHA384` in the `https` fragment | [boot-process.md](docs/boot-process.md#7-network-boot-paths) |
| U-Boot resets in a loop: `"Synchronous Abort" handler … far 0x30` after `No more bootdevs` | with a custom order that puts a global method first (`bootmeths="efi_mgr script"`), U-Boot runs `script` as a global method with no device (NULL pointer); also in upstream `master` | patch **0003**: global methods go last, as in the default order | [u-boot.md](docs/u-boot.md#patch-0003-custom-boot-method-order-crash) |
| UEFI boot entry ignored, then deleted | `efi_mgr` starts UEFI before the NVMe is scanned, sees no saved variables, and later writes the in-memory set back to the ESP | patch **0004**: `efi_disks_register()` scans the NVMe first (first worked around with `nvme scan` in `bootcmd`) | [u-boot.md](docs/u-boot.md#patch-0004-uefi-finds-the-esp-on-nvme) |
| U-Boot's own PXE fallback asks the router for files | lwIP DHCP sets `serverip` to the DHCP server; `tftpserverip` only from a different next-server | `tftpserverip=10.37.22.2`, saved in the env | [boot-process.md](docs/boot-process.md#boot-methods-compiled-in) |
| U-Boot HTTPS at 1.9 MiB/s | mbedTLS decrypts with table-based AES and GHASH; network buffers were ruled out by test | patch **0005**: AES-GCM with the ARMv8 Crypto Extensions, 8.3 MiB/s | [u-boot.md](docs/u-boot.md#patch-0005-https-with-the-armv8-crypto-instructions) |
| SPI boot hangs at `Checking hash(es) for Image atf-1 ... sha256` (first 0005 build) | `ARMV8_CRYPTO` also enables the CE SHA-256 code, which the SPL then uses and hangs in | CE SHA-1/SHA-256 kept off; the build refuses an SPL with CE code; recovered over Maskrom from the Pi | [u-boot.md](docs/u-boot.md#the-spl-hang-and-the-recovery) |
| Serial log silently empty during a power test | the sLogic adapter's receive side stalls | software USB re-plug on the Pi | [lab-setup.md](docs/lab-setup.md) |

## Documentation

| Document | Contents |
|---|---|
| [docs/boot-process.md](docs/boot-process.md) | How the board boots, ROM to Linux: storage layout, BL31/OP-TEE, boot methods, EFI/GRUB, test switch, network boot modes and speeds, recovery, measured boot times |
| [docs/boot-flow.md](docs/boot-flow.md) | Diagrams: before/after the U-Boot patches, and where everything lives now |
| [docs/lab-setup.md](docs/lab-setup.md) | The remote lab: serial, JetKVM, MQTT power control, flowchart |
| [docs/u-boot.md](docs/u-boot.md) | U-Boot capabilities, boot chain inventory, saved environment, builds, fragments, releases |
| [docs/netboot.md](docs/netboot.md) | Network boot rig and its history: PXE, the RTL8125 bug, iPXE/EFI, HTTP/HTTPS, running a test |
| [docs/bring-up.md](docs/bring-up.md) | First bring-up: Maskrom, flashing the eMMC, SSH hardening, NVMe migration, hardware accelerators |
| [docs/serial-console-excerpts.log](docs/serial-console-excerpts.log) | Key serial console captures behind the findings |

Related repos: the MQTT broker, Caddy and split DNS live in `lambev-pro-tls` (`docs/mqtt.md`); age-encrypted secrets
(including the board's console password) in `pi-fleet`.

## Hardware

| Item | Detail |
|---|---|
| Board | FriendlyElec NanoPC-T6, PCB rev **2301** (the original T6, not the LTS 2310) |
| SoC | Rockchip RK3588 |
| RAM | 16 GB LPDDR4X |
| eMMC | 256 GB FORESEE FEMDNN256G (230.5 GiB usable) |
| SPI NOR | 16 MB Winbond W25Q128FW (`/dev/mtd0`), shipped blank, now holds our U-Boot + environment |
| NVMe | WD Black SN750 500 GB (M.2 M-key, PCIe 3.0 x4) |
| Ethernet | 2× Realtek RTL8125 2.5 GbE (`lan1`, `lan2`; first port for network boot) |
| Wi-Fi/BT | mini-PCIe Wi-Fi 6E + BT 5.3 card (MPE-AXE3000H, Intel AX210) in the **miniPCIe slot, which carries USB only** (meant for 4G modems): BT works, Wi-Fi (PCIe) can't. For Wi-Fi use the **M.2 E-key** slot (PCIe 2.1 x1 + USB, M.2 2230 cards; controller `fe180000`, empty, hence `PCIe Link Fail`) or a USB adapter. See [Wi-Fi](#wi-fi-why-the-card-only-shows-bluetooth) |
| Debug UART | pads GND/TX/RX near the DC jack, 3.3 V, **1,500,000 baud** (Sipeed sLogic in UARTx4 HS mode) |

## Wi-Fi: why the card only shows Bluetooth

Checked 2026-11-29. It's a slot mismatch, not a driver or device-tree problem:

| Fact | Evidence |
|---|---|
| The M.2 E-key slot is PCIe 2.1 x1 + USB 2.0, for M.2 2230 Wi-Fi modules | FriendlyElec wiki, hardware spec |
| Controller `fe180000` (`pcie2x1l1`) is that M.2 E-key slot. It's empty, so every boot logs `PCIe-0 Link Fail` / `LTSSM 0x3`, which is harmless | upstream DT: its 3.3 V enable pin is `pcie_m2_1_pwren` (GPIO4_C2); the vendor DT calls the same rail `vdd_mpcie_3v3` |
| The T6 2301 also has a miniPCIe slot (for 4G LTE modules such as the Quectel EC20) | wiki power table "For the old T6 2301" |
| No PCIe controller is left for the miniPCIe slot: `fe150000` NVMe x4, `fe160000` disabled (shares the PCIe 3.0 lanes), `fe170000`/`fe190000` the two RTL8125s, `fe180000` M.2 E-key | `/proc/device-tree/pcie@*/status` |
| The AX210 sits on the always-on `vdd_4glte_3v3` rail; the E-key rail is off and has no users. Its Bluetooth enumerates on USB (`8087:0032`, OHCI `fc840000`) | `regulator_summary`, `lsusb` |
| Driver and firmware are present (`iwlwifi`, `iwlwifi-ty-a0-gf-a0-*.ucode`) | `/lib/firmware` |

So the miniPCIe slot only carries USB, and an AX210 in it can only ever show its Bluetooth half. For Wi-Fi: an M.2 2230 E-key
card (AX210 or the RTL8822CE FriendlyElec lists) in the M.2 E-key slot, or a USB Wi-Fi adapter.

## Open issues / next steps

- **Boot methods:** all built-in methods are now tested (`efi_mgr` with a real entry, `efi`, `script`, `extlinux`, `pxe`).
  The two follow-ups are done: patch 0004 (NVMe scanned before UEFI starts) and `tftpserverip` saved, so U-Boot's own PXE
  fallback works ([details](docs/boot-process.md#boot-methods-compiled-in)).
- **U-Boot's RTL8125 handling after a power state change:** after a warm reboot, U-Boot spends **22 s** probing the
  NICs (`Net:` at 27.5 s instead of 5.1 s), so a reboot takes ~48 s to SSH against ~27 s from cold. After a cold
  power-on, the link only reaches 100 Mbit (HTTP 11.3, TFTP 4 MiB/s; gigabit after a warm reboot). Linux is fine either way.
  Not investigated yet ([timings](docs/boot-process.md#warm-reboot-22-s-lost-in-u-boots-nic-probe)).
- **Boot-time quick wins (not done):** disable the empty M.2 E-key PCIe controller in U-Boot's DT (2.6–5.2 s), `GRUB_TIMEOUT=0`
  (3 s). [Table](docs/boot-process.md#where-the-time-could-be-won-not-done).
- **Remote recovery still needs a hand on MASK:** the T6's USB-C is now cabled to rpi5-ai, so a bad SPI image can be rewritten
  from the Pi, but entering Maskrom means holding the button at power-on. Wiring MASK to a Pi GPIO would make it fully remote.
- **Future test: OP-TEE as BL32.** BL31 has an OP-TEE dispatcher but no BL32 is loaded, hence `No OPTEE provided` and
  `Error initializing runtime service opteed_fast` on every boot (harmless; Linux: `optee: api uid mismatch`). Adding OP-TEE OS
  for the RK3588 (`TEE=tee.bin` in the U-Boot build) would enable an fTPM, secure storage and TEE-backed keys. It changes
  what the SPL loads, so test it with someone at the board ([BL32 in boot-process.md](docs/boot-process.md)).
- Version strings of new builds end in `-dirty` rather than `+` (cosmetic: the Armbian patches modify tracked files).

## Gotchas hit along the way

- `upgrade_tool LD` works without root, but writing needs `sudo` (the USB node is `root:root 0664`).
- A shell alias `sshpass='ssh -o ...'` on the host broke `sshpass` invocations: call `/usr/bin/sshpass` directly.
- `/etc/fstab` on Armbian is tab-separated: `grep ' / '` does not match.
- An empty Enter at the U-Boot prompt repeats the previous command: send Ctrl-C instead.
- Debian's GRUB scripts don't support device trees: the vendor DTB is loaded by [`board/grub/09_nanopc-t6-devicetree`](board/grub/).
- iPXE's dependency tracking can miss a newly added `config/local` header: build from clean ([`netboot/ipxe/build-on-t6.sh`](netboot/ipxe/build-on-t6.sh) does).

## Repo layout

```
flash-armbian-t6.sh            host: build Maskrom loader + flash the eMMC
board/migrate-to-nvme.sh       board: clone system to NVMe (original one-partition layout, see note inside)
board/nvme-boot-hook.cmd       U-Boot script hook in boot.cmd: netboot tests (pxe/efi/http/https), eMMC→NVMe handover
board/apply-boot-hook.sh       board: re-apply the hook to boot.cmd on NVMe (p2) and eMMC
board/grub/                    GRUB on the ESP: kernel args + vendor-DTB snippet
board/extlinux/                example extlinux.conf (tested with bootmeths=extlinux)
board/fw_env.config            fw_printenv/fw_setenv config (SPI env @ 0xC00000)
board/sshd_config.d/           sshd key-only drop-in
u-boot/build-on-t6.sh          native, pinned U-Boot build (Armbian inputs + our patches, FRAGMENTS=...)
u-boot/patches/                0001 RTL8125 PHY power-up, 0002 saved environment, 0003 bootmeth order crash, 0004 ESP on NVMe, 0005 HTTPS AES-GCM on ARMv8 CE
u-boot/config/                 build fragments: t6 (always: PCI_INIT_R), https (optional) + ISRG Root X1 (DER)
netboot/                       rpi5-ai stack: proxyDHCP + TFTP, busybox HTTP :8081, TFTP tree
netboot/ipxe/                  iPXE snp.efi build for U-Boot EFI (NAP_NULL, embedded chain script)
tools/jetkvm.sh                host: T6 DC power via JetKVM over MQTT (status/on/off/cycle)
tools/serial-console.py        1.5 Mbaud serial logger / U-Boot command sender
tools/rpi5/t6-console.service  rpi5-ai: user service running the logger
docs/                          see Documentation above
```

Images, loader binaries and downloads are not committed (see `.gitignore`).
