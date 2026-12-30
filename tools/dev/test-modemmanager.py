#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Tests of our ModemManager against an imitation modem. Runs in the container:
use tools/dev/test-modemmanager.sh. Every case has its own bus and daemon.

Usage: test-modemmanager.py DAEMON [CASE]...
"""
import concurrent.futures
import importlib.util
import os
import re
import subprocess
import sys
import tempfile
import time

import gi
gi.require_version('Gio', '2.0')
from gi.repository import Gio, GLib  # noqa: E402

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('fake_modem', here + '/fake-modem.py')
fake = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fake)

MM = 'org.freedesktop.ModemManager1'
ROOT = '/org/freedesktop/ModemManager1'
STATES = {-1: 'failed', 0: 'unknown', 1: 'initializing', 2: 'locked', 3: 'disabled', 4: 'disabling',
          5: 'enabling', 6: 'enabled', 7: 'searching', 8: 'registered', 9: 'disconnecting',
          10: 'connecting', 11: 'connected'}
# What must not be in the log: numbers, names and addresses of the imitation
SECRET = re.compile(r'0010100000000|89882000|web\.example|other\.example|192\.0\.2\.|198\.51\.|1A2B|\b1234\b|5555550100|hello')


class Case:
    def __init__(self, name, daemon, number, saved=None, **modem):
        self.name, self.problems = name, []
        self.dir = tempfile.mkdtemp()
        self.saved = self.dir + '/lagos-apn'
        if saved:
            with open(self.saved, 'w') as f:
                f.write(saved + '\n')
        self.wwan = 'wwan%d' % number
        for link in ('', '.1', '.9'):
            subprocess.run(['ip', 'link', 'add', self.wwan + link, 'type', 'dummy'], check=True)
        self.modem = fake.FakeModem(self.wwan + 'at0', **modem)
        self.bus = subprocess.Popen(['dbus-daemon', '--session', '--nofork', '--print-address'],
                                    stdout=subprocess.PIPE, text=True)
        address = self.bus.stdout.readline().strip()
        self.log = open(self.dir + '/log', 'w+')
        self.daemon = subprocess.Popen(
            [daemon, '--test-session', '--no-auto-scan', '--test-enable', '--test-no-udev'],
            env=dict(os.environ, DBUS_SESSION_BUS_ADDRESS=address, MM_LAGOS_STATE=self.dir),
            stdout=self.log, stderr=self.log)
        self.connection = Gio.DBusConnection.new_for_address_sync(
            address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT |
            Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
        self.path = None
        self.until(lambda: self.call(ROOT, 'org.freedesktop.DBus.Peer', 'Ping'), 'the daemon starts')
        self.call(ROOT, MM + '.Test', 'SetProfile',
                  GLib.Variant('(ssas)', ('lagos', 'mtk-ccci', ['abstract:/' + self.wwan + 'at0'])))

    def call(self, path, interface, method, args=None, seconds=100):
        reply = self.connection.call_sync(MM, path, interface, method, args, None, 0, seconds * 1000, None)
        return reply.unpack() or True

    def until(self, what, name, seconds=20):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            try:
                if result := what():
                    return result
            except GLib.Error:
                pass
            time.sleep(0.05)
        self.problems.append('not in time: ' + name)
        return None

    def objects(self):
        return self.call(ROOT, 'org.freedesktop.DBus.ObjectManager', 'GetManagedObjects')[0]

    def get(self, name, interface=MM + '.Modem'):
        for self.path, interfaces in self.objects().items():
            return interfaces.get(interface, {}).get(name)
        return None

    def state(self):
        return STATES.get(self.get('State'))

    def wait_state(self, *states, seconds=20):
        return self.until(lambda: self.state() in states, 'state %s' % '/'.join(states), seconds)

    def enable(self):
        self.call(self.path, MM + '.Modem', 'Enable', GLib.Variant('(b)', (True,)))
        self.wait_state('registered')

    def connect(self, apn=fake.APN, **more):
        """The interface of the new connection, or an error text"""
        args = {'apn': GLib.Variant('s', apn), **more}
        try:
            bearer = self.call(self.path, MM + '.Modem.Simple', 'Connect',
                               GLib.Variant('(a{sv})', (args,)))[0]
        except GLib.Error as e:
            return 'error: ' + e.message
        p = self.call(bearer, 'org.freedesktop.DBus.Properties', 'GetAll',
                      GLib.Variant('(s)', (MM + '.Bearer',)))[0]
        self.ip = p['Ip4Config']
        return p['Interface']

    def disconnect(self):
        self.call(self.path, MM + '.Modem.Simple', 'Disconnect', GLib.Variant('(o)', ('/',)))

    def eq(self, what, value, want):
        if value != want:
            self.problems.append('%s: %r, not %r' % (what, value, want))

    def count(self, start):
        return sum(c.startswith(start) for c in self.modem.seen)

    def end(self):
        self.eq('daemon still runs', self.daemon.poll(), None)
        self.daemon.terminate()
        try:
            self.eq('daemon ends', self.daemon.wait(20), 0)
        except subprocess.TimeoutExpired:
            self.daemon.kill()
            self.problems.append('the daemon does not end')
        self.bus.terminate()
        self.eq('mistakes', self.modem.wrong, [])
        self.log.seek(0)
        log = self.log.read()
        for line in log.splitlines():
            if SECRET.search(line):
                self.problems.append('private in the log: ' + line[:150])
            if 'CRITICAL' in line or 'assert' in line.lower():
                self.problems.append(line[:200])
        if self.problems:
            self.problems += ['  log: ' + line[:180] for line in log.splitlines()[-12:]]
            self.problems.append('  asked: ' + ' '.join(self.modem.seen[-14:]))


def sim_off(c):
    """The SIM is switched on once, after the modem has fallen silent."""
    c.wait_state('disabled')
    c.eq('EFUN=1', c.count('AT+EFUN=1'), 1)
    c.eq('lock', c.get('UnlockRequired') in (0, 1), True)
    c.eq('voice', any(MM + '.Modem.Voice' in i for i in c.objects().values()), False)
    c.eq('messages', any(MM + '.Modem.Messaging' in i for i in c.objects().values()), True)
    c.enable()
    c.eq('stores messages', any(x.startswith('AT+CNMI=2,1') for x in c.modem.seen), True)


def sim_on(c):
    """A restarted ModemManager finds the SIM on."""
    c.wait_state('disabled')
    c.eq('EFUN', c.count('AT+EFUN='), 0)


def sim_none(c):
    c.wait_state('failed')
    c.eq('EFUN=1', c.count('AT+EFUN=1'), 1)
    c.eq('PINs', c.count('AT+CPIN="'), 0)


def sim_pin(c):
    c.wait_state('locked')
    c.eq('PINs sent by itself', c.count('AT+CPIN="'), 0)
    sim = c.get('Sim')
    try:
        c.call(sim, MM + '.Sim', 'SendPin', GLib.Variant('(s)', ('9999',)))
        c.problems.append('a wrong PIN was taken')
    except GLib.Error:
        pass
    c.eq('PINs sent', c.count('AT+CPIN="'), 1)
    c.call(sim, MM + '.Sim', 'SendPin', GLib.Variant('(s)', ('1234',)))
    c.wait_state('disabled')
    c.eq('PINs sent', c.count('AT+CPIN="'), 2)


def sim_puk(c):
    c.wait_state('locked')
    c.eq('PINs', c.count('AT+CPIN="'), 0)


def known_name(c):
    """The remembered name is set before the SIM is on, and not again."""
    c.wait_state('disabled')
    seen = c.modem.seen
    c.eq('name first', [x[:9] for x in seen if x.startswith(('AT+EIAAPN', 'AT+EFUN=1'))],
         ['AT+EIAAPN', 'AT+EFUN=1'])
    c.enable()
    c.eq('interface', c.connect(), c.wwan)
    c.eq('address', c.ip.get('address'), '192.0.2.7')
    c.eq('name servers', (c.ip.get('dns1'), c.ip.get('dns2')), ('198.51.100.1', '198.51.100.2'))
    c.eq('flight mode', c.count('AT+CFUN=4'), 0)
    c.disconnect()
    c.wait_state('registered')
    c.eq('links to confirm', c.modem.unconfirmed, set())


def new_name(c):
    """The first connection sets the name, once, and remembers it."""
    c.wait_state('disabled')
    c.enable()
    c.eq('interface', c.connect(), c.wwan)
    c.eq('flight mode', c.count('AT+CFUN=4'), 1)
    c.eq('saved', open(c.saved).read(), fake.APN + '\n')
    c.eq('only for root', os.stat(c.saved).st_mode & 0o777, 0o600)
    c.disconnect()
    c.eq('interface again', c.connect(), c.wwan + '.1')
    c.eq('flight mode again', c.count('AT+CFUN=4'), 1)


def wrong_name(c):
    """A wrong name is an error, is not remembered, and can be corrected."""
    c.wait_state('disabled')
    c.enable()
    c.eq('refused', c.connect('other.example').startswith('error'), True)
    c.eq('saved', open(c.saved).read(), fake.APN + '\n')
    c.eq('corrected', c.connect(), c.wwan)


def login(c):
    """A login cannot be passed on: it connects without, and the log says so."""
    c.wait_state('disabled')
    c.enable()
    told = lambda: open(c.log.name).read().count('user name and password are not used')
    c.connect()
    c.eq('told without a login', told(), 0)
    c.disconnect()
    c.eq('interface', c.connect(user=GLib.Variant('s', 'hello-user'),
                                password=GLib.Variant('s', 'hello-word')).startswith(c.wwan), True)
    c.eq('told', told(), 1)


def bad_name(c):
    """Nothing in a name can become a command."""
    c.wait_state('disabled')
    c.enable()
    names = c.count('AT+EIAAPN')
    for name in ('a"b', 'a\rATD1;', 'a;b', 'x' * 101):
        c.eq('refused', c.connect(name).startswith('error'), True)
    c.eq('dialled', c.count('ATD'), 0)
    c.eq('sent', c.count('AT+EAPNACT=1') + c.count('AT+EIAAPN') - names, 0)


def link_9(c):
    c.wait_state('disabled')
    c.enable()
    c.eq('interface', c.connect(), c.wwan + '.9')


def abroad(c):
    c.wait_state('disabled')
    c.enable()
    c.eq('refused', c.connect(**{'allow-roaming': GLib.Variant('b', False)}).startswith('error'), True)
    c.eq('activated', c.count('AT+EAPNACT=1'), 0)
    c.eq('allowed', c.connect(**{'allow-roaming': GLib.Variant('b', True)}), c.wwan)


def network_ends(c):
    """The network takes the connection away: known at once, and it can come back."""
    c.wait_state('disabled')
    c.enable()
    c.connect()
    c.wait_state('connected')
    c.modem.end_connection()
    c.wait_state('registered', seconds=5)
    c.until(lambda: not c.modem.unconfirmed, 'the link is confirmed', 5)
    c.eq('again', c.connect(), c.wwan + '.1')


def port_gone(c):
    """The modem crashes while connected; the daemon goes on. (It drops the modem when
    the kernel says that the port is gone, which only the phone can show.)"""
    c.wait_state('disabled')
    c.enable()
    c.connect()
    c.modem.close()
    time.sleep(1)
    try:
        c.disconnect()
    except GLib.Error:
        pass
    c.eq('still answers', c.state() is not None, True)


def ten_times(c):
    c.wait_state('disabled')
    c.enable()
    for i in range(10):
        c.modem.link = i % 2
        c.eq('interface', c.connect(), c.wwan + ('.1' if i % 2 else ''))
        c.disconnect()
    c.eq('links to confirm', c.modem.unconfirmed, set())
    c.eq('connections', c.count('AT+EAPNACT=1'), 10)


def flight_mode(c):
    c.wait_state('disabled')
    c.enable()
    c.call(c.path, MM + '.Modem', 'Enable', GLib.Variant('(b)', (False,)))
    c.call(c.path, MM + '.Modem', 'SetPowerState', GLib.Variant('(u)', (2,)))
    c.eq('CFUN', c.modem.cfun, 4)
    c.eq('SIM stays on', c.count('AT+EFUN=0'), 0)
    c.enable()
    c.eq('CFUN', c.modem.cfun, 1)


def has_messages(c):
    return any(MM + '.Modem.Messaging' in i for i in c.objects().values())


def send(c):
    """'sent', or an error text"""
    try:
        sms = c.call(c.path, MM + '.Modem.Messaging', 'Create', GLib.Variant('(a{sv})', ({
            'number': GLib.Variant('s', '+15555550100'), 'text': GLib.Variant('s', 'hello')},)))[0]
        c.call(sms, MM + '.Sms', 'Send')
        return 'sent'
    except GLib.Error as e:
        return 'error: ' + e.message


def messages(c):
    """The texts of the messages that came in"""
    texts = []
    for sms in c.call(c.path, MM + '.Modem.Messaging', 'List')[0]:
        p = c.call(sms, 'org.freedesktop.DBus.Properties', 'GetAll', GLib.Variant('(s)', (MM + '.Sms',)))[0]
        if p['State'] == 3:
            texts.append(p['Text'])
    return texts


def sms_late(c):
    """The part for SMS is ready only some time after the SIM."""
    c.wait_state('disabled')
    c.enable()
    c.eq('message sent', (send(c), c.modem.sent), ('sent', 1))
    c.eq('new messages are stored', c.modem.announce, True)
    c.modem.message_comes()
    c.until(lambda: messages(c) == ['hello'], 'the message that came in', 5)


def sms_never(c):
    """Without SMS, the rest still works."""
    c.wait_state('disabled')
    c.enable()
    c.eq('messages', has_messages(c), False)
    c.eq('connected', c.connect(), c.wwan)


KNOWN = {'saved': fake.APN, 'attach': ''}
CASES = [
    (sim_off, {}), (sim_on, {'on': True}), (sim_none, {'sim': 'none'}), (sim_pin, {'sim': 'pin'}),
    (sim_puk, {'sim': 'puk'}), (known_name, KNOWN), (new_name, {'attach': ''}), (wrong_name, KNOWN),
    (login, KNOWN),
    (bad_name, KNOWN), (link_9, {**KNOWN, 'link': 1009}), (abroad, {**KNOWN, 'reg': 5}),
    (network_ends, KNOWN), (port_gone, KNOWN), (ten_times, KNOWN), (flight_mode, KNOWN),
    (sms_late, {'sms': 5}), (sms_never, {**KNOWN, 'sms': 1e6}),
]


def run(number):
    test, options = CASES[number]
    c = None
    try:
        c = Case(test.__name__, sys.argv[1], number + 10, **options)
        if c.path is None:
            # Without SMS it appears only after 30 s.
            c.until(lambda: c.get('State') is not None, 'a modem', 50)
        test(c)
    except Exception as e:  # noqa: BLE001 a broken case is a failed one
        if not c:
            return test.__name__, [repr(e)]
        c.problems.append(repr(e)[:300])
    c.end()
    return test.__name__, c.problems


if __name__ == '__main__':
    chosen = [i for i, (t, _) in enumerate(CASES) if not sys.argv[2:] or t.__name__ in sys.argv[2:]]
    failed = 0
    with concurrent.futures.ProcessPoolExecutor(len(CASES)) as pool:
        for name, problems in pool.map(run, chosen):
            print('%s: %s' % ('FAIL' if problems else 'pass', name))
            for p in problems:
                print('    ' + p)
            failed += bool(problems)
    print('%d cases, %d failed' % (len(chosen), failed))
    sys.exit(failed != 0)
