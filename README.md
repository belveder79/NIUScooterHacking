# Hacking NIU Electric Scooters (KQI series) - ESP32 BMS emulator, dashboard sniffer and blinkers

This repository is supposed to serve as a summary of findings when trying to customize the experience of NIU scooters for me in a private manner. It started as an ESP32-driven workaround for broken batteries and has grown into one small board that does it all. I hope it is useful for others.

## Background Story

I bought a [NIU KQI3 Pro](https://shopeu.niu.com/en-at/products/niu-kqi3-pro-electric-kick-scooter-at-version) scooter at the end of 2024 and it has taken me already almost 4500km since then. Those are very nice scooters and they are really well made. Read [more](./bg.md)...

## Current version: all-in-one board (v4)

One ESP32 board in the deck, running [Tasmota](https://github.com/arendst/Tasmota) with [Berry](https://tasmota.github.io/docs/Berry/) scripts:

- **BMS emulator** for a third-party battery pack: answers all of the controller's battery requests, so there is no Error 42 and no 6 km/h limit.
- **Real battery data** from an **INA228** current/voltage monitor in the XT60 + lead: voltage, current, SOC from counted charge, Ah used, lowest voltage, peak current, cutoff counter.
- **Dashboard sniffer:** two listen-only taps on the dashboard ↔ controller bus. Speed, throttle, brake levers, light, walk mode and the NIU app's settings (regen, cruise, kick start, speed limit) on the board's web page and in its JSON.
- **Ride log:** one line per ride with km, Wh, Wh/km, max speed, SOC and more in `/rides.csv`.
- **Blinkers** front and rear with two filtered handlebar buttons.
- **Deep sleep** whenever the scooter is off, instant wake when it is switched on (new `ULP.sleep_pin()` in the patched firmware).

![v4 wiring plan](./v4/wiring.png)

The important rule: the board is fed by an **isolated** 48 V → 12 V converter, and its ground meets the scooter's minus only through the GND wire of the battery COM cable. A second ground path crashed the ESP32 on every throttle release.

| What | Where |
|---|---|
| Full write-up: hardware, wiring, firmware, setup, scripts, known issues | [v4.md](./v4.md) |
| Wiring plan (PNG/SVG, generated) | [v4/wiring.png](./v4/wiring.png), [v4/draw_wiring.py](./v4/draw_wiring.py) |
| Berry scripts | [v4/](./v4) (`autoexec.be`, `bms.be`, `ina228.be`, `sniff.be`, `BlinkerDriver.be`) |
| Battery and dashboard bus protocols | [v4/PROTOCOL.md](./v4/PROTOCOL.md) |
| Firmware: stripped Tasmota 16.0.0 with soft AP, ULP relay hold and `ULP.sleep_pin` | [prebuilts](./prebuilts) (`*-16.0.0-scooter.bin`, `tasmota32_16.0.0_scooter.patch`) |

Quick start:

1. Wire the board as in the plan (check the converter's IN− to OUT− reads MΩ first).
2. Flash `prebuilts/tasmota32.factory-16.0.0-scooter.bin` (first time) or upload `prebuilts/tasmota32-16.0.0-scooter.bin` in the web UI.
3. Connect to the board's access point (`http://192.168.4.1`), set the module template and the console settings from [v4.md](./v4.md#tasmota-setup), and set a web password.
4. Upload the five scripts from [v4/](./v4) and restart. Switch the scooter on: no Error 42, battery values on the web page. `Sniff 1` starts the dashboard sniffer.

## Earlier versions

| Version | What | Read more |
|---|---|---|
| v1 | first battery emulator | [v1.md](./v1.md) |
| v2 | battery emulator on an ESP32 relay board, voltage divider for SOC, ULP pulse-counter wake | [v2.md](./v2.md) |
| v3 | separate blinker controller on the 12 V rail, sleep/wake by button | [v3.md](./v3.md) |

v4 replaces v1/v2 (proper answers to the whole poll cycle, measured instead of estimated SOC, reliable wake) and includes v3's blinkers. The v3 blinker board can also run the v4 firmware image.

## More links to modify the NIU scooters

Here are a few links for modifying the NIU scooters:

- Update App video on [Youtube](https://www.youtube.com/watch?v=AeFOrXQ4Fkc)
- [NIU Firmwares](https://github.com/scooterhacking/niu_scooters)
- Explainer video on [Youtube](https://www.youtube.com/watch?v=alblypvLAAQ)

## Disclaimer

⚠️ DANGER OF ELECTROCUTION ⚠️

You very likely loose any guarantee or warranty when modifying your scooter. I don't take any responsibility for any lost warranty or guarantee, any personal harm to anyone, or if anything else going wrong neither during assembly or use. Nor do I take any responsibility if you violate any local regulations concerning driving safety or local guidelines (e.g. max speed in Austria is 25km/h, in Germany it is 20km/h, and so on). Also I have to repeat at this point what is mentioned also in the [Tasmota](https://github.com/arendst/Tasmota) repository in a modified form, particular because working with DC is even more dangerous than working with AC probably:

If your device connects to mains electricity (AC power) there is danger of electrocution if not installed properly - this applies mainly to the part where you connect the charger to the controller/battery/scooter. If you don't know how to install it (or what you are doing overall), either leave it or please call an expert in electronics or talk to a repair shop guy for scooters. Remember: SAFETY FIRST. It is not worth the risk to yourself, your family and your home if you don't know exactly what you are doing. I don't take any responsibility nor liability for for any software part on this page nor for the installation or any tips, advice, videos, etc. given by anyone else in the issues section or elsewhere.

 
