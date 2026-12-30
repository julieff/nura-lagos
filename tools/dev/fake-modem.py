# SPDX-License-Identifier: GPL-2.0-only
"""An imitation of the MT6768's modem for tools/dev/test-modemmanager.py.

It listens on an abstract socket, which ModemManager's test interface takes for
an AT port. Answers and habits are those measured on the phone; numbers, names
and addresses are invented (documentation ranges).
"""
import re
import socket
import threading
import time

FIXED = {
    'AT': '', 'ATE0': '', 'ATV1': '', 'ATH': '', 'AT+CMEE=1': '',
    'AT+GCAP': '+GCAP: +FCLASS, +CGSM', 'AT+CGMI': '+CGMI: MTK1', 'AT+CGMM': '+CGMM: MTK2',
    'AT+CGMR': '+CGMR: TEST', 'AT+CGSN': '001010000000017',
    'AT+CPMS=?': '+CPMS: ' + ', '.join(['("SM", "ME", "SM_P", "ME_P", "MT")'] * 3),
    'AT+CNMI=?': '+CNMI: (0-3), (0-3), (0,2,3), (0,1), (0,1)', 'AT+CMGF=?': '+CMGF: (0,1)',
    'AT+CSCS=?': '+CSCS: ("IRA", "GSM", "HEX", "PCCP437", "8859-1", "UCS2", "UCS2_0X81")',
    'AT+CSCS?': '+CSCS: "IRA"',
    'AT+CIND=?': '+CIND: ("battchg",(0-5)),("signal",(0-5)),("service",(0,1)),("message",(0,1)),'
                 '("call",(0,1)),("roam",(0,1)),("smsfull",(0,1))',
    'AT+CMER=?': '+CMER: (0-3),(0-2),(0),(0-2),(0,1),(0)', 'AT+CREG=?': '+CREG: (0-3)',
    'AT+CGREG=?': '+CGREG: (0-3)', 'AT+CEREG=?': '+CEREG: (0-3)', 'AT+CFUN=?': '+CFUN: (0,1,4),(0,1)',
    'AT+CGDCONT=?': '\r\n'.join('+CGDCONT: (0-10),"%s",,,(0),(0),(0-1),(0-3),(0-2),(0-1),(0-1)' % t
                                for t in ('IP', 'IPV6', 'IPV4V6')),
    'AT+CGACT=?': '+CGACT: (0-10)', 'AT+CMEE=?': '+CMEE: (0-2)', 'AT+WS46=?': '(12,22,25,28,29,30,31)',
    'AT+CLCK=?': '+CLCK: ("PF","SC","AO","OI","OX","AI","IR","AB","AG","AC","FD","PN","PU","PP","PC")',
    'AT+CESQ': '+CESQ: 18,99,255,255,20,38', 'AT+CSQ': '+CSQ: 9, 99', 'AT+CLIP=?': '+CLIP: (0-1)',
    'AT+CCWA=?': '+CCWA: (0-1)', 'AT+CUSD=?': '+CUSD: (0-2)', 'AT+CTZR=?': '+CTZR: (0-2)',
    'AT+CGEREP=?': '+CGEREP: (0-2), (0,1)', 'AT+COPS=3,2': '', 'AT+EDALLOW=1': '',
}
SIM_ONLY = {'AT+CIMI': '001010000000017', 'AT+ICCID?': '+ICCID: 8988200000000000017'}
APN = 'web.example'
QUIET = 2.8     # seconds without a word before the SIM may be switched on
# "hello" from an invented number, as the modem gives it
MESSAGE = '00040B915155555501F00000622103410000000' + '5E8329BFD06'


