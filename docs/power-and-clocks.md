# Power: deep sleep and unused clocks (state at 2026-12-21)

Two investigations are parked here. Nothing in them is installed in the
image. Read this before continuing either one.

## Safety and procedure for every RAM test
- Boot only from a **full power-off**. After a crash or watchdog reset the phone
  is in a warm state: `mtk-dvfsrc` fails ("DVFSRC init failed: -2"), then the
  power controller, display and consys defer. After booting, mount debugfs and
  check `/sys/kernel/debug/devices_deferred` is empty.
- The user runs everything that needs `sudo`. A hang or crash needs the user's
  hands: power off, put the phone on the U-Boot fastboot screen, say so.
- The charger driver is active in the RAM image: do not leave it charging
  unattended, and remind the user before each test.
- Never assume the phone's state; ask. Do not retry a ping after "it rebooted".
- Loop: `tools/dev/build-kernel.sh`, `tools/dev/build-connsys-all.sh`,
  `tools/dev/mkboot-linux.sh` (env `CMDLINE=` and `OUT=` override), then
  `tools/dev/boot-linux.sh`, shell with `tools/dev/phone-sh.py 'cmd'`.
- Moving a module to the phone: `python3 -m http.server 8765 --bind <host ip>`
  in a scratch directory, then `busybox wget -O /tmp/x http://<host ip>:8765/x`
  on the phone. The host's USB address changes every boot
  (`ip -4 addr | grep "inet 172.16"`). Stop the server afterwards.
- The booted RAM kernel may be older than the checked-out `linux-lagos`. A module
  built later fails with "version magic". For a quick test, patch the hash in
  the `.ko` with `sed 's/g<new>/g<old>/'` (same length). Never do this for
  anything installed.
- After a crash, the kernel console up to the last line is recoverable:
  `tools/dev/read-part.sh expdb work/expdb-x.img` (download mode, read-only),
  then `python3 -I tools/dev/extract-pstore.py work/expdb-x.img`. Dumps stay
  in `work/` (git-ignored; they may hold private data).

## 1. Deep sleep (`mem_sleep` = `deep`)

**Goal:** real suspend-to-RAM that wakes up. **Status:** not working; the
installed system uses s2idle (`mem_sleep_default=s2idle`), which works
(power key and RTC alarm wake it, CPU idle state `cpu-sleep` is used).

### What deep sleep does on stock
Source: Motorola's `kernel-kernel_device_modules-6.6`, branch
`andriod-15-release-vvob35`, files `drivers/misc/mediatek/spm/plat_k68/`
(sparse clone in `work/stock-dm`, not in git). Stock does **not** use PSCI
`SYSTEM_SUSPEND`. It talks to the secure firmware (ATF) with vendor SMCs
(`0x82000220`-`0x8200022E`, OR `0x40000000` on arm64):

| Call | Number | Use |
|---|---|---|
| `SPM_ARGS` | `0x8200022A` | sub-commands: `SPMFW_IDX` (0), `SUSPEND` (2), `SUSPEND_FINISH` (3), `PCM_WDT` (8) |
| `SUSPEND_ARGS` | `0x82000220` | `pcm_flags`, `pcm_flags1`, `timer_val`, `resource_usage` |
| `LEGACY_SLEEP` | `0x82000225` | enters the sleep |
| `PWR_CTRL_ARGS` / `GET_PWR_CTRL_ARGS` | `0x82000224` / `0x8200022B` | set/get per-scenario settings, e.g. `wake_src` |
| `FIRMWARE_STATUS` | `0x82000221` | SPM firmware state |

Stock sequence (`spm_go_to_sleep_ex`): read `wake_src` from ATF, set flags,
`timer_val = sec * 32768`, `PCM_WDT` on (30 s), hardware watchdog notify,
`SUSPEND_ARGS`, tell the SSPM (if present), `mtk8250_request_to_sleep`,
`ARGS(SUSPEND)` then `LEGACY_SLEEP` (or a PSCI CPU suspend when CPU power-down
is allowed), `ARGS(SUSPEND_FINISH)`, read the wake status from the SPM
registers (base `0x10006000`), restore. The only SPM setup at boot is
`ARGS(SPMFW_IDX, <DRAM variant>)` (0 = LP4 3200, 1 = LP4X 3600, 2 = LP4X 3200,
3 = LP3 1866); this phone's DRAM type is unknown.

### Findings on this phone
- `tools/connsys/spm-probe/spm_probe.c` (read-only): ATF implements the calls.
  `FIRMWARE_STATUS` = 2 (loaded and running), default suspend `wake_src` =
  `0x0e87ddef` (includes the timer), pcm flags/timer = 0, an unknown SMC
  returns -1.
- `tools/connsys/spm-probe/spm_sleep_test.c` replays the stock sequence from
  a module (`stage=1 sec=10`, cpu1-7 offline, flags `0x800df` = CPU, infra and
  DDR-PHY power-down disabled). The sleep call never returns and the phone
  resets itself within about 20 s (probably the 30 s PCM watchdog), landing in
  fastboot. The expdb log ends at "sleeping 10 s", so nothing records why.
  One earlier call that overlapped a second `insmod` returned in under 1 ms
  (the loader calls the module init twice; the module now guards against it).
