#!/usr/bin/env python3
"""Single-owner serial console logger for the NanoPC-T6 debug UART (1.5 Mbaud).

  serial-console.py log  <tty> <logfile>   own the port, append everything to <logfile>
                                           (watch with: tail -f <logfile>)
  serial-console.py send <tty> <text>      write <text> + CR to the port (write-only)
  serial-console.py ctrlc <tty>            send Ctrl-C (use instead of a bare Enter:
                                           an empty line makes U-Boot repeat the last command)

While `log` runs, creating <logfile>.interrupt makes it stop the next U-Boot
autoboot countdown (Ctrl-C burst) and then deletes the flag file.
"""
import os, sys, termios, time, select

def open_tty(path, flags):
    fd = os.open(path, flags | os.O_NOCTTY | os.O_NONBLOCK)
    a = termios.tcgetattr(fd)
    a[0] = 0; a[1] = 0; a[3] = 0
    a[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
    a[4] = a[5] = termios.B1500000
    a[6][termios.VMIN] = 0; a[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, a)
    return fd

def main():
    mode, tty = sys.argv[1], sys.argv[2]
    if mode == "log":
        logp = sys.argv[3]; flag = logp + ".interrupt"
        fd = open_tty(tty, os.O_RDWR)
        log = open(logp, "ab", buffering=0)
        log.write(f"\n===== serial-console log start {time.strftime('%Y-%m-%d %H:%M:%S')} =====\n".encode())
        tail = b""
        while True:
            r, _, _ = select.select([fd], [], [], 0.05)
            if r:
                try:
                    d = os.read(fd, 65536)
                except BlockingIOError:
                    d = b""
                if d:
                    log.write(d); tail = (tail + d)[-300:]
            if os.path.exists(flag) and (b"Hit any key" in tail or b"autoboot" in tail):
                for _ in range(10):
                    os.write(fd, b"\x03"); time.sleep(0.02)
                os.remove(flag); tail = b""
                log.write(b"\n[serial-console: autoboot interrupted]\n")
    elif mode in ("send", "ctrlc"):
        fd = open_tty(tty, os.O_WRONLY)
        os.write(fd, b"\x03" if mode == "ctrlc" else sys.argv[3].encode() + b"\r")
    else:
        sys.exit(__doc__)

if __name__ == "__main__":
    main()
