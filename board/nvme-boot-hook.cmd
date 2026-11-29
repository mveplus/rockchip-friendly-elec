# --- nvme-primary hook (rockchip-friendly-elec) ---
# 1. Netboot test: if /boot/netboot.env exists on the NVMe, import it and try a
#    network boot (netboot=pxe | efi | http | https, netboot_server=<tftp ip>, optional ethact=...).
#    http/https: U-Boot wget fetches armbian/{Image,initrd.img,rk3588-nanopc-t6.dtb} from
#    netboot_url (default http://<netboot_server>:8081), then booti. https needs a U-Boot
#    built with WGET_HTTPS (u-boot/config/https.config). Kernel args: netboot_bootargs.
#    Runs on whichever device U-Boot picked first (live boot_targets: mmc1 nvme mmc0).
#    U-Boot's rtl8169 driver never powers up the RTL8125 PHY (BMCR power-down bit stays set),
#    Fixed by u-boot/patches/0001 (SPI U-Boot). For an unpatched U-Boot, opt in to the
#    manual workaround in netboot.env: netboot_phy_regs="0xf43000b8 0xf23000b8"
#    (PHY OCP register, MMIO+0xb8, of both NICs). Cable on the FIRST port (eth0) for TFTP.
#    On any failure, carry on with the local boot below.
# 2. If booted from eMMC/SD and an NVMe system marked with /boot/.nvme-primary
#    exists, boot it instead. Otherwise (or if it fails) boot this device as normal.
# NVMe layout since 2026-11-29: p1 = EFI system partition, p2 = Armbian root (with /boot).
setenv nvme_root 0:2
pci enum
nvme scan

if test -z "${netboot_done}" && test -e nvme ${nvme_root} /boot/netboot.env; then
	setenv netboot_done 1
	load nvme ${nvme_root} ${pxefile_addr_r} /boot/netboot.env && env import -t ${pxefile_addr_r} ${filesize}
	echo "netboot: mode=${netboot} server=${netboot_server}"
	setenv autoload no
	if test -n "${netboot_phy_regs}"; then
		for r in ${netboot_phy_regs}; do mw.l ${r} 0xd2001240; done
		sleep 4
	fi
	setenv ethact eth0
	usb start
	if dhcp; then
		setenv serverip ${netboot_server}
		if test "${netboot}" = "pxe"; then
			pxe get && pxe boot
		fi
		if test "${netboot}" = "efi"; then
			tftpboot ${fdt_addr_r} armbian/rk3588-nanopc-t6.dtb && tftpboot ${kernel_addr_r} arm64/snp.efi && bootefi ${kernel_addr_r} ${fdt_addr_r}
		fi
		if test "${netboot}" = "http" || test "${netboot}" = "https"; then
			if test -z "${netboot_url}"; then setenv netboot_url http://${netboot_server}:8081; fi
			if test -z "${netboot_bootargs}"; then
				setenv netboot_bootargs "root=UUID=ac9633df-4f5f-47b5-8e4e-f9dc968113f1 rootwait rootfstype=ext4 console=ttyS2,1500000 console=tty1 consoleblank=0 cma=256M"
			fi
			echo "netboot: fetching from ${netboot_url}"
			if wget ${kernel_addr_r} ${netboot_url}/armbian/Image && wget ${ramdisk_addr_r} ${netboot_url}/armbian/initrd.img && setenv netboot_initrd_size ${filesize} && wget ${fdt_addr_r} ${netboot_url}/armbian/rk3588-nanopc-t6.dtb; then
				setenv bootargs "${netboot_bootargs} netboot=${netboot}-uboot"
				booti ${kernel_addr_r} ${ramdisk_addr_r}:${netboot_initrd_size} ${fdt_addr_r}
			fi
		fi
	fi
	echo "netboot: failed, continuing with local boot"
fi

if test "${devtype}" != "nvme" && test -z "${nvme_hook_done}"; then
	setenv nvme_hook_done 1
	if test -e nvme ${nvme_root} /boot/.nvme-primary && test -e nvme ${nvme_root} /boot/boot.scr; then
		echo "nvme-primary: handing over to nvme ${nvme_root}"
		setenv hook_devtype "${devtype}"; setenv hook_devnum "${devnum}"
		setenv hook_bootpart "${distro_bootpart}"; setenv hook_prefix "${prefix}"; setenv hook_fdtfile "${fdtfile}"
		setenv devtype nvme; setenv devnum 0; setenv distro_bootpart 2; setenv prefix /boot/
		if load nvme ${nvme_root} ${scriptaddr} /boot/boot.scr; then source ${scriptaddr}; fi
		echo "nvme-primary: NVMe boot failed, falling back to ${hook_devtype} ${hook_devnum}"
		setenv devtype "${hook_devtype}"; setenv devnum "${hook_devnum}"
		setenv distro_bootpart "${hook_bootpart}"; setenv prefix "${hook_prefix}"
		setenv rootdev ""; setenv fdtfile "${hook_fdtfile}"
	fi
fi
# --- end nvme-primary hook ---
