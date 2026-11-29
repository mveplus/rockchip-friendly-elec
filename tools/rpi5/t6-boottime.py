#!/usr/bin/env python3
"""Time one NanoPC-T6 boot, stage by stage, from the serial log on rpi5-ai.

  t6-boottime.py cold <label>   switch DC off, then on (t0 = DC on), and time the boot
  t6-boottime.py warm <label>   wait for a reboot started elsewhere (t0 = "reboot: Restarting system")
  T6_BOOTTIME_DUMP=<file>       also write every line with its time to <file>

The console logger (t6-console service) owns the UART and appends to
~/t6-console/t6-console.log without timestamps; this script polls that file
every 10 ms and stamps each new line, so times are accurate to about 50 ms.
DC power goes through the Mosquitto container as the "claude" MQTT user,
like tools/jetkvm.sh. SSH-up is a TCP connect to port 22.
Prints one JSON object: marker -> seconds since t0, plus the transfer lines.
"""
import json, os, re, socket, subprocess, sys, threading, time

LOG = os.path.expanduser("~/t6-console/t6-console.log")
HOST = "10.37.23.13"
TIMEOUT = 240

MARKERS = [  # (name, regex); the first match of each counts
    ("ddr", r"^DDR "),
    ("spl", r"U-Boot SPL 20"),
    ("bl31", r"NOTICE:  BL31: v"),
    ("uboot", r"^U-Boot 20"),
    ("autoboot", r"Hit any key to stop autoboot"),
    ("bootflow", r"\*\* Booting bootflow"),
    ("grub", r"Booting `Armbian"),
    ("ipxe", r"iPXE initialising|iPXE \d"),
    ("kernel", r"Starting kernel|EFI stub: Booting Linux"),
    ("login", r"login:"),
]
XFER = re.compile(r"bytes transferred in \d+ ms|Bytes transferred =|\d+(\.\d+)? [KM]iB/s")
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b[()][A-Z0-9]|\x1b\[!p")


def mq(*args):
    return subprocess.run(["docker", "exec", "-e", "XDG_CONFIG_HOME=/mosquitto/clients/claude",
                           "mosquitto", *args], capture_output=True, text=True)


def device_id():
    r = mq("mosquitto_sub", "-t", "jetkvm/+/status", "-v", "-W", "3")
    for line in r.stdout.splitlines():
        return line.split("/")[1]
    sys.exit("no JetKVM on MQTT")


def ssh_up():
    try:
        with socket.create_connection((HOST, 22), timeout=0.3) as s:
            s.settimeout(0.5)
            return s.recv(64).startswith(b"SSH-")
    except OSError:
        return False


def main():
    mode, label = sys.argv[1], sys.argv[2]
    f = open(LOG, "rb")
    f.seek(0, 2)
    buf = b""
    t0 = None
    if mode == "cold":
        dev = device_id()
        mq("mosquitto_pub", "-t", f"jetkvm/{dev}/dc_power/set", "-m", "OFF")
        time.sleep(5)
        f.seek(0, 2)
        mq("mosquitto_pub", "-t", f"jetkvm/{dev}/dc_power/set", "-m", "ON")
        t0 = time.monotonic()
    found, xfer, lines = {}, [], 0
    dump = open(os.environ["T6_BOOTTIME_DUMP"], "w") if os.environ.get("T6_BOOTTIME_DUMP") else None
    end = time.monotonic() + TIMEOUT
    ssh = {}

    def poll_ssh():  # in a thread, so log stamps aren't delayed by connect timeouts
        while time.monotonic() < end and "t" not in ssh:
            if "kernel" in found and ssh_up():
                ssh["t"] = round(time.monotonic() - t0, 2)
            time.sleep(0.2)
    threading.Thread(target=poll_ssh, daemon=True).start()
    while time.monotonic() < end:
        d = f.read()
        now = time.monotonic()
        if d:
            buf += d
            *done, buf = buf.split(b"\n")
            for raw in done:
                line = ANSI.sub("", raw.decode("utf-8", "replace")).replace("\r", "").strip()
                if t0 is None:
                    if "reboot: Restarting system" in line:
                        t0 = now
                    continue
                lines += 1
                if dump:
                    dump.write(f"{now - t0:8.3f}  {line}\n")
                for name, rx in MARKERS:
                    if name not in found and re.search(rx, line):
                        found[name] = round(now - t0, 2)
                if XFER.search(line):
                    xfer.append([round(now - t0, 2), line[:90]])
            # the login prompt has no newline after it: look at the unfinished line too
            if t0 is not None and "login" not in found and b"login:" in buf:
                found["login"] = round(now - t0, 2)
        if "login" in found and "t" in ssh:
            break
        time.sleep(0.01)
    found["ssh"] = ssh.get("t")
    print(json.dumps({"label": label, "mode": mode, "t": found, "xfer": xfer,
                      "lines": lines, "wall": time.strftime("%H:%M:%S")}))


if __name__ == "__main__":
    main()
