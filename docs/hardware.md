# Hardware of the Motorola Moto G06

What is inside the phone (codename `lagos`), and which Linux driver runs each part. What works for a user is in the [README](../README.md); this page is for people who work on the port.

How sure an entry is:

- **Measured:** the chip answered with its ID on our phone, or its driver runs there.
- **Stock:** read from Motorola's device tree or drivers. The same software serves several versions of the phone, so a part named there need not be in yours.
- **Unknown:** said so.

Our phone is an XT2535-14 with 4 GB of memory, 64 GB of storage and the CSOT screen. Phones with other screens exist (see [Screen and touch](#screen-and-touch)).

## Specification

| | |
|---|---|
| Model | Motorola moto g06, XT2535-14 (other numbers exist, such as XT2535-1) |
| On the EU market since | 10 September 2025 [1] |
| Size, weight | 171.4 x 77.5 x 8.3 mm, 194 g [2] |
| Protection | IP64, free fall class A (270 falls) [1] |
| Processor | MediaTek MT6768 family, sold as Helio G81 Extreme [2] |
| Memory, storage | 4 GB, 64 GB eMMC on ours; also sold with 128 and 256 GB [2]; microSD slot |
| Screen | 6.88 inch LCD, 720 x 1640, 120 Hz (measured; also 90 and 60) |
| Cameras | rear 50 MP, front 8 MP [2] |
| Battery | 5100 mAh rated [1], 5200 mAh typical; not made to be replaced by the user [1] |
| Charging | 10 W, USB-C [1] |
| Mobile network | 2G, 3G, 4G; two SIM slots; no 5G |
| Wireless | Wi-Fi 2.4 and 5 GHz, Bluetooth |
| Software from the factory | Android 15 |

[1] [EU product information sheet for the XT2535-14](https://eprel.ec.europa.eu/fiches/smartphonestablets20231669/Fiche_2429444_EN.pdf).
[2] Shops and spec sites ([Smartprix](https://www.smartprix.com/mobiles/motorola-moto-g06-ppd1f7t3cyqd), [GSMArena](https://m.gsmarena.com/motorola_moto_g06-14115.php)), not confirmed by us.

## Overview

| Part | Chip | Connected to | Linux driver | Sure? |
|---|---|---|---|---|
| Processor | MediaTek MT6768 | | device tree `mt6768.dtsi` | Measured |
| Graphics | Arm Mali-G52 r1, 2 cores | in the MT6768 | `panfrost` | Measured |
| Power chip | MediaTek MT6358 | PMIC wrapper | `mt6397-core` and its parts | Measured |
| Screen | CSOT panel, Novatek NT36528A | DSI, 4 lanes | `panel-csot-nt36528a` (ours) | Measured |
| Touch | in the NT36528A | SPI2 | `novatek-nvt-ts-spi` | Measured |
| Charger | SG Micro SGM41512SD | I2C7, 0x1a | `sgm41542_charger` | Measured |
| Fuel gauge | in the MT6358 | | `mt6358-gauge` | Measured |
| USB-C | Awinic AW35615 | I2C6, 0x24 | `fusb302` | Measured |
| Amplifier | FourSemi FS1800 | I2C7, 0x34 | `fs1800` (ours) | Measured |
| Sound | MT6768 audio engine, MT6358 codec | | `mt6768-afe-pcm`, `mt6358` | Measured |
| Wi-Fi, Bluetooth | in the MT6768 ("CONNAC", `soc1_0`) | AXI, BTIF | `mt76` (mt7615), `btmtkconsys`, `mtk-consys` (ours) | Measured |
| Modem | in the MT6768 (LR12A) | shared memory, CCIF, CLDMA | `mtk_ccci` (ours) | Measured |
| Rotation sensor | mCube MC3419 | SPI1 | `mc3419` (ours) | Measured |
| Light and proximity, front | SIP3510 | I2C on GPIO 81/84, 0x58 | `sip3510` (ours) | Measured |
| Light, rear (for the camera) | HX322x | I2C on GPIO 15/16, 0x2b | none | Measured |
| Fingerprint reader | Goodix GF3976ZS1, in the power key | SPI0 | `spidev`, and our libfprint driver | Measured |
| Camera light | Awinic AW36514 | I2C0, 0x63 | `leds-lm3643` | Measured |
| Screen bias | OCP2131 | I2C0, 0x3e | `regulator-fixed` on GPIO 169 and 165 | Stock |
| Vibration motor | | MT6358 VIBR supply | `regulator-haptic` | Measured |
| Cameras | see [below](#parts-without-a-driver) | CSI, I2C | none | Stock |
| NFC | TMS, only in some models | I2C, 0x28 | none | Stock |
| GPS, FM radio | in the connectivity block | | none | Stock |

"Ours" means written or extended for this port, in [linux-lagos](https://github.com/julieff/linux-lagos). The device tree is `arch/arm64/boot/dts/mediatek/mt6768-motorola-lagos.dts` there.

## Processor and memory

- **Cores:** 6 Cortex-A55 up to 1.8 GHz and 2 Cortex-A75 up to 2.0 GHz, 64-bit. They have 64 KB (A55) and 256 KB (A75) of second-level cache each and share 1 MB.
- **Graphics:** two cores, 299 to 1000 MHz in our table.
- **Memory:** 4 GB. The exact type is unknown; it matters for [deep sleep](power-and-clocks.md).
- **Storage:** eMMC, 62.5 GB, up to HS400 (`mtk-sd`). The microSD slot runs up to SDR104 and has a card detection pin.
- **Helper processors:** SCP (sensors), SSPM and SPM (power). We do not start the SCP. Its sensor buses are driven by Linux directly.
- **Secure world:** Trustonic. Android runs the fingerprint reader there; we do not use it.

The frequencies are those of our device tree, which was derived from another MT6768 phone. The top speeds sold for this chip are 2.0 and 1.7 GHz.

## Power

- **MT6358:** supplies, real-time clock, power key, volume up, audio codec, ADC and fuel gauge. The processor's supplies are VPROC11 (A75) and VPROC12 (A55).
- **Charger SGM41512SD:** interrupt GPIO 20. We charge at 480 mA and 4.4 V at most, well below stock's 2.4 A and 4.5 V, and only between 0 and 45 C. It also feeds 5 V to USB devices, up to 1.2 A.
- **USB-C AW35615:** interrupt GPIO 5. It behaves like a FUSB302 and answers with ID 0x9a. USB is 2.0 only (`musb`), as a device or a host.
- **Not in our phone:** stock also names other chargers, fast-charging pumps and USB-C chips (SGM41542, SC89602D, SGM41600, WT6670F, SC2150, HUSB320 and others). Of the ones we looked for (the other USB-C chips, the pumps and the WT6670F), none answered.
- **Temperature:** four NTC sensors (processor, board, USB, charger), read by the MT6768's ADC, and one in the battery. Everything slows down at 50 C (battery 45 C) and switches off at 60 C, USB and charger at 70 C.

## Screen and touch

- **Panel:** CSOT with Novatek NT36528A, 4 DSI lanes, reset GPIO 45. Its ID starts with `01 68`. The brightness is set with DSI commands; there is no separate backlight chip.
- **Notch:** 48 x 70 pixels, in the middle of the top edge, as in Motorola's `LagosliteDisplayCutoutOverlay`. (The `LagosDisplayCutoutOverlay` next to it is for a screen with more pixels.)
- **Touch:** in the same chip, on SPI2 with interrupt GPIO 1 and reset GPIO 23. It keeps no firmware: the driver loads `csot_novatek_ts_fw.bin` at every start.
- **Other screens:** Motorola's software also has files for a Tianma panel with Chipone ICNL9916X touch. Those phones exist and need another panel driver. Our driver checks the ID and does not send its commands to a panel that answers with another one.

## Sound

- **Path:** MT6768 audio engine, MT6358 codec, then the FS1800 amplifier (reset GPIO 160). Its channel 1 drives the earpiece, channel 2 the loudspeaker. The headphone socket is on the codec.
- **Plug detection:** `mt6358-accdet`. Headset buttons do not work yet.
- **Firmware:** `spk-fs1800.bin` holds the amplifier's settings.

## Wi-Fi and Bluetooth

One block in the processor with its own controller. `mtk-consys` starts it and loads its firmware; `mt76` runs Wi-Fi over AXI and `btmtkconsys` runs Bluetooth over BTIF, a serial port inside the chip. Stock's FM driver names the radio chip beside it: MT6631.

The block has no addresses of its own. Ours are made from Nura's machine ID, so a new installation gives the phone new ones.

## Modem

- **Kind:** MediaTek LR12A, 2G, 3G and LTE (FDD and TDD). Firmware on our phone: `MOLY.LR12A.R3.MP.V367.4.P25`, in the partition `modem_a` or `modem_b`. The bootloader loads it.
- **Driver:** `mtk_ccci`, written for this port. It starts the modem and offers a command port (`wwan0at0`) and mobile data (`wwan0`).
- **File service:** the modem keeps its settings and calibration in files that Linux must serve. The package `motorola-lagos-modem` does that, from a copy. The phone's own partitions are only read.
- **Pins:** SIM 1 is on GPIO 47 and 172 to 174, SIM 2 on GPIO 46 and 155 to 157. The modem switches the supplies of SIM and radio by itself.
- **ModemManager:** the package `motorola-lagos-modemmanager` brings a build of it with a plugin for this modem.
- **Works:** network, SMS, mobile data and sleep. **Not tested:** the second SIM, roaming, a SIM with a PIN. **Missing:** calls, also emergency calls.

The design and all measurements are in [the modem design](superpowers/specs/2026-12-29-mainline-modem-design.md).

## Sensors, fingerprint reader and keys

- **MC3419:** x points to the top of the phone, y to the left. There is no gyroscope and no compass.
- **SIP3510:** the maker is unknown and there is no data sheet; the `sip` in its name is made up by us. The registers were read from the stock sensor firmware.
- **HX322x:** answers, but has no driver on purpose, as only the camera needs it.
- **GF3976ZS1:** chip ID `0x02010503`, reset GPIO 179, interrupt GPIO 8. The picture has 118 x 32 usable points. Our driver compares ridges itself, because libfprint's own method needs larger pictures. Some phones may have an FPC reader instead: stock has a driver for one.
- **Keys:** power and volume up are on the MT6358, volume down on the MT6768's key matrix.
- **Camera light:** enable pin GPIO 152. Used as a torch only; the flash is held at its lowest step.

## Parts without a driver

| Part | What stock says |
|---|---|
| Rear camera | Sensor at 0x1a, lens motor at 0x0c, calibration memory at 0x50 |
| Second rear camera | A node at 0x10; our phone has one rear camera |
| Front camera | Sensor at 0x2d, calibration memory at 0x52 |
| NFC | TMS chip at 0x28: interrupt GPIO 9, enable GPIO 21 (older boards 159), download GPIO 17 |
| GPS | `gps_drv_stp`, through the connectivity block |
| FM radio | `fmradio_drv_mt6631`, through the connectivity block |

Which camera sensors are fitted is unknown. Stock has tuning files for GC50F6 (two versions), S5KJNS, GC13A0, GC08A8, SC820CS and MT815.

## Firmware files

| File | For | Package |
|---|---|---|
| `csot_novatek_ts_fw.bin` | touch | `firmware-motorola-lagos` |
| `spk-fs1800.bin` | amplifier | `firmware-motorola-lagos` |
| `soc1_0_*.bin`, `WIFI_RAM_CODE_soc1_0_1a_1.bin` | Wi-Fi, Bluetooth | `firmware-motorola-lagos` |
| modem image | modem | none: it stays in the phone's own partition |

These files belong to their makers and are not free software.

## Important partitions

The phone has two sets of start-up partitions, `_a` and `_b`.

| Partition | Contents |
|---|---|
| `boot_a`, `boot_b` | U-Boot in the slot the phone runs from (before: Android's kernel) |
| `userdata` | Nura, with its own partition table inside |
| `lk_*`, `tee_*`, `preloader_raw_*` | MediaTek's start-up chain and secure world |
| `modem_*`, `scp_*`, `sspm_*`, `spmfw_*` | Firmware of the other processors |
| `nvram`, `nvdata`, `nvcfg`, `protect1`, `protect2`, `persist`, `proinfo` | **This phone's own** IMEI, radio and sensor calibration. Never write to these, never publish them: nobody can replace them. |
| `expdb` | The bootloader copies the kernel's log here after a crash |

How to back them up and get the phone back is in [recovery.md](recovery.md).
