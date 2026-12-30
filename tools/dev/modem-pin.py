#!/usr/bin/env python3
"""Ask for the SIM's PIN and hand it to lagos-modem-at on the phone.

Called by modem-pin.sh. The PIN is read without echo, sent over the USB network
to a shell whose echo is off, and never put on a command line or in a file.
"""

import getpass
import os
import re
import socket
import sys

IAC, DONT, DO, WONT, WILL = 255, 254, 253, 252, 251
PROGRAM = os.environ.get("MODEM_AT", "/tmp/lagos-modem-at pin")


class Phone:
    """A shell on the phone. Text that has arrived early is kept."""

    def __init__(self, connection):
        self.connection = connection
        self.raw = b""
        self.text = b""

    def until(self, pattern):
        """The text up to a match of the pattern, and the match."""
        while True:
            match = re.search(pattern, self.text)
            if match:
                before = self.text[: match.start()]
                self.text = self.text[match.end():]
                return before.decode(errors="replace").replace("\r", ""), match
            try:
                chunk = self.connection.recv(4096)
            except OSError:
                chunk = b""
            if not chunk:
                sys.exit("the phone does not answer any more")
            self.raw += chunk
            self.split()

    def split(self):
        """Take telnet's requests out of what has arrived, and refuse them."""
        while self.raw:
            if self.raw[0] != IAC:
                self.text += self.raw[:1]
                self.raw = self.raw[1:]
                continue
            if len(self.raw) < 3:
                break
            verb, option = self.raw[1], self.raw[2]
            if verb in (DO, WILL):
                self.connection.sendall(bytes([IAC, WONT if verb == DO else DONT, option]))
            self.raw = self.raw[3:]


def main():
    host = os.environ.get("PHONE_HOST", "172.16.42.1")
    port = int(os.environ.get("PHONE_PORT", "23"))
    with socket.create_connection((host, port), timeout=10) as connection:
        connection.settimeout(60)
        phone = Phone(connection)
        phone.until(rb"[#$] ")
        # The marks are split, so that the echo of this line does not match.
        line = f"stty -echo; echo REA''DY; {PROGRAM}; r=$?; stty echo; echo EN''D:$r\n"
        connection.sendall(line.encode())
        phone.until(rb"READY\r?\n")
        # Ask only when the program waits for it. If it has ended, the shell would
        # get the PIN as a command.
        text, match = phone.until(rb"enter the PIN\r?\n|END:(\d+)\r?\n")
        print(text, end="", flush=True)
        if match[1]:
            return int(match[1])
        pin = getpass.getpass("PIN of the SIM (not shown): ")
        if not re.fullmatch(r"[0-9]{4,8}", pin):
            pin = ""  # an empty line: the program says what is wrong
        connection.sendall(pin.encode() + b"\n")
        text, match = phone.until(rb"END:(\d+)\r?\n")
        if pin and pin in text:
            sys.exit("the phone's answer held the PIN: not shown")
        print(text, end="")
        return int(match[1])


if __name__ == "__main__":
    sys.exit(main())
