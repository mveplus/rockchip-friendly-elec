#!/usr/bin/env bash
# Usage: [METHODS="nvme-efimgr ..."] [OUT=file.jsonl] tools/boot-bench.sh   (needs tools/rpi5/t6-boottime.py in ~/t6-console/ on rpi5-ai)
# Changes the U-Boot env and /boot/netboot.env on the T6; emmc-script leaves boot_targets=mmc0 (restore afterwards).
# Boot-time benchmark: each method 2x cold (DC) + 1x warm (reboot). Results: JSON lines in $OUT.
set -u
SP=${SP:-.}
OUT=${OUT:-$SP/boot-timing.jsonl}
PI=mtl@rpi5-ai.lan
EXT=$(cd "$(dirname "$0")/.." && pwd)/board/extlinux/extlinux.conf.example
T6="ssh -o BatchMode=yes -o ConnectTimeout=5 t6"
METHODS="${METHODS:-nvme-efimgr nvme-efi nvme-script nvme-extlinux net-pxe net-efi net-http net-https emmc-script}"

configure() { # runs on the NVMe system
	local m=$1 env="" meths="" targets="nvme mmc0 mmc1 pxe" ext=0
	case $m in
	nvme-efimgr) ;;
	nvme-efi) meths=efi ;;
	nvme-script) meths=script ;;
	nvme-extlinux) meths=extlinux; ext=1 ;;
	net-pxe) meths=script; env="netboot=pxe\nnetboot_server=10.37.22.2" ;;
	net-efi) meths=script; env="netboot=efi\nnetboot_server=10.37.22.2" ;;
	net-http) meths=script; env="netboot=http\nnetboot_server=10.37.22.2" ;;
	net-https) meths=script; env="netboot=https\nnetboot_server=10.37.22.2\nnetboot_url=https://netboot.lambev.pro" ;;
	emmc-script) meths=script; targets="mmc0" ;;
	esac
	$T6 "sudo rm -f /boot/netboot.env /boot/extlinux/extlinux.conf; sudo rmdir /boot/extlinux 2>/dev/null
		[ -n '$env' ] && printf '$env\n' | sudo tee /boot/netboot.env >/dev/null
		if [ -n '$meths' ]; then sudo fw_setenv bootmeths '$meths'; else sudo fw_setenv bootmeths; fi
		sudo fw_setenv boot_targets '$targets'; true" || return 1
	if [ $ext = 1 ]; then $T6 "sudo mkdir -p /boot/extlinux && sudo tee /boot/extlinux/extlinux.conf >/dev/null" < "$EXT"; fi
	$T6 "sudo fw_printenv bootmeths boot_targets 2>&1 | tr '\n' ' '; cat /boot/netboot.env 2>/dev/null | tr '\n' ' '"; echo
}

linux_info() { # after a boot: wait for systemd, then collect
	local i
	for i in $(seq 1 60); do
		$T6 'systemd-analyze >/dev/null 2>&1' && break
		sleep 2
	done
	$T6 'python3 - <<"PY"
import json, subprocess as sp
def run(c): return sp.run(c, shell=True, capture_output=True, text=True).stdout.strip()
cl = run("cat /proc/cmdline").split()
print(json.dumps({"analyze": run("systemd-analyze | head -1"),
  "root": run("findmnt -no SOURCE /"),
  "marks": [a for a in cl if a.startswith(("t6boot=", "netboot="))],
  "blame": run("systemd-analyze blame | head -4").splitlines(),
  "chain": run("systemd-analyze critical-chain --no-pager | sed -n 4,9p").splitlines(),
  "link": run("cat /sys/class/net/lan1/speed")}))
PY'
}

wait_powerdown() {
	local off; off=$(ssh $PI 'stat -c %s ~/t6-console/t6-console.log')
	$T6 'sudo systemctl poweroff' >/dev/null 2>&1
	for _ in $(seq 1 60); do
		ssh $PI "tail -c +$((off+1)) ~/t6-console/t6-console.log | grep -aq 'reboot: Power down'" && return 0
		sleep 2
	done
	return 1
}

one() { # <method> cold|warm
	local m=$1 mode=$2 r info
	if [ $mode = cold ]; then
		wait_powerdown || { echo "no power-down" >&2; return 1; }
		sleep 2
		r=$(ssh $PI "python3 -I ~/t6-console/t6-boottime.py cold $m")
	else
		ssh $PI "python3 -I ~/t6-console/t6-boottime.py warm $m" > $SP/warm.json &
		local p=$!
		sleep 1
		$T6 'sudo systemctl reboot' >/dev/null 2>&1
		wait $p; r=$(cat $SP/warm.json)
	fi
	info=$(linux_info)
	echo "{\"run\": $r, \"linux\": ${info:-null}}" >> $OUT
	echo "$m $mode: $(echo "$r" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["t"])') | $(echo "${info:-null}" | python3 -c 'import json,sys; d=json.load(sys.stdin) or {}; print(d.get("analyze"), d.get("marks"), d.get("root"), d.get("link"))')"
	echo "$r" | grep -q '"ssh": null' && return 1
	return 0
}

for m in $METHODS; do
	echo "== $m: $(configure $m)"
	for mode in cold cold warm; do
		one $m $mode || { echo "STOP: $m $mode failed"; exit 1; }
	done
done
echo DONE
