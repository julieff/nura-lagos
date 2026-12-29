#!/usr/bin/python3
# SPDX-License-Identifier: LGPL-2.1-or-later
"""Unlock the locked screen with a saved finger, beside the PIN.

While the screen is on and locked, fprintd checks touches. On a match the login
manager is asked to unlock this session, which Phosh follows. Nothing changes
for logging in, sudo or the PIN: after LIMIT refused touches, or while the
password store is still closed (first login), only the PIN works.
Phosh is getting this itself: https://gitlab.gnome.org/World/Phosh/phosh/-/merge_requests/2026
"""

import os
import signal
import sys

from gi.repository import Gio, GLib

LIMIT = 5  # refused touches until only the PIN works
MAX_ERRORS = 3  # failed starts of the reader until the screen comes on again
RETRY_MS = 1000
# Strength and milliseconds. The usual feedback for keys is too short to feel here.
BUZZ_MATCH = [(1.0, 100)]
BUZZ_REFUSED = [(1.0, 80), (0.0, 80), (1.0, 80)]
COUNT = os.path.join(os.environ["XDG_RUNTIME_DIR"], "lagos-fingerprint-refused")

LOGIN = "org.freedesktop.login1"
SESSION = LOGIN + ".Session"
FPRINT = "net.reactivated.Fprint"
DEVICE = FPRINT + ".Device"
SAVER = ("org.gnome.ScreenSaver", "/org/gnome/ScreenSaver", "org.gnome.ScreenSaver")
PROPERTIES = "org.freedesktop.DBus.Properties"


def log(text):
    print(text, flush=True)


def call(bus, name, path, interface, method, args=None, timeout=5000):
    return bus.call_sync(
        name, path, interface, method, args, None, Gio.DBusCallFlags.NONE, timeout, None
    ).unpack()


def get(bus, name, path, interface, prop):
    return call(bus, name, path, PROPERTIES, "Get", GLib.Variant("(ss)", (interface, prop)))[0]


class Refused:
    """How many touches were refused since the last unlocking; survives a restart of the service."""

    def read(self):
        try:
            with open(COUNT) as f:
                return int(f.read())
        except FileNotFoundError:
            return 0
        except (OSError, ValueError):
            return LIMIT

    def write(self, n):
        with open(COUNT, "w") as f:
            f.write(str(n))