- Hypotheses, none verified: stock does more around the call than the module
  (SSPM/SPM IPI if SSPM exists, UART and interrupt backup, wake-source IRQs,
  DRAM and vcore handling); the SPM firmware variant may be wrong; PSCI
  `SYSTEM_SUSPEND` (what mainline uses) never runs this SPM setup.

### Ideas not tried
- The same sequence without `PCM_WDT` and with a short timer: shows whether
  the phone ever wakes by itself.
- Find the DRAM type (LK log, `mtk_dramc_get_ddr_type` logic) and send
  `SPMFW_IDX`.
- Read the SPM program counter and registers after the reset (they may survive
  a watchdog reset) with a read-only module.
- Decide first whether the gain is worth it: s2idle already reaches the CPU
  sleep state, and suspend power is unmeasured.

## 2. Dropping `clk_ignore_unused`

**Goal:** let the kernel switch off clocks nobody uses (less idle power).
**Status:** `clk_ignore_unused` stays in `aports/device-motorola-lagos/kernel-cmdline.conf`
(and `check-aports.sh` requires it). Without it the connectivity bring-up
resets the phone. `pd_ignore_unused` is already gone (RAM-tested, works).

### Method
- List of clocks the sweep disables: boot an image with
  `CMDLINE="console=tty0 trace_event=clk:clk_disable,clk:clk_unprepare"`,
  mount tracefs, read the trace. Result saved in `work/clk-disabled.txt`
  (160 names: 77 infra gates, 15 PLL/divider, about 29 muxes, the rest
  camera/audio/video). Regenerate it if the file is gone.
- Helper module `tools/connsys/spm-probe/clk_keep_main.c` (built as
  `clk_keep2`): scans the three clock providers (infracfg-ao, topckgen,
  apmixedsys) by index, claims (prepare+enable) every clock whose name is in
  `only=` (default: the list above) and not in `skip=`. Build with
  `MOD=spm-probe tools/dev/build-connsys.sh`.
- `tools/dev/clk-trial.sh` (env `ONLY=`, `SKIP=`): on a fresh boot of an
  image **without** `clk_ignore_unused`, loads `clk_keep2`, brings up WMT once
  (btif_drv, wmt_drv, wmtdetect hwinit/setid/moduleinit, `wmtlaunch -h -1`)
  and prints the result. A reset means "not enough clocks".
- Build the experiment image with
  `CMDLINE="console=tty0" tools/dev/mkboot-linux.sh`; **rebuild the default
  image afterwards** (`tools/dev/mkboot-linux.sh`) so later tests keep
  `clk_ignore_unused`.

### Results (each trial needs a full power-off first)
| Claimed | Result |
|---|---|
| nothing (image without the flag, left idle for several minutes) | the phone rebooted itself; cause not known (clock sweep or the RAM image's own watchdog) |
| all 121 non-camera/video clocks | WMT up, chip info read, no reset |
| 77 infra gates | WMT power on fails, chip id reads 0, no reset |
| infra + 15 PLL/divider clocks | phone resets |
| infra + PLL + 13 system muxes (atb scp sspm uart spi i2c pwm ulposc dxcc aes disp_pwm md2_26m md2_32k) | phone resets |

So the needed clock(s) are among the remaining 55: audio (`aud_*`,
`audio_sel`), storage (`msdc*_sel`, `ufs_sap`), `mfg_sel`, the MIPI clocks
(`mipi*_csr_*`) and the camera/image/video group (those sit in power domains
that are off anyway, so they are unlikely).

### Next trial
Previous set + `aud_*` + `audio_sel` + `mfg_sel` + `msdc*_sel` + `ufs_sap` +
`mipi*`. If it passes, halve it; if it resets, the answer is in the
camera/video group. Then claim the found clocks properly (vendor driver or
device tree), remove `clk_ignore_unused` from the command line and the
`check-aports.sh` / `check-image.sh` requirements, test on the installed
image. The consys DT node has no `clocks` at all; the vendor platform file
asks for a clock `conn` (power domain), see
`vendor/mediatek/connectivity/common/common_main/platform/mt6768.c`.

### Is it worth it?
The saving is unmeasured. `tools/dev/measure-power.sh <phone wifi ip> [seconds]`
reads battery current, deep-idle share and the busiest interrupts over SSH (the
charger must be unplugged). Measure with and without the flag first.

## Other power facts
- Installed Nura: s2idle only, schedutil cpufreq works, `cpu-sleep` (PSCI) used
  about 80 % of the time, no cluster idle state seen.
- Without `pd_ignore_unused`: display, touch, GPU, audio, WMT, Wi-Fi and
  Bluetooth all work. Power domains mfg*, vdec, venc, cam, isp and md1 are off;
  mm, mfg_async and conn are on while WMT is up. The `vgpu`/`vsram_gpu`
  regulators stay enabled while the GPU idles (possible further saving).
- s2idle test: set `/sys/class/rtc/rtc0/wakealarm` to now+N, then
  `echo mem > /sys/power/state` after `echo s2idle > /sys/power/mem_sleep`
  (the RAM image defaults to deep, which hangs).
