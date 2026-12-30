# Mainline modem, stage 5: packages and ModemManager

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Nura, installed from our packages, brings up mobile data and SMS from its own settings and apps.

**Architecture:** The kernel package gets the modem driver. `motorola-lagos-modem` copies the modem's files once and serves them, which also switches the modem on. `motorola-lagos-modemmanager` is a second copy of ModemManager with one plugin for this modem; the system's service is pointed to it. NetworkManager, Settings and Chatty then work as with any modem.

**Tech Stack:** Linux 7.4, C, POSIX shell, systemd, udev, ModemManager (GLib, meson), Alpine packages, Docker for tests on the PC.

**Spec:** `docs/superpowers/specs/2026-12-29-mainline-modem-design.md`

## Decisions

- **A copy of ModemManager, not a replacement.** Alpine builds all plugins into the daemon, so a plugin cannot be shipped alone. Alpine also updates its package often, and a patched one of the same name would be replaced. Like our libfprint, the copy lives in its own folder, and Alpine's package stays installed and untouched.
- **Adapt the other port's plugin** (GPL-2.0-or-later, by nikuzo). The author's name and copyright stay in the files and in the patch. Its patch for Android's device names is not needed: ours is a normal WWAN port.
- **The plugin, not a script, switches the SIM on**, so one program owns the AT port. `lagos-modem-at` and `lagos-modem-sms` stay test tools and are not packaged.
- **No calls are offered.** The plugin reports no voice support, so that no app starts a call without sound. Emergency calls do not work either.
- **Data is on only after the owner sets up a mobile connection.** The packages contain no connection and no access point name.

## Global Constraints

- All limits of the plans for stages 2 to 4 stay: the first phone only, never write the modem's partitions, no private values in output or commits, no calls, no roaming.
- **Data: at most 20 MB in this stage,** within the owner's 100 MB (0.46 used). Before task 5 every test connection has `autoconnect=no`, `never-default=yes`, IPv6 off and host routes only. A watcher disconnects at 5 MB per run. Every run is added to `work/modem-notes/data-used`.
- **SMS: the owner executes every sending.** The agent never calls `mmcli --messaging-create-sms`, `--send` or an app for it.
- ModemManager's debug log contains private values: it stays off on the phone, except into a file in `/run` that only a filter reads and that is deleted afterwards.
- `apk`, changes to the installed Nura, `sudo` builds, flashing, commits in the main repository and pushes each need the owner's yes. The owner runs the package build.
- Ask before downloads above about 20 MB.
- Three disproved explanations for one failure: stop and collect evidence.

## Review Focus

1. Power is lost while the modem's files are copied or written: the next start works, with no half copy (Tasks 1 and 2).
2. The modem crashes while connected: data comes back without a restart of the phone, and a modem that keeps crashing is not restarted for ever (Tasks 2 and 4).
3. The access point name is missing, wrong or from another SIM: the owner can correct it in Settings, without a restart (Task 3).
4. The SIM needs a PIN, or there is no SIM: no attempt is used up by itself, and Wi-Fi and the rest of the phone work (Tasks 3 and 4).
5. Something uses mobile data unasked, or abroad: MMS, updates, a connection that starts by itself (Tasks 4 and 5).

---

### Task 1: Safe files

**Files:** Modify `modem-files.{c,h}`, `lagos-modem-files.c`, `lagos-modem-copy`, `test-modem-files.c`; create `test-modem-copy.sh` (in `aports/motorola-lagos-modem/`).

**Interfaces:** Produces: `lagos-modem-files DIR` ends with 0 on SIGTERM and with 1 when the modem stops; `lagos-modem-copy DIR` ends with 0 without touching anything if `DIR` is complete.

