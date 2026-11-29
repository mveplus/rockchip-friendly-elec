# Test setup on the Dev network

How the NanoPC-T6 is reached, powered and network-booted without anyone touching it. Status 2026-11-29.

```mermaid
flowchart LR
    laptop["Laptop (Fedora)<br>Wi-Fi 'Dev' 10.37.23.226<br>Claude Code, age keys"]
    udm["UniFi UDM<br>10.37.22.1<br>DHCP, DNS"]

    subgraph pi["rpi5-ai 10.37.22.2"]
        dns["dnsmasq<br>split DNS for *.lambev.pro"]
        caddy["Caddy :443<br>*.lambev.pro (Let's Encrypt)"]
        mqtt["Mosquitto<br>mqtt.lambev.pro:8883"]
        pxe["netboot-pxe<br>proxyDHCP + TFTP"]
        http["netboot-http<br>busybox :8081"]
        con["t6-console<br>serial logger"]
    end

    kvm["JetKVM<br>10.37.22.50<br>+ DC power extension"]

    subgraph t6["NanoPC-T6 10.37.23.13"]
        uboot["U-Boot in SPI<br>…-r8125phy-env-pci-https"]
        disk["NVMe: ESP (GRUB) + root<br>eMMC: fallback system"]
    end

    laptop -- "SSH" --> t6
    laptop -- "SSH" --> pi
    udm -- "DHCP lease" --> t6
    udm -. "lambev.pro names" .-> dns
    con -- "USB serial, 1.5 Mbaud (sLogic)" --> t6
    pi -- "USB-C to the T6 OTG port<br>(Maskrom recovery, rkdeveloptool)" --> t6
    kvm -- "HDMI in, USB keyboard,<br>DC power" --> t6
    kvm -- "MQTT over TLS<br>user jetkvm" --> mqtt
    mqtt -- "tools/jetkvm.sh<br>user claude: DC power only" --> kvm
    pxe -- "boot info, TFTP" --> uboot
    http -- "HTTP :8081" --> uboot
    caddy -- "proxies netboot.lambev.pro" --> http
    caddy -- "HTTPS (verified)" --> uboot
    uboot --> disk
```

| Need | How |
|---|---|
| Shell | `ssh t6` (key only); `mtl` console password in pi-fleet `secrets/shared.yml.age` |
| Console, U-Boot prompt | `ssh mtl@rpi5-ai.lan 'tail -f ~/t6-console/t6-console.log'`; stop autoboot with `touch ~/t6-console/t6-console.log.interrupt`, send with `serial-console.py send` |
| Power | `tools/jetkvm.sh status\|on\|off\|cycle` (MQTT); or the JetKVM web UI |
| Screen, keyboard | JetKVM web UI (http://10.37.22.50) |
| Choose the boot path | `sudo fw_setenv bootmeths …` (unset = EFI/GRUB, `script` = boot.scr + hook) |
| Network boot test | `/boot/netboot.env` with `netboot=pxe\|efi\|http\|https` (needs `bootmeths script`) |
| Time a boot | `tools/boot-bench.sh` (all paths) or, on the Pi, `python3 ~/t6-console/t6-boottime.py cold <label>` ([results](boot-process.md#9-boot-timing-every-path-measured)) |
| Rewrite a broken SPI U-Boot | T6 USB-C is cabled to rpi5-ai: hold MASK (by hand), power-cycle, `rkdeveloptool` in `~/t6-recovery/` ([boot-process.md section 8](boot-process.md#8-recovery-from-least-to-most-drastic)) |

More: [boot-process.md](boot-process.md), [netboot.md](netboot.md), MQTT broker in the lambev-pro-tls repo (`docs/mqtt.md`).

## Details: power, video and serial without touching the board

Since 2026-11-29 the board sits on the switch, and nothing is plugged into the laptop:

| What | Where | How |
|---|---|---|
| SSH | `ssh t6` (10.37.23.13, first port) | as before |
| Serial console | sLogic UART0 on **rpi5-ai** (10.37.22.2), `/dev/ttyACM0` @1.5M | user service `t6-console` on the Pi logs everything to `~/t6-console/t6-console.log` |
| Power, HDMI, keyboard | **JetKVM** at http://10.37.22.50 with the DC power extension | web UI; power also over MQTT |
| Power over MQTT | `mqtt.lambev.pro:8883` (TLS), broker on rpi5-ai | [`tools/jetkvm.sh`](../tools/jetkvm.sh) `status` / `on` / `off` / `cycle` |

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
