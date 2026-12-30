#!/usr/bin/env python3
"""Test modem-sms.sh on this PC: a shell on a local port plays the phone.

Nothing is sent without a "yes", nothing twice, and neither number nor text gets
to the shell of the phone or into its list of processes.
"""

import importlib.util
import os
import pty
import select
import socket
import sys
import tempfile
import threading
import time

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("test_pin", f"{HERE}/test-modem-pin.py")
test_pin = importlib.util.module_from_spec(spec)
spec.loader.exec_module(test_pin)

NUMBER, TEXT = "+421900123456", "Grüße $(touch /tmp/no) 'x\" 😀"


def case(name, what, answers, script, code, says, runs):
    listener = socket.create_server(("127.0.0.1", 0))
    seen, out, problems = [], b"", []
    server = threading.Thread(target=test_pin.serve, args=(listener, seen), daemon=True)
    server.start()
    with tempfile.TemporaryDirectory() as folder:
        with open(f"{folder}/program", "w", encoding="utf-8") as program:
            program.write(f"echo run >>{folder}/runs\n{script.replace('DIR', folder)}")
        pid, fd = pty.fork()
        if pid == 0:
            os.environ.update(PHONE_HOST="127.0.0.1", MODEM_SMS=f"sh {folder}/program",
                              PHONE_PORT=str(listener.getsockname()[1]), LC_ALL="C.UTF-8")
            os.execv(f"{HERE}/modem-sms.sh", ["modem-sms.sh", what])
        end, left = time.time() + 15, list(answers)
        while time.time() < end:
            if not select.select([fd], [], [], 0.1)[0]:
                continue
            try:
                out += os.read(fd, 4096)
            except OSError:
                break
            if left and left[0][0].encode() in out:
                answer = left.pop(0)[1]
                if answer == "\x03":  # when the program runs
                    time.sleep(1)
                os.write(fd, answer.encode() + b"\n")
        else:
            os.kill(pid, 9)
        got = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
        count = 0
        if os.path.exists(f"{folder}/runs"):
            with open(f"{folder}/runs", encoding="utf-8") as lines:
                count = len(lines.readlines())
        if count != runs:
            problems.append(f"the program ran {count} times, not {runs}")
        if os.path.exists(f"{folder}/in"):
            with open(f"{folder}/in", encoding="utf-8") as lines:
                if lines.read() != f"{NUMBER}\n{TEXT}\n":
                    problems.append("number or text arrived changed")
        if os.path.exists(f"{folder}/ps"):
            with open(f"{folder}/ps", "rb") as lines:
                if b"900123456" in lines.read():
                    problems.append("the number is in the list of processes")
    if not runs:
        listener.close()
    if got != code:
        problems.append(f"exit code {got}, not {code}")
    if says.encode() not in out:
        problems.append(f"does not say '{says}'")
    echoed = b"".join(seen)
    if b"900123456" in echoed or b"touch" in echoed or os.path.exists("/tmp/no"):
        problems.append("the phone's shell got it")
    print(f"{'FAIL' if problems else 'ok'}: {name}: {'; '.join(problems)}")
    return not problems


def answers(number=NUMBER, text=TEXT, yes="yes"):
    return [("Number: ", number), ("(one line): ", text), ("Type yes: ", yes)]


TAKE = "cat >DIR/in; ps ax >DIR/ps 2>/dev/null; "
CASES = [
    ("sent", "send", answers(), TAKE + "echo sent; exit 0", 0, "Sent.", 1),
    ("refused", "send", answers(), TAKE + "echo 'refused: error 38'; exit 2", 2, "has refused", 1),
    ("unknown", "send", answers(), TAKE + "exit 8", 8, "MAY have been sent", 1),
    ("a crash of the program", "send", answers(), TAKE + "kill -9 $$", 137, "MAY have been sent", 1),
    ("spaces in the number", "send", answers("+421 900 123-456"), TAKE, 0, "To:   " + NUMBER, 1),
    ("brackets in the number", "send", answers("(+421) 900/123-456"), TAKE, 0, "To:   " + NUMBER, 1),
    ("two prefixes", "send", answers("+421 (0)900 123 456"), "exit 0", 1, "without the (0)", 0),
    ("ctrl-c while it is sent", "send", answers() + [("yes: yes", "\x03")], TAKE + "sleep 30", 8,
     "MAY have been sent", 1),
    ("ctrl-c before the yes", "send", answers(yes="\x03"), "exit 0", 1, "Nothing sent.", 0),
    ("no yes", "send", answers(yes="y"), "exit 0", 1, "Nothing sent.", 0),
    ("nothing at all", "send", answers(yes=""), "exit 0", 1, "Nothing sent.", 0),
    ("not a number", "send", answers("112a"), "exit 0", 1, "not a number", 0),
    ("no text", "send", answers(text=""), "exit 0", 1, "no text", 0),
    ("the program does not start", "send", answers(), "exit 127", 127, "MAY have", 1),
    ("delete", "delete", [("Type yes: ", "yes")], "echo '1 deleted, 1 left'; exit 0", 0, "1 deleted", 1),
    ("delete without a yes", "delete", [("Type yes: ", "")], "exit 0", 1, "Nothing deleted.", 0),
    ("ctrl-c instead of the yes", "delete", [("Type yes: ", "\x03")], "exit 0", 1, "Nothing deleted.", 0),
    ("count", "count", [], "echo '2 messages'; exit 0", 0, "2 messages", 1),
    ("read", "read", [], "echo 'Hällo'; exit 0", 0, "Hällo", 1),
]

if __name__ == "__main__":
    sys.exit(0 if all([case(*c) for c in CASES]) else 1)