- [ ] **Step 1: Write the failing tests:** a file emptied on open is synced; after create, rename and delete the directory is synced (both directories for a rename); SIGTERM during a request finishes the request, syncs and closes everything, exit 0; SIGTERM between two requests is not missed. For the copy, with small ext4 images in place of partitions: a complete copy is kept byte for byte, leftovers of an interrupted one are replaced, a missing partition leaves nothing behind.
- [ ] **Step 2: Run** `make -C aports/motorola-lagos-modem test`. Expected: the new tests fail.
- [ ] **Step 3: Implement.** Count calls of `fsync` through a function pointer that the test replaces. Block SIGTERM and wait with `ppoll`, so that it only arrives between requests.
- [ ] **Step 4: Run again.** Expected: all pass, none of the 1829 earlier checks lost.
- [ ] **Step 5: Commit** (local, after the owner's yes at the end of the stage; the same in all tasks for the main repository).

### Task 2: Driver and service packages

**Files:** Modify in `linux-lagos`: `mtk_ccci_rpc.{c,h}`, the binding, `mt6768-motorola-lagos.dts`, `mtk_ccci_test.c`. Modify in the main repository: `linux/lagos.config`, the kernel's `APKBUILD` and config, `kernel-config-checks.sh`, `check-kernel.sh`. Create `aports/motorola-lagos-modem/{APKBUILD,lagos-modem.service,82-lagos-modem.rules}`.

**Interfaces:** Produces: `lagos-modem.service`, state in `/var/lib/lagos-modem/files` (root only, 0700); the AT port has the udev properties `ID_MM_MTK_CCCI=1` and `ID_MM_PORT_TYPE_AT_PRIMARY=1`, the network interfaces of the same device `ID_MM_MTK_CCCI=1`.

- [ ] **Step 1: Write the failing tests:** KUnit: the answers to the modem's questions about pins and ADC come from a table given by the caller, an entry that is missing answers "failed". `check-kernel.sh`: the modem node has the 12 pins and the ADC channel with the values now in `mtk_ccci_rpc.c`. `kernel-config-checks.sh`: `CONFIG_WWAN=y`, `CONFIG_MTK_CCCI=m`.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Move the wiring to the device tree:** `fdd-band-gpios` (four), `sim1-gpios` and `sim2-gpios` (detect, clock, reset, data), `io-channels`. The driver reads the numbers and never requests the pins, because the modem drives them. The table of SIM interrupts stays in the driver.
- [ ] **Step 4: Offline checks:** KUnit, `W=1`, sparse, `dt_binding_check`, kernel build, kernel size for U-Boot. Expected: clean.
- [ ] **Step 5: The service.** Started by udev when `/dev/mtk_ccci_files` appears. `ExecStartPre` runs `lagos-modem-copy`. `Restart=on-failure` after 5 s, at most 5 times in 10 minutes. It may write only to its state directory, has no network, and gets no more rights than copying needs (mounting is allowed in `ExecStartPre` only).
- [ ] **Step 6: Move `lagos-7.4` forward to `lagos-modem`** (local, no merge commit needed), pin its head, kernel `pkgrel=3`. Run `tools/dev/check-aports.sh`. Expected: PASS.
- [ ] **Step 7: On the phone, test image:** `push-modem.sh`, then `check-modem.sh layout cycle files at crash sim nap`. Expected: PASS, partitions unchanged.
- [ ] **Step 8: Commit** driver, binding and device tree separately.

### Task 3: ModemManager with a plugin

**Files:** Create `aports/motorola-lagos-modemmanager/{APKBUILD,mtk-ccci.patch,zz-motorola-lagos.conf}`, `tools/dev/test-modemmanager.sh`, `tools/dev/fake-modem.py`. Modify `tools/Dockerfile`.

**Interfaces:** Consumes the udev properties of task 2. Produces: `/usr/lib/motorola-lagos-modemmanager/ModemManager` and its own `libmm-glib`; plugin `mtk-ccci` with these overrides:

| Hook | Does |
|---|---|
| `initialization_started` | Asks `+CPIN?`. If the SIM is off: access point name (if one is remembered), 3 s of quiet, `+EFUN=1` with 60 s, nothing sent meanwhile |
| messaging | `+CNMI=2,1,0,0,0`, so that new messages are stored |
| voice `check_support` | Not supported |
| bearer connect | If the name differs from the remembered one: `+EFUN=0`, `+CGDCONT`, `+EIAAPN`, `+EFUN=1`, wait up to 60 s for the network. Then `+EDALLOW`, `+EAPNACT`, the link's interface, `+EIF` up, addresses. Remember the name only after success |
| bearer disconnect | `+EAPNACT=0`, wait for `ifdown`, confirm it |
| any `+EIF … ifdown` | Confirm it, report the disconnection |

The source is commit `2c0ecd73fc024f3f906a38b4490f31bee65b437e`, the version Nura ships now (`1.25.95_git20261117`, 2.2 MB). Built with only this plugin, `builtin_plugins=true`, without MBIM, QMI and QRTR, otherwise with Alpine's options. The name is remembered in `/var/lib/ModemManager/lagos-apn` (root only). Interfaces: `wwan0` for link 0, `wwan0.N` made over netlink for link N, taking over `modem-link.c`, then `mm_base_modem_wait_link_port()`.

- [ ] **Step 1: `fake-modem.py`,** a pseudo terminal that answers as the real modem did in stages 3 and 4, with invented values, and fails the test if anything is sent during `+EFUN=1`. `test-modemmanager.sh` starts the daemon in Docker on a private D-Bus and drives it with `mmcli`.
- [ ] **Step 2: Write the failing tests:** SIM off, on, missing, PIN, PUK (a PIN is only sent when `mmcli` gives one, and once); connect with the remembered name (no `+EFUN=0`); with a new name (exactly one); with a wrong name (error, old name still remembered); link 1, 9 and 1001; the modem ends the connection; the port disappears while connected and returns; abroad, a connection is refused unless it allows roaming; ten connections each confirm their link; no `Voice` interface; the names of address, access point and SIM do not appear in the normal log.
- [ ] **Step 3: Run.** Expected: FAIL, no plugin. **Step 4: Adapt the plugin. Run again.** Expected: pass; ModemManager's own tests too.
- [ ] **Step 5: The drop-in** `ModemManager.service.d/zz-motorola-lagos.conf` sorts after Nura's own and sets `ExecStart` to our copy with `--test-quick-suspend-resume`, which leaves the modem on during sleep. Check with `systemd-analyze cat-config` in the image.

### Task 4: Nura from RAM on the first phone

**Files:** Modify `aports/device-motorola-lagos/APKBUILD` (depends on both packages, `pkgrel=17`), `tools/nura-packages.sh`, `check-aports.sh`, `check-image.sh`, `check-nura.sh`; create `tools/dev/check-nura-modem.sh`.

**Interfaces:** Produces: `check-nura-modem.sh state|data|cycle|crash|nap|quiet`. It prints states, counts and PASS or FAIL, never values.

- [ ] **Step 1: Write the checks.** `state`: service runs, SIM ready, registered at home, one modem, no Voice. `data`: with a test connection, name lookup, page and 100 pings. `cycle`: 12 times on and off. `crash`: force one, data again within 90 s. `nap`: 10 minutes asleep, registered after it, woken by a packet. `quiet`: 5 minutes connected without a packet sent. Expected on the present Nura: FAIL.
- [ ] **Step 2: The owner builds the packages** with `tools/nura-packages.sh`. It downloads build tools: ask first.
- [ ] **Step 3: Save the present state:** Nura's boot partition, `apk` package list, and the versions to go back to. Write down the commands that undo the installation, and try them with `apk --simulate`.
- [ ] **Step 4: Install the packages** on the first phone after the owner's yes, over USB. The first start uses the new kernel from RAM (`mkboot-nura.sh`), so a bad kernel costs only a restart.
- [ ] **Step 5: Run the checks,** then Wi-Fi, Bluetooth, sound and fingerprint again. Expected: PASS.
- [ ] **Step 6: Flight mode:** compare `+CFUN=4` and `+EFUN=0` on the phone. Use the one after which the network returns within 60 s when flight mode ends, and the SIM is still known. Add the case to the tests of task 3.
- [ ] **Step 7: With the owner, in the user interface:** enter the access point in Settings; mobile data on and off; flight mode; an SMS each way in Chatty, umlauts included, sent by the owner; restart ModemManager and the modem's service. If the owner agrees, set a SIM PIN for one test.

### Task 5: Clean install and documentation

**Files:** Modify `README.md`, `docs/install.md`, the design (results of stage 5).

- [ ] **Step 1: The owner builds the image** with `tools/nura-build.sh`. `check-image.sh` wants both packages, the driver, the drop-in and no stored connection. Expected: PASS.
- [ ] **Step 2: Ask how to test the clean install.** It erases Nura and everything saved in it on the first phone. Without that yes, the stage stays open at this point and the README says so.
- [ ] **Step 3: Install, set up mobile data by hand, switch Wi-Fi off, load a page in the browser.** This is the stage's exit test, with a real default route: the watcher disconnects at 5 MB. Then 10 minutes without use: count what the system sends by itself, and name the programs.
- [ ] **Step 4: Compare the checksums** of `nvram`, `nvdata`, `nvcfg`, `protect1` and `protect2` with the backup. Expected: the same.
- [ ] **Step 5: Documentation.** README: mobile data and SMS work; **no calls, and no emergency calls, in or out**; tested with one SIM and one operator; what is untested. `install.md`: how to enter the access point and the SIM's PIN. (Its step that stops ModemManager is about the computer and stays.) A note that Android and Nura each keep their own copy of the modem's files.
- [ ] **Step 6: One independent review** of the whole stage, fixes test-first, all checks again.
- [ ] **Step 7: Commit after the owner's yes.** Publishing is a separate question: first `linux-lagos`, then the main repository, then the packages. Before that, say that the second phone gets the modem packages with its next update, and that its modem partitions have no backup.

## Not in this stage

Calls and emergency calls, MMS, two connections at once, the second SIM slot, GPS, carrier settings chosen automatically, recovery after an error of the data engine (none seen so far), and fair sharing between the message queues.