class Unlocker:
    def __init__(self):
        self.system = Gio.bus_get_sync(Gio.BusType.SYSTEM)
        self.user = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.refused = Refused()
        self.device = None  # claimed
        self.status_id = 0  # and checking touches
        self.errors = 0
        self.retry_id = 0

        user = call(
            self.system,
            LOGIN,
            "/org/freedesktop/login1",
            LOGIN + ".Manager",
            "GetUser",
            GLib.Variant("(u)", (os.getuid(),)),
        )[0]
        self.session = get(self.system, LOGIN, user, LOGIN + ".User", "Display")[1]
        if get(self.system, LOGIN, self.session, SESSION, "Type") not in ("wayland", "x11"):
            sys.exit("no graphical session")
        if get(self.system, LOGIN, self.session, SESSION, "Class") != "user":
            sys.exit(0)  # the login screen: always the password

        none = Gio.DBusSignalFlags.NONE
        self.system.signal_subscribe(
            LOGIN,
            PROPERTIES,
            "PropertiesChanged",
            self.session,
            SESSION,
            none,
            lambda *a: self.update(),
        )
        self.user.signal_subscribe(
            SAVER[0], SAVER[2], "ActiveChanged", SAVER[1], None, none, self.on_screen
        )
        self.system.signal_subscribe(
            "org.freedesktop.DBus",
            "org.freedesktop.DBus",
            "NameOwnerChanged",
            "/org/freedesktop/DBus",
            FPRINT,
            none,
            self.on_fprintd,
        )
        self.update()

    # ---- may a finger unlock now? ----

    def locked(self):
        return get(self.system, LOGIN, self.session, SESSION, "LockedHint")

    def allowed(self):
        """Asked anew each time, and no whenever something does not answer."""
        try:
            return (
                self.locked()
                and get(self.system, LOGIN, self.session, SESSION, "Active")
                and not call(self.user, *SAVER, "GetActive")[0]
                and self.refused.read() < LIMIT
                and not get(
                    self.user,
                    "org.freedesktop.secrets",
                    "/org/freedesktop/secrets/aliases/default",
                    "org.freedesktop.Secret.Collection",
                    "Locked",
                )
            )
        except GLib.Error as e:
            log(f"Not now: {e.message}")
            return False

    def on_screen(self, *args):
        self.errors = 0
        # Off and on again quickly: the finger on the key is a new touch.
        if args[5].unpack()[0]:
            self.stop()
        self.update()

    def on_fprintd(self, *args):
        if not args[5].unpack()[2] and self.device:
            log("fprintd is gone")
            self.drop()
            self.failed()

    def update(self):
        try:
            if not self.locked():
                self.refused.write(0)
        except GLib.Error:
            pass
        if not self.allowed():
            self.stop()
        elif not self.device and not self.retry_id and self.errors < MAX_ERRORS:
            self.start()

    # ---- the reader ----

    def fprint(self, method, args=None, timeout=15000):
        return call(self.system, FPRINT, self.device, DEVICE, method, args, timeout)

    def start(self):
        try:
            path = call(
                self.system,
                FPRINT,
                "/net/reactivated/Fprint/Manager",
                FPRINT + ".Manager",
                "GetDefaultDevice",
                timeout=15000,
            )[0]
            call(
                self.system, FPRINT, path, DEVICE, "ListEnrolledFingers", GLib.Variant("(s)", ("",))
            )
            call(self.system, FPRINT, path, DEVICE, "Claim", GLib.Variant("(s)", ("",)), 15000)
            self.device = path
            self.check()
        except GLib.Error as e:
            if "NoEnrolledPrints" in (Gio.DBusError.get_remote_error(e) or ""):
                self.errors = MAX_ERRORS  # look again when the screen comes on
                return
            log(f"The reader does not start: {e.message}")
            self.stop()
            self.failed()

    def check(self):
        self.status_id = self.system.signal_subscribe(
            FPRINT,
            DEVICE,
            "VerifyStatus",
            self.device,
            None,
            Gio.DBusSignalFlags.NONE,
            self.on_status,
        )
        self.fprint("VerifyStart", GLib.Variant("(s)", ("any",)))

    def end_check(self):
        # First: fprintd reports a check that is stopped as a refused touch.
        if self.status_id:
            self.system.signal_unsubscribe(self.status_id)
            self.status_id = 0
            self.fprint("VerifyStop")

    def drop(self):
        if self.status_id:
            self.system.signal_unsubscribe(self.status_id)
        self.status_id, self.device = 0, None

    def stop(self):
        if self.retry_id:
            GLib.source_remove(self.retry_id)
            self.retry_id = 0
        if not self.device:
            return
        try:
            self.end_check()
        except GLib.Error as e:
            log(f"Stopping the check: {e.message}")
        try:
            self.fprint("Release")
        except GLib.Error as e:
            log(f"Releasing the reader: {e.message}")
        self.drop()

    def failed(self):
        self.errors += 1
        if self.errors < MAX_ERRORS and not self.retry_id:
            self.retry_id = GLib.timeout_add(RETRY_MS, self.retry)

    def retry(self):
        self.retry_id = 0
        self.update()
        return GLib.SOURCE_REMOVE

    def on_status(self, *args):
        result, done = args[5].unpack()
        if not done:
            return  # "touch again": fprintd goes on by itself
        if result == "verify-match":
            if self.allowed():
                log("Unlocked")
                self.buzz(BUZZ_MATCH)
                try:
                    call(self.system, LOGIN, self.session, SESSION, "Unlock")
                except GLib.Error as e:
                    log(f"Cannot unlock: {e.message}")
            self.stop()
        elif result == "verify-no-match":
            n = self.refused.read() + 1
            self.refused.write(n)
            log(f"Refused ({n} of {LIMIT})")
            self.buzz(BUZZ_REFUSED)
            if not self.allowed():
                self.stop()
                return
            try:
                self.end_check()
                self.check()
            except GLib.Error as e:
                log(f"The reader does not go on: {e.message}")
                self.stop()
                self.failed()
        else:
            log(f"The reader reports {result}")
            self.stop()
            self.failed()

    def buzz(self, pattern):
        self.user.call(
            "org.sigxcpu.Feedback",
            "/org/sigxcpu/Feedback",
            "org.sigxcpu.Feedback.Haptic",
            "Vibrate",
            GLib.Variant("(sa(du))", ("motorola-lagos-fingerprint", pattern)),
            None,
            Gio.DBusCallFlags.NONE,
            1000,
            None,
            None,
        )


def main():
    loop = GLib.MainLoop()
    unlocker = Unlocker()
    signal.signal(signal.SIGTERM, lambda *a: loop.quit())
    loop.run()
    unlocker.stop()


if __name__ == "__main__":
    main()
