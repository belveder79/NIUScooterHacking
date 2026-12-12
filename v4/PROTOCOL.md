# NIU KQI3 bus protocols (battery and dashboard)

Decoded from captures on a KQI3 Sport with its original NIU battery (battery bus), and with the v4 sniffer on a KQI3 Pro (dashboard bus). Everything here is reverse-engineered: "likely" and "guess" mean exactly that.

## Framing (both buses)

UART **38400 8E1**.

```
68 a1 a2 68 | ctrl | len | data[len] (each byte + 0x33) | cs | 16
cs = sum of all bytes from the first 68 up to the last data byte, & 0xFF
```

The +0x33 data offset and the layout are the same as the DL/T 645 electricity-meter protocol, with a 2-byte address (`31 CE` = battery, `21 DE` = dashboard/controller). Replies set bit 7 of ctrl (`02` → `82`). An error reply sets bit 6 as well (`C2`, `C7`, …) and carries one byte `4D`; the real battery sends about 1 % of those and the controller carries on.

One request has no length and no data: `68 31 CE 68 CF 16`.

All values below are shown with the 0x33 offset removed; 16-bit values are big-endian.

## Battery bus (`31 CE`)

Three wires at the battery connector of the controller: GND, controller TX, controller RX.

- Controller TX is **0 V while the scooter is off** and idles high (about 3.2 V) with traffic while it is on. The emulator uses this as its on/off signal and as the deep-sleep wake source.
- The controller is the master. Without answers it shows **Error 42** (battery communication failure) and limits the speed to 6 km/h.

### Poll cycle (about every 2.5 s, always in this order)

| # | Request | Meaning (inferred) | Battery reply |
|---|---|---|---|
| 1 | `02 [29 2D]` | read 45 bytes from 0x29 | `82`, 45 bytes: **live status** |
| 2 | `07 [00 10]` | read 16 bytes from 0x00 | `87`, 16 bytes ASCII `K1D36V03K1D36V01` (version) |
| 3 | `02 [00 29]` | read 41 bytes from 0x00 | `82`, 41 bytes: **static identity** |
| 4 | `CF` (no data) | ? | `8F [4D]` |
| 5 | `06 [03 63 06]` | read 6 bytes at 0x0363 | `86`, 9 bytes: `03 63 06` + YY MM DD hh mm ss (battery clock) |

### Live status (reply to `02 [29 2D]`, 45 bytes)

| Offset | Meaning | Confidence |
|---|---|---|
| 0–1 | full-charge capacity, mAh? (constant) | guess |
| 2–3 | cycle count? (constant) | guess |
| 4–5 | **pack voltage, 0.1 V** | sure |
| 6–7 | **charge current**, 0.1 A? (non-zero only while charging) | likely |
| 8–9 | **discharge current**, 0.1 A? | likely |
| 10 | **SOC, %** (drives the dashboard bars and the app) | sure |
| 11 | ? (0) | |
| 12 | state: 1 = discharging/idle, 2 = charging | likely |
| 13 | ? (`FF` discharging, `00` charging) | |
| 14–18 | **5 temperatures, °C** | likely |
| 19–44 | **13 cell voltages, mV** | sure |

The controller accepts plausible values for everything: the emulator sends voltage and current from the INA228, 5 × 25 °C, 13 equal cell voltages, state 1, byte 13 = `FF`.

### Static identity (reply to `02 [00 29]`, 41 bytes)

```
01 31 03 01 55 55 55 55 01 | serial, 16 ASCII | 2A 29 1E 21 26 05 19 | "ZF772" | EC F1 01 2F
```

Never changes. The emulator sends a made-up serial (`BK3HBB2X00000000`); don't publish the one of a real battery.

### Errors and timing

- `02` reads outside the 86-byte register map and `07` reads outside the 16-byte version get the error reply, like the real battery.
- The emulator replies 5–10 ms after a request (Berry fast loop every ~5 ms): accepted, no repeats, no Error 42.
- The controller tolerates single missing or error replies; with no replies at all, Error 42 appears within seconds.

### Battery fault codes (service manual)

