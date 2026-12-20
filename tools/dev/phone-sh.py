#!/usr/bin/env python3
"""Run one command on the phone's telnetd, print its output, exit with its status.

Exit status 255 means the connection ended first, as it does for a reboot."""
import os, re, shlex, socket, sys

IAC, DONT, DO, WONT, WILL = 255, 254, 253, 252, 251

def main():
    if len(sys.argv) != 2:
        sys.exit('usage: phone-sh.py "<command>"')
    addr = (os.environ.get("PHONE_HOST", "172.16.42.1"), int(os.environ.get("PHONE_PORT", "23")))
    data, raw, sent = b"", b"", False
    with socket.create_connection(addr, timeout=10) as s:
        s.settimeout(float(os.environ.get("PHONE_TIMEOUT", "60")))
        while True:
            try:
                chunk = s.recv(4096)
            except OSError:
                chunk = b""
            raw += chunk
            reply = b""
            while raw:
                if raw[0] != IAC:
                    data += raw[:1]
                    raw = raw[1:]
                    continue
                if len(raw) < 3:
                    break
                verb, option = raw[1], raw[2]
                if verb in (DO, WILL):                      # refuse every option
                    reply += bytes([IAC, WONT if verb == DO else DONT, option])
                raw = raw[3:]
            if reply:
                s.sendall(reply)
            if not sent and chunk:
                # The split quotes keep the echoed line from matching the markers.
                s.sendall(f"echo BEG''IN; eval {shlex.quote(sys.argv[1])}; echo EN''D:$?\n".encode())
                sent = True
            text = data.replace(b"\r", b"")
            out = text.partition(b"BEGIN\n")[2]
            end = list(re.finditer(rb"END:(\d+)\n", out))
            if end:
                sys.stdout.buffer.write(out[:end[-1].start()])
                return int(end[-1].group(1))
            if not chunk:
                sys.stdout.buffer.write(out)
                print("phone-sh: connection closed before the command finished", file=sys.stderr)
                return 255

if __name__ == "__main__":
    sys.exit(main())
