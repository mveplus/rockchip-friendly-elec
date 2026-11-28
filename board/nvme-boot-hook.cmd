# --- nvme-primary hook (rockchip-friendly-elec) ---
# 1. Netboot test: if /boot/netboot.env exists on the NVMe, import it and try a
#    network boot (netboot=pxe | efi, netboot_server=<tftp ip>, optional ethact=...).
#    Runs on whichever device U-Boot picked first (live boot_targets: mmc1 nvme mmc0).
#    U-Boot's rtl8169 driver never powers up the RTL8125 PHY (BMCR power-down bit stays set),
#    so we clear it via the PHY OCP register (MMIO+0xb8) of both NICs before dhcp.
#    BAR addresses are the ones U-Boot 2026.07 assigns on the T6 (override in netboot.env:
#    netboot_phy_regs="0xf43000b8 0xf23000b8"). Cable on the FIRST port (eth0) for TFTP.
#    On any failure, carry on with the local boot below.
# 2. If booted from eMMC/SD and an NVMe system marked with /boot/.nvme-primary
#    exists, boot it instead. Otherwise (or if it fails) boot this device as normal.
pci enum
nvme scan

if test -z "${netboot_done}" && test -e nvme 0:1 /boot/netboot.env; then
	setenv netboot_done 1
	load nvme 0:1 ${pxefile_addr_r} /boot/netboot.env && env import -t ${pxefile_addr_r} ${filesize}
	echo "netboot: mode=${netboot} server=${netboot_server}"
	setenv autoload no
	test -n "${netboot_phy_regs}" || setenv netboot_phy_regs "0xf43000b8 0xf23000b8"
	for r in ${netboot_phy_regs}; do mw.l ${r} 0xd2001240; done
	sleep 4
	setenv ethact eth0
	usb start
	if dhcp; then
		setenv serverip ${netboot_server}
		if test "${netboot}" = "pxe"; then
			pxe get && pxe boot
		fi
		if test "${netboot}" = "efi"; then
			tftpboot ${fdt_addr_r} armbian/rk3588-nanopc-t6.dtb && tftpboot ${kernel_addr_r} arm64/snponly.efi && bootefi ${kernel_addr_r} ${fdt_addr_r}
		fi
	fi
	echo "netboot: failed, continuing with local boot"
fi

if test "${devtype}" != "nvme" && test -z "${nvme_hook_done}"; then
	setenv nvme_hook_done 1
	if test -e nvme 0:1 /boot/.nvme-primary && test -e nvme 0:1 /boot/boot.scr; then
		echo "nvme-primary: handing over to nvme 0:1"
		setenv hook_devtype "${devtype}"; setenv hook_devnum "${devnum}"
		setenv hook_bootpart "${distro_bootpart}"; setenv hook_prefix "${prefix}"; setenv hook_fdtfile "${fdtfile}"
		setenv devtype nvme; setenv devnum 0; setenv distro_bootpart 1; setenv prefix /boot/
		if load nvme 0:1 ${scriptaddr} /boot/boot.scr; then source ${scriptaddr}; fi
		echo "nvme-primary: NVMe boot failed, falling back to ${hook_devtype} ${hook_devnum}"
		setenv devtype "${hook_devtype}"; setenv devnum "${hook_devnum}"
		setenv distro_bootpart "${hook_bootpart}"; setenv prefix "${hook_prefix}"
		setenv rootdev ""; setenv fdtfile "${hook_fdtfile}"
	fi
fi
# --- end nvme-primary hook ---