31 MOS damaged, 32 water, 33 open circuit/imbalance, 34 low temperature, 35 over-temperature, 37 short circuit, 38 charge over-current, 39 discharge over-current, 40 overcharge, 41 over-discharge, **42 communication/verification failure (6 km/h limit)**. Which status bits trigger 31–41 is unknown (candidates: bytes 11 and 13).

## Dashboard bus (`21 DE`)

Five-pin cable between dashboard and controller (service manual p. 59, controller side HX25037-5BH):

| Pin | Colour | Label | Note |
|---|---|---|---|
| 1 | black | GND | |
| 2 | green | TX/RX | data; the controller drives it (controller → dashboard) |
| 3 | yellow | RX/TX | data; the dashboard drives it (dashboard → controller) |
| 4 | red | S | switch line, keep off |
| 5 | blue | P | battery voltage, keep off |

The manual's table and its connector drawing swap TX/RX between green and yellow; the directions above are what the sniffer saw. Throttle and brake levers are wired to the dashboard, which sends their readings to the controller over this bus.

The **dashboard is the master**: it sends `21DE 04` every ~35 ms, and the controller answers each with `21DE 84` 6–8 ms later. A healthy bus shows about 32 frames/s on each wire and no junk.

### Dashboard → controller `21DE 04`, 8 bytes (raw 12-bit ADC)

| Bytes | Meaning | Rest | Full |
|---|---|---|---|
| 0–1 | `06 03`, constant | | |
| 2–3 | **throttle** | ~735 | ~3100 |
| 4–5 | **left brake lever** | ~850–900 | ~3060 |
| 6–7 | **right brake lever** | ~790 | ~2400 |

### Controller → dashboard `21DE 84`, 24 bytes

| Byte(s) | Meaning |
|---|---|
| 0 | ? (01, 02 or 03, constant within one power-up) |
| 4 | flags: `10` normal, **bit 5 = headlight on** |
| 5–6 | **speed, 0.1 km/h** |
| 7 | SOC, % (from the battery) |
| 10–11 | proportional to speed (×22): motor speed? |
| 14–15 | **settings bits** (mirror of register `0F`): byte 14 bits 0–1 = regen off/low/medium/high, bit 3 = dynamic mode (speed limit) on; byte 15 bit 1 = kick start **off**, bit 2 = auto cruise on |
| 18 | `08`; `09` for a moment when the throttle is released at speed |
| 19 | flags, base `01`: **bit 1 = walk mode**, **bit 4 = throttle applied / driving**, **bit 6 = left brake**, **bit 7 = right brake** |

Bytes 4 and 19 drop to `00` when the scooter switches off.

### Register access (the app's settings travel this way)

| Request (dashboard) | Reply (controller) | Meaning |
|---|---|---|
| `21DE 01 [reg]` | `21DE 81 [value]` | read register |
| `21DE 03 [reg, value]` | `21DE 83` (empty) | write register |
| `31CE 02 [19 0B]` | `31CE 82`, 15 bytes | battery data for the display = bytes 4–18 of the battery status block, relayed by the controller |
| `31CE 06 [03 61 06 YY MM DD hh mm ss]` | | the app sets the battery clock |

| Register | Meaning |
|---|---|
| `3C` | **speed limit, 0.1 km/h** (written when dynamic mode is switched on or the limit changed in the app) |
| `0F` | **settings bits** (4 bytes), see `84` bytes 14–15; regen is written here directly |
| `16` | **app switches** (command): `05` kick start off, `06` kick start on, `07` auto cruise on, `08` auto cruise off, `0B` dynamic mode off, `0A` unknown |
| `08` / `88` | 37 bytes with a timestamp, probably a ride/log record |

Also seen: ASCII IDs `K3E13M07` and `K3E13J25` (firmware/hardware), a device `33CC` polled just before power-off, and once a device `44BB` with request `03 [05 00 00 00 05]`.

### Still open

- `84` byte 0, bytes 10–11, byte 18; command `0A`; devices `33CC`, `44BB`.
- Speed scale to be confirmed on a ride against the app or GPS.
- The status bit for fault 41 (over-discharge), so the dashboard could warn when the pack runs low.
