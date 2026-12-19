#!/usr/bin/env python3
"""phone-sh.py against a fake telnetd that runs the line it receives in a real sh."""
import os, socket, subprocess, sys, threading

here = os.path.dirname(os.path.abspath(__file__))

def serve(sock, drop):
    conn, _ = sock.accept()
    with conn:
        conn.sendall(b"\xff\xfd\x01\xff\xfb\x03/ # ")        # DO ECHO, WILL SGA, prompt
        data = b""
        while b"\n" not in data:
            chunk = conn.recv(1024)
            if not chunk:
                return
            data += chunk
        assert data.startswith(b"\xff\xfc\x01\xff\xfe\x03"), data[:8]  # WONT, DONT
        line = data[6:].split(b"\n")[0]
        conn.sendall(line + b"\r\n")                          # the terminal echoes input
        if drop:
            conn.sendall(b"BEGIN\r\nrebooting\r\n")
            return
        out = subprocess.run(["sh", "-c", line], capture_output=True).stdout
        conn.sendall(out.replace(b"\n", b"\r\n") + b"/ # ")
        conn.recv(1024)

def run(cmd, drop=False):
    sock = socket.create_server(("127.0.0.1", 0))
    threading.Thread(target=serve, args=(sock, drop), daemon=True).start()
    env = dict(os.environ, PHONE_HOST="127.0.0.1", PHONE_PORT=str(sock.getsockname()[1]))
    return subprocess.run([sys.executable, os.path.join(here, "phone-sh.py"), cmd],
                          env=env, capture_output=True, text=True, timeout=20)

r = run("echo 'two words'; echo END:0; (exit 3)")
assert (r.stdout, r.returncode) == ("two words\nEND:0\n", 3) or sys.exit(f"status: {r}")
r = run("printf no-newline")
assert (r.stdout, r.returncode) == ("no-newline", 0) or sys.exit(f"newline: {r}")
r = run("reboot -f", drop=True)
assert (r.stdout, r.returncode) == ("rebooting\n", 255) or sys.exit(f"drop: {r}")
print("PASS: phone-sh")
