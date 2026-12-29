#!/usr/bin/env python3
"""Run one command on the phone's telnetd, print its output, exit with its status.

Usage: phone-sh.py "<command>"
Exit status 255 means the connection ended first, as it does for a reboot.
PHONE_HOST, PHONE_PORT and PHONE_TIMEOUT (seconds without output) override the
defaults.
"""

import os
import re
import shlex
import socket
import sys

# Telnet's control bytes: IAC starts a request of three bytes.
IAC, DONT, DO, WONT, WILL = 255, 254, 253, 252, 251


def split_telnet(raw):
    """Separate received bytes into text, our answer to telnet's requests, and
    the start of a request whose end has not arrived yet."""
    text, reply = b"", b""
    while raw:
        if raw[0] != IAC:
            text += raw[:1]
            raw = raw[1:]
            continue
        if len(raw) < 3:
            break
        verb, option = raw[1], raw[2]
        if verb in (DO, WILL):  # refuse every option
            reply += bytes([IAC, WONT if verb == DO else DONT, option])
        raw = raw[3:]
    return text, reply, raw


def run(connection, command):
    """Print what the command prints and return its status."""
    # The split quotes keep the echoed line from matching the markers.
    line = f"echo BEG''IN; eval {shlex.quote(command)}; echo EN''D:$?\n"
    received, unfinished, sent = b"", b"", False
    while True:
        try:
            chunk = connection.recv(4096)
        except OSError:
            chunk = b""
        text, reply, unfinished = split_telnet(unfinished + chunk)
        received += text
        if reply:
            connection.sendall(reply)
        if chunk and not sent:
            connection.sendall(line.encode())
            sent = True
        output = received.replace(b"\r", b"").partition(b"BEGIN\n")[2]
        ends = list(re.finditer(rb"END:(\d+)\n", output))
        if ends:
            sys.stdout.buffer.write(output[: ends[-1].start()])
            return int(ends[-1].group(1))
        if not chunk:
            sys.stdout.buffer.write(output)
            print("phone-sh: connection closed before the command finished", file=sys.stderr)
            return 255


def main():
    if len(sys.argv) != 2:
        sys.exit('usage: phone-sh.py "<command>"')
    host = os.environ.get("PHONE_HOST", "172.16.42.1")
    port = int(os.environ.get("PHONE_PORT", "23"))
    with socket.create_connection((host, port), timeout=10) as connection:
        connection.settimeout(float(os.environ.get("PHONE_TIMEOUT", "60")))
        return run(connection, sys.argv[1])


if __name__ == "__main__":
    sys.exit(main())
