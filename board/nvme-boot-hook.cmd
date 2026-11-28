# --- nvme-primary hook (rockchip-friendly-elec) ---
# 1. Netboot test: if /boot/netboot.env exists on the NVMe, import it and try a
#    network boot (netboot=pxe | efi, netboot_server=<tftp ip>, optional ethact=...).
#    On any failure, carry on with the local boot below.
# 2. If an NVMe system marked with /boot/.nvme-primary exists, boot it instead.
#    Otherwise (or if it fails) carry on and boot this device as normal.
if test "${devtype}" != "nvme" && test -z "${nvme_hook_done}"; then
	setenv nvme_hook_done 1
	pci enum
	nvme scan

	if test -e nvme 0:1 /boot/netboot.env; then
		load nvme 0:1 ${pxefile_addr_r} /boot/netboot.env && env import -t ${pxefile_addr_r} ${filesize}
		echo "netboot: mode=${netboot} server=${netboot_server}"
		setenv autoload no
		if dhcp; then
			setenv serverip ${netboot_server}
			if test "${netboot}" = "pxe"; then
				pxe get && pxe boot
			fi
			if test "${netboot}" = "efi"; then
				tftpboot ${fdt_addr_r} armbian/rk3588-nanopc-t6.dtb && tftpboot ${kernel_addr_r} arm64/ipxe.efi && bootefi ${kernel_addr_r} ${fdt_addr_r}
			fi
		fi
		echo "netboot: failed, continuing with local boot"
	fi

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
