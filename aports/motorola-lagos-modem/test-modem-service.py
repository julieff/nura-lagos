#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Test how lagos-modem-files ends, with a pseudo terminal as the modem and a
temporary directory for its files."""
import os
import pty
import select
import signal
import struct
import subprocess
import sys
import tempfile
import time
import tty

here = os.path.dirname(os.path.abspath(__file__))
failed = 0


def check(what, good):
    global failed
    if not good:
        failed += 1
        print('FAIL: ' + what)


def make_directory(name):
    path = ('Z:\\' + name + '\0').encode('utf-16-le')
    body = struct.pack('<III', 0x1007, 1, len(path)) + path + bytes(-len(path) % 4)
    return struct.pack('<IIII', 0, 16 + len(body), 0, 0) + body


class Service:
    def __init__(self):
        self.dir = tempfile.TemporaryDirectory()
        os.mkdir(self.dir.name + '/Z')
        self.modem, self.device = pty.openpty()
        tty.setraw(self.device)
        self.p = subprocess.Popen([here + '/lagos-modem-files', self.dir.name, os.ttyname(self.device)],
                                  stderr=subprocess.DEVNULL)
        time.sleep(0.3)

    def answered(self):
        return bool(select.select([self.modem], [], [], 2)[0]) and len(os.read(self.modem, 4096)) > 16

    def made(self, name):
        return os.path.isdir(self.dir.name + '/Z/' + name)

    def status(self):
        try:
            return self.p.wait(5)
        except subprocess.TimeoutExpired:
            self.p.kill()
            self.p.wait()
            return 'still running'


s = Service()
os.write(s.modem, make_directory('A'))
check('a request is answered', s.answered() and s.made('A'))
s.p.send_signal(signal.SIGTERM)
status = s.status()
check('SIGTERM while waiting: %s, not 0' % status, status == 0)

# The request and the signal are both there when it goes on.
s = Service()
s.p.send_signal(signal.SIGSTOP)
os.write(s.modem, make_directory('B'))
s.p.send_signal(signal.SIGTERM)
s.p.send_signal(signal.SIGCONT)
status = s.status()
check('SIGTERM with a request: %s, not 0' % status, status == 0)
check('that request is done and answered', s.made('B') and s.answered())

s = Service()
os.close(s.device)
os.close(s.modem)
status = s.status()
check('the modem stops: %s, not 1' % status, status == 1)

print('service: %d failed' % failed)
sys.exit(failed != 0)
