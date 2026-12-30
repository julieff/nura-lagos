#!/usr/bin/env python3
"""Test modem-pin.sh on this PC: a shell on a local port plays the phone.

The PIN is random. It must reach the program that asks for it, and nothing else:
not the shell, not the terminal, and not at all if the program does not ask.
"""

import os
import pty
import random
import select
import socket
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))


def serve(listener, seen):
    """One connection to a shell on a terminal, as telnetd does it."""
    connection, _ = listener.accept()
    pid, fd = pty.fork()
    if pid == 0:
        os.environ.update(PS1="# ", HISTFILE="")
        os.execvp("sh", ["sh", "-i"])
    while True:
        for ready in select.select([connection, fd], [], [])[0]:
            try:
                data = connection.recv(4096) if ready is connection else os.read(fd, 4096)
            except OSError:
                data = b""
            if not data:
                os.close(fd)
                connection.close()
                os.waitpid(pid, 0)
                return
            if ready is connection:
                os.write(fd, data)
            else:
                seen.append(data)
                connection.sendall(data)


def case(script, asks, code, text):
    pin = "".join(random.choice("0123456789") for _ in range(8)).encode()
    listener = socket.create_server(("127.0.0.1", 0))
    seen, out, sent = [], b"", False
    server = threading.Thread(target=serve, args=(listener, seen), daemon=True)
    server.start()
    with tempfile.NamedTemporaryFile("w", suffix=".sh") as program:
        program.write(script)
        program.flush()
        pid, fd = pty.fork()
        if pid == 0:
            os.environ.update(PHONE_HOST="127.0.0.1", MODEM_AT=f"sh {program.name}",
                              PHONE_PORT=str(listener.getsockname()[1]))
            os.execv(f"{HERE}/modem-pin.sh", ["modem-pin.sh"])
        end = time.time() + 15
        while time.time() < end:
            if not select.select([fd], [], [], 0.1)[0]:
                continue
            try:
                data = os.read(fd, 4096)
            except OSError:
                break
            out += data
            if b"not shown" in out and not sent:
                sent = True
                time.sleep(0.5)
                os.write(fd, pin + b"\n")
        else:
            os.kill(pid, 9)
        got = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
    server.join(5)
    problems = []
    if sent != asks:
        problems.append("asked for the PIN" if sent else "did not ask for the PIN")
    if got != code:
        problems.append(f"exit code {got}, not {code}")
    if text.encode() not in out:
        problems.append(f"does not say '{text}'")
    if pin in out or pin in b"".join(seen):
        problems.append("the PIN was echoed")
    print(f"{'FAIL' if problems else 'ok'}: {text}: {'; '.join(problems)}")
    return not problems


CASES = [
    ('echo "3 attempts left"; echo "enter the PIN"; read -r p; echo "got ${#p} digits"; exit 0\n',
     True, 0, "got 8 digits"),
    ('echo "2 attempts left"; echo "too few: not trying"; exit 5\n', False, 5, "too few"),
    ('sleep 1; echo "SIM: blocked, needs its PUK"; exit 6\n', False, 6, "needs its PUK"),
    ('echo "no such device"; exit 1\n', False, 1, "no such device"),
]

if __name__ == "__main__":
    sys.exit(0 if all([case(*c) for c in CASES]) else 1)
