#!/usr/bin/env python3
"""Send, read or delete text messages with lagos-modem-sms on the phone.

Called by modem-sms.sh. Number and text are sent over the USB network to a
shell whose echo is off, and never put on a command line or in a file.
"""

import importlib.util
import os
import re
import socket
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
PROGRAM = os.environ.get("MODEM_SMS", "/tmp/lagos-modem-sms")
MEANING = {
    0: "Sent.",
    1: "Not sent.",
    2: "The network has refused it. Not sent.",
    8: "Unknown: it MAY have been sent. Ask the receiver before you try again.",
}


def phone_class():
    """The shell on the phone, from the tool for the PIN"""
    spec = importlib.util.spec_from_file_location("modem_pin", f"{HERE}/modem-pin.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.Phone


def ask():
    """Number and text, or None if the owner does not want to send them."""
    number = input("Number: ")
    if "(0)" in number:
        print("With +49 and the like, write the number without the (0).")
        return None
    number = re.sub(r"[ ()/-]", "", number)
    if not re.fullmatch(r"\+?[0-9]{3,19}", number):
        print("That is not a number.")
        return None
    text = input("Text (one line): ")
    if not text or not text.isprintable():
        print("There is no text, or it has characters that cannot be sent.")
        return None
    print(f"\n  To:   {number}\n  Text: {text}\n  {len(text)} characters\n")
    if input("Send this once? Type yes: ") != "yes":
        return None
    return number, text


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("count", "read", "delete", "send"):
        print("usage: modem-sms.sh count|read|delete|send", file=sys.stderr)
        return 64
    what = sys.argv[1]
    message = None
    if what == "send":
        try:
            message = ask()
        except (EOFError, KeyboardInterrupt):
            print()
        if not message:
            print("Nothing sent.")
            return 1
    if what == "delete":
        answer = ""
        try:
            answer = input("Delete all messages that 'read' has shown? Type yes: ")
        except (EOFError, KeyboardInterrupt):
            print()
        if answer != "yes":
            print("Nothing deleted.")
            return 1
    host = os.environ.get("PHONE_HOST", "172.16.42.1")
    port = int(os.environ.get("PHONE_PORT", "23"))
    given = False
    try:
        with socket.create_connection((host, port), timeout=10) as connection:
            connection.settimeout(150)
            phone = phone_class()(connection)
            phone.until(rb"[#$] ")
            # The marks are split, so that the echo of this line does not match. If
            # the program cannot start, head takes the two lines, not the shell.
            if what == "send":
                run = f"head -n 2 | {PROGRAM} send"
            else:
                run = f"{PROGRAM} {what} </dev/null"
            line = f"stty -echo; echo REA''DY; {run}; r=$?; stty echo; echo EN''D:$r\n"
            connection.sendall(line.encode())
            phone.until(rb"READY\r?\n")
            if message:
                given = True
                connection.sendall("\n".join(message).encode() + b"\n")
            text, match = phone.until(rb"END:(\d+)\r?\n")
    except (OSError, SystemExit, KeyboardInterrupt) as error:
        print(error)
        if what == "send":
            print(MEANING[8 if given else 1])
            return 8 if given else 1
        return 1
    print(text, end="")
    code = int(match[1])
    if what == "send":
        print(MEANING.get(code, MEANING[8]))
    return code


if __name__ == "__main__":
    sys.exit(main())
