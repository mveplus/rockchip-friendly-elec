# NanoPC-T6 boot flow: before and after the U-Boot patches

Diagrams of the boot chain on the NanoPC-T6 as it was after flashing Armbian, and as it is now with the patched U-Boot
in SPI NOR. Background and logs are in [u-boot.md](u-boot.md), [netboot.md](netboot.md) and the [serial console excerpts](serial-console-excerpts.log).
The full boot sequence from ROM to Linux, including the EFI/GRUB path added on 2026-11-29, is described in [boot-process.md](boot-process.md).

- **Patch 0001** [`net: rtl8169: power up RTL8125 PHY on start`](../u-boot/patches/0001-net-rtl8169-power-up-RTL8125-PHY-on-start.patch)
- **Patch 0002** [`board: nanopi6-series: honour saved environment on the T6`](../u-boot/patches/0002-board-nanopi6-series-honour-saved-environment-on-the.patch)
- **Patch 0003** [`boot: bootmeth: keep global bootmeths last in a custom order`](../u-boot/patches/0003-boot-bootmeth-keep-global-bootmeths-last-in-a-custom-order.patch) (2026-11-29; plus `CONFIG_PCI_INIT_R`, see [u-boot.md](u-boot.md#build-fragments))
- **Patch 0004** [`efi_loader: scan NVMe before registering disks`](../u-boot/patches/0004-efi_loader-scan-NVMe-before-registering-disks.patch) (2026-11-29)
- **Patch 0005** [`mbedtls: use the ARMv8 Crypto Extensions for AES-GCM`](../u-boot/patches/0005-mbedtls-use-ARMv8-Crypto-Extensions-for-AES-GCM.patch) (2026-11-29, HTTPS speed only)

## 1. Before: Armbian 26.11.3 as flashed

```mermaid
flowchart TD
    ROM["RK3588 boot ROM<br/>tries SPI NOR → eMMC → SD"]
    SPI0["SPI NOR (16 MiB)<br/><b>blank</b>"]
    EMMC["eMMC raw area @ sector 64<br/>Armbian U-Boot v2026.07 (unpatched)"]
    ENV["env_get_location()<br/>board model unknown yet (ADC)<br/>→ ENVL_NOWHERE"]
    DEF["Built-in default environment"]
    LATE["rk_board_late_init()<br/><b>always</b> sets boot_targets =<br/>mmc1 nvme mmc0 scsi usb pxe dhcp spi<br/>and fdtfile"]
    SCAN["bootflow scan<br/>SD → NVMe → eMMC → … → pxe → dhcp"]
    NVME["NVMe /boot/boot.scr → kernel<br/>(root on NVMe)"]
    NET["pxe / dhcp / tftp on onboard RTL8125"]
    DEAD["PHY stays powered down (BMCR 0x1840)<br/><b>no link, no LEDs, no packets</b>"]

    ROM -->|nothing valid| SPI0
    SPI0 --> EMMC
    EMMC --> ENV -->|"Loading Environment from nowhere"| DEF --> LATE --> SCAN
    SCAN -->|found first| NVME
    SCAN -.->|if reached| NET --> DEAD

    classDef bad fill:#f8d7da,stroke:#b02a37,color:#58151c;
    classDef neutral fill:#e9ecef,stroke:#6c757d,color:#212529;
    class DEAD,SPI0 bad;
    class DEF,LATE neutral;
```

Problems: no network boot (no link on either 2.5 GbE port), and no way to save a boot order. Even a valid saved
environment would be ignored (not loaded) and then overwritten (`boot_targets`, `fdtfile`).

## 2. After: patched U-Boot in SPI NOR

```mermaid
flowchart TD
    ROM["RK3588 boot ROM<br/>tries SPI NOR → eMMC → SD"]
    SPI["SPI NOR @ 0<br/>U-Boot v2026.07 + Armbian patches<br/>+ <b>0001</b> + <b>0002</b> (-r8125phy-env)"]
    EMMC["eMMC raw area<br/>Armbian U-Boot (fallback, unused)"]
    ENV["env_get_location() <b>[0002]</b><br/>model unknown → try SPI first"]
    VALID{"valid env in SPI<br/>@ 0xC00000?"}
    SAVED["Saved environment<br/>(fw_setenv / saveenv)"]
    DEF["Built-in defaults<br/>(blank SPI env, as before)"]
    LATE["rk_board_late_init() <b>[0002]</b><br/>sets boot_targets/fdtfile<br/>only if env is NOT from storage"]
    SCAN["bootflow scan using saved boot_targets<br/>e.g. nvme mmc0 mmc1 pxe"]
    NVME["NVMe /boot/boot.scr → kernel"]
    START["NIC start: rtl8169_eth_start() <b>[0001]</b><br/>BMCR power-down? → clear, restart autoneg,<br/>wait ≤ 4 s for link"]
    NET["DHCP (router) → TFTP (Pi proxyDHCP/TFTP)<br/>→ pxe boot kernel"]

    ROM -->|valid image| SPI
    ROM -.->|only if SPI erased| EMMC
    SPI --> ENV --> VALID
    VALID -->|yes| SAVED --> LATE
    VALID -->|no| DEF --> LATE
    LATE --> SCAN
    SCAN -->|nvme| NVME
    SCAN -->|pxe / dhcp, or netboot.env hook| START --> NET

    classDef good fill:#d1e7dd,stroke:#146c43,color:#0a3622;
    classDef neutral fill:#e9ecef,stroke:#6c757d,color:#212529;
    class SPI,ENV,LATE,START,NET,SAVED good;
    class EMMC,DEF neutral;
```

## 3. Patch 0001: NIC start sequence

```mermaid
flowchart LR
    subgraph before["Before"]
        direction TB
        B1["dhcp / tftp / EFI SNP start"] --> B2["rtl8169_eth_start()"]
        B2 --> B3["init rings, enable TX/RX"]
        B3 --> B4["PHY untouched<br/>BMCR = 0x1840 (PDOWN)"]
        B4 --> B5["no link → DHCP fails instantly"]
    end
    subgraph after["After (0001)"]
        direction TB
        A1["dhcp / tftp / EFI SNP start"] --> A2["rtl8169_eth_start()"]
        A2 --> A3{"RTL8125?<br/>(device 0x8125)"}
        A3 -->|yes| A4["read BMCR via PHY OCP<br/>MMIO+0xb8, OCP 0xa400"]
        A4 --> A5{"BMCR_PDOWN?"}
        A5 -->|yes| A6["clear PDOWN, set ANENABLE|ANRESTART<br/>'RTL8125 PHY was powered down, powering up'"]
        A5 -->|no| A7
        A6 --> A7["poll BMSR link (≤ 4 s)"]
        A3 -->|no| A8
        A7 --> A8["init rings, enable TX/RX"]
        A8 --> A9["link up → DHCP bound in ms"]
    end
    classDef bad fill:#f8d7da,stroke:#b02a37,color:#58151c;
    classDef good fill:#d1e7dd,stroke:#146c43,color:#0a3622;
    class B4,B5 bad;
    class A6,A9 good;
```

Core of the diff (`drivers/net/rtl8169.c`):

```diff
 static int rtl8169_eth_start(struct udevice *dev)
 {
+	struct pci_child_plat *pplat = dev_get_parent_plat(dev);
 	struct eth_pdata *plat = dev_get_plat(dev);
 	struct rtl8169_private *priv = dev_get_priv(dev);
 
+	if (pplat->device == 0x8125) {
+		ioaddr = priv->iobase;
+		r8125_phy_power_up(dev);   /* clear BMCR_PDOWN, restart autoneg, wait for link */
+	}
+
 	rtl8169_common_start(dev, plat->enetaddr, priv->iobase);
```

## 4. Patch 0002: environment load and board defaults

```mermaid
flowchart LR
    subgraph before["Before"]
        direction TB
        b1["env load"] --> b2{"board model known?<br/>(ADC, not ready yet)"}
        b2 -->|"no (always)"| b3["ENVL_NOWHERE<br/>SPI never read"]
        b3 --> b4["rk_board_late_init():<br/>overwrite boot_targets + fdtfile"]
        b4 --> b5["saved boot order impossible"]
    end
    subgraph after["After (0002)"]
        direction TB
        a1["env load"] --> a2{"T6 or model unknown?"}
        a2 -->|yes| a3["prio 0: ENVL_SPI_FLASH<br/>prio 1: ENVL_NOWHERE"]
        a3 --> a4{"valid env?"}
        a4 -->|yes| a5["gd->env_valid = ENV_VALID"]
        a4 -->|no| a6["defaults (unchanged behaviour)"]
        a5 --> a7["rk_board_late_init():<br/>keep saved boot_targets / fdtfile"]
        a6 --> a8["rk_board_late_init():<br/>set board defaults"]
    end
    classDef bad fill:#f8d7da,stroke:#b02a37,color:#58151c;
    classDef good fill:#d1e7dd,stroke:#146c43,color:#0a3622;
    class b3,b5 bad;
    class a3,a7 good;
```

Core of the diff (`board/friendlyelec/nanopi6-series-rk3588s/nanopi6-series-rk3588s.c`):

```diff
-	if (is_t6(model))
+	if (is_t6(model) || !model)
 		return prio == 0 ? ENVL_SPI_FLASH : prio == 1 ? ENVL_NOWHERE : ENVL_UNKNOWN;
 ...
-	env_set("boot_targets", boot_targets);
-	env_set("fdtfile", fdtfile);
+	if (!env_from_storage() || !env_get("boot_targets"))
+		env_set("boot_targets", boot_targets);
+	if (!env_from_storage() || !env_get("fdtfile"))
+		env_set("fdtfile", fdtfile);
```

`env_from_storage()` returns `gd->env_valid == ENV_VALID` and is guarded by `CONFIG_IS_ENABLED(ENV_SUPPORT)`, because
the SPL also compiles this file and has no `env_valid`.

## 5. Where everything lives now (2026-11-29)

```mermaid
flowchart LR
    subgraph SPI["SPI NOR W25Q128FW 16 MiB"]
        s1["0 – 3.7 MiB<br/>patched U-Boot …-r8125phy-env-pci-https"]
        s2["12 MiB, 128 KiB: U-Boot env<br/>boot_targets=nvme mmc0 mmc1 pxe<br/>bootcmd=bootflow scan -lb<br/>tftpserverip=10.37.22.2"]
    end
    subgraph NVME["NVMe WD SN750 500 GB"]
        n1["p1 ESP FAT32 512 MiB<br/>EFI/BOOT/BOOTAA64.EFI (GRUB)<br/>ubootefi.var"]
        n2["p2 armbi_nvme ext4 (LegacyBIOSBootable)<br/>/boot: kernel, initrd, DTB, grub.cfg,<br/>boot.scr + hook · / : main system"]
    end
    subgraph EMMC["eMMC 256 GB"]
        e1["sector 64…<br/>Armbian U-Boot (fallback)"]
        e2["p1 armbi_root<br/>Armbian (fallback system)"]
    end
    subgraph LAN["LAN"]
        r1["Router: DHCP"]
        p1["rpi5-ai: proxyDHCP + TFTP,<br/>HTTP :8081, HTTPS netboot.lambev.pro"]
    end
    s1 --> s2
    s1 -->|"default: efi method"| n1
    n1 -->|"GRUB reads"| n2
    s1 -.->|"fallback: script method"| n2
    s1 -.->|"mmc0"| e2
    n2 -.->|"netboot.env (bootmeths=script)"| r1
    r1 -.-> p1
    linux["Linux: fw_printenv / fw_setenv<br/>(/etc/fw_env.config)"] -.->|edits| s2
```