class FakeModem(threading.Thread):
    """sim: ready, none, pin, puk. reg: 1 at home, 5 abroad. link: the first +EIF number
    sms: seconds from the SIM's start until the part for SMS is ready"""

    def __init__(self, port, sim='ready', on=False, reg=1, link=0, attach=APN, sms=1):
        super().__init__(daemon=True)
        self.sim, self.on, self.reg, self.link = sim, on, reg, link
        self.radio, self.attach, self.cfun = on, attach, 1
        self.seen, self.wrong = [], []
        self.waiting = b''
        self.active = None          # the +EIF number of the connection
        self.unconfirmed = set()
        self.pins = 3
        self.sms, self.sms_ready = sms, on
        self.announce = False       # stores new messages and says so
        self.prompt = False         # waits for the text of a message
        self.sent = 0
        self.busy_until = self.said = 0
        self.lock = threading.Lock()
        self.client = None
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind('\0abstract:/' + port)
        self.server.listen()
        self.start()

    def say(self, *lines):
        self.said = time.monotonic()
        if self.client:
            try:
                self.client.sendall(b''.join(b'\r\n%s\r\n' % s.encode() for s in lines))
            except OSError:
                pass

    def run(self):
        while True:
            try:
                client, _ = self.server.accept()
            except OSError:
                return
            self.client = client
            if not self.on:
                threading.Timer(1, self.say, ['+EIND: 64']).start()
            while True:
                try:
                    data = client.recv(4096)
                except OSError:
                    break
                if not data:
                    break
                if time.monotonic() < self.busy_until:
                    self.wrong.append('sent during EFUN=1: %r' % data[:20])
                self.waiting += data
                if self.prompt:
                    if b'\x1a' in self.waiting:
                        self.waiting, self.prompt = b'', False
                        self.sent += 1
                        self.ok('+CMGS: %d' % self.sent)
                    continue
                # One command for each write; what is left waits for the next.
                command, end, rest = self.waiting.partition(b'\r')
                if end:
                    self.waiting = rest
                    self.answer(command.decode('latin1').strip())

    def close(self):
        self.server.close()
        if self.client:
            self.client.shutdown(socket.SHUT_RDWR)

    def end_connection(self):
        """The network takes the connection away."""
        number, self.active = self.active, None
        self.unconfirmed.add(number)
        self.say('+EIF: %d, ifdown, 0' % number)

    def sms_starts(self):
        self.sms_ready = True
        self.say('+EIND: 1')

    def message_comes(self):
        if self.announce:
            self.say('+CMTI: "SM", 1')
        else:
            self.say('+CMT: ,24', MESSAGE)

    def ok(self, *lines):
        self.say(*[s for s in lines if s], 'OK')

    def error(self, code):
        self.say('+CME ERROR: %d' % code)

    def answer(self, c):
        if not c:
            return
        self.seen.append(c)
        ready = self.on and self.sim == 'ready'
        registered = ready and self.radio and self.cfun == 1
        match = re.fullmatch
        if not self.sms_ready and (c.startswith(('AT+CPMS', 'AT+CMGF=', 'AT+CNMI=', 'AT+CMG', 'AT+CSCB=')) and
                                   c not in ('AT+CMGF=?', 'AT+CNMI=?')):
            self.say('ERROR')
        elif c in FIXED:
            self.ok(*FIXED[c].split('\r\n'))
        elif c == 'AT+EFUN=1':
            if time.monotonic() - self.said < QUIET:
                self.wrong.append('EFUN=1 while the modem still starts')
            self.busy_until = time.monotonic() + 0.5
            time.sleep(0.4)
            self.busy_until = 0
            self.on = self.radio = True
            self.ok()
            timer = threading.Timer(self.sms, self.sms_starts)
            timer.daemon = True
            timer.start()
        elif c == 'AT+EFUN=0':
            self.on = self.radio = False
            self.ok()
        elif c == 'AT+ESIMS?':
            self.ok('+ESIMS: %d' % (self.on and self.sim != 'none'))
        elif c == 'AT+CPIN?':
            if not self.on or self.sim == 'none':
                self.error(10)
            else:
                self.ok('+CPIN: ' + {'ready': 'READY', 'pin': 'SIM PIN', 'puk': 'SIM PUK'}[self.sim])
        elif c == 'AT+EPINC':
            self.ok('+EPINC: %d, 3, 10, 10' % self.pins)
        elif m := match(r'AT\+CPIN="(\d+)"', c):
            if m[1] == '1234':
                self.sim = 'ready'
                self.ok()
            else:
                self.pins -= 1
                self.error(16)
        elif c in SIM_ONLY:
            self.ok(SIM_ONLY[c]) if ready else self.error(10)
        elif c == 'AT+CFUN?':
            self.ok('+CFUN: %d' % (self.cfun if self.on else 0))
        elif m := match(r'AT\+CFUN=([14])', c):
            self.cfun = int(m[1])
            if self.cfun == 4 and self.active is not None:
                self.end_connection()
            self.ok()
        elif m := match(r'AT\+C(G|E)?REG\?', c):
            state = self.reg if registered else 4 if self.cfun == 4 else 0
            self.ok('+C%sREG: 2,%d%s' % (m[1] or '', state, ',"1A2B","01234567",7' if registered else ''))
        elif c.startswith('AT+CNMI='):
            self.announce = c.startswith('AT+CNMI=2,1')
            self.ok()
        elif match(r'AT\+CMGS=\d+', c):
            self.prompt = True
            self.client.sendall(b'\r\n> ')
        elif c == 'AT+CMGR=1':
            self.ok('+CMGR: 0,,24', MESSAGE)
        elif match(r'AT\+CMGD=\d+', c):
            self.ok()
        elif match(r'AT\+C[GE]?REG=[0-3]', c) or c.startswith(('AT+CSCS=', 'AT+CMGF=',
                                                               'AT+CMER=', 'AT+CGEREP=', 'AT+CTZR=')):
            self.ok()
        elif c == 'AT+COPS?':
            self.ok('+COPS: 0,2,"00101",7' if registered else '+COPS: 0')
        elif c.startswith('AT+COPS='):
            self.ok()
        elif c.startswith('AT+CPMS='):
            self.ok('+CPMS: 0, 50, 0, 50, 0, 50')
        elif c == 'AT+CPMS?':
            self.ok('+CPMS: ' + ', '.join(['"SM_P", 0, 10'] * 3))
        elif c.startswith('AT+CMGL='):
            self.ok()
        elif m := match(r'AT\+CGDCONT=1,"IPV4V6","(.*)"', c):
            self.context = m[1]
            self.ok()
        elif m := match(r'AT\+EIAAPN="(.*)",0,"IPV4V6","IPV4V6",1,"",""', c):
            if self.on and self.cfun == 1:
                self.wrong.append('a new access point while the radio is on')
            self.attach = m[1]
            self.ok()
        elif c == 'AT+CGDCONT?':
            self.ok('+CGDCONT: 1,"IPV4V6","",,0,0')
        elif c == 'AT+CGACT?':
            self.ok('+CGACT: 3,%d' % (self.active is not None))
        elif m := match(r'AT\+EAPNACT=1,"(.*)","default",0', c):
            self.activate(m[1], registered)
        elif c == 'AT+EAPNACT=0,3,0':
            if self.active is None:
                self.error(100)
            else:
                self.end_connection()
                self.ok()
        elif m := match(r'AT\+EIF=(\d+), ?"ifst", ?"(up|down)", ?\d', c):
            if m[2] == 'down':
                self.unconfirmed.discard(int(m[1]))
            self.ok()
        elif c == 'AT+CGCONTRDP':
            lines = ['+CGCONTRDP: 1,6,"ims.MNC001.MCC001.GPRS","","","198.51.100.9"']
            if self.active is not None:
                lines.append('+CGCONTRDP: 3,5,"%s.MNC001.MCC001.GPRS","192.0.2.7.255.255.255.0",'
                             '"","198.51.100.1","198.51.100.2"' % APN)
            self.ok(*lines)
        elif c == 'AT+EPDN=3,"addr"' and self.active is not None:
            self.ok('+EPDN: 3, "addr", 1, "192.0.2.7"')
        else:
            self.error(100)

    def activate(self, name, registered):
        if not registered or name != APN or self.attach != APN:
            self.error(5873)
            return
        self.active = self.link
        self.link += 1
        self.ok('+EIF: %d, ifup, 3, 1500' % self.active)
