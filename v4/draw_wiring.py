#!/usr/bin/env python3
"""Draw the v4 wiring plan (wiring.svg / wiring.png) with schemdraw.

    python3 -m venv .venv && .venv/bin/pip install schemdraw matplotlib
    .venv/bin/python v4/draw_wiring.py

One ESP32 2-channel MOS board does everything: NIU battery (BMS) emulator on the
controller's battery COM port, INA228 current/voltage monitor in the XT60 + lead,
listen-only taps on the dashboard bus, and the blinkers with their two buttons.
The board is fed by an ISOLATED 48 V -> 12 V converter: its only ground link to
the scooter is the GND wire of the battery COM cable.
"""
from pathlib import Path

import schemdraw
import schemdraw.elements as elm
from schemdraw.segments import SegmentCircle, SegmentText

OUT = Path(__file__).resolve().parent

# wire colours
P12 = "#d62728"   # +12 V (isolated)
GND = "#222222"   # ground
LFT = "#ff7f0e"   # left blinker return (OUT1-)
RGT = "#1f77b4"   # right blinker return (OUT2-)
SIG = "#2ca02c"   # button signals
HV = "#8c1c13"    # battery 40-54 V
COM = "#9467bd"   # battery COM (UART)
I2C = "#17becf"   # I2C
V33 = "#e377c2"   # 3.3 V pull-ups
BOX = "#555555"
# dashboard cable, real wire colours
D_GRN, D_YEL, D_BLK, D_RED, D_BLU = "#2ca02c", "#c9a400", "#222222", "#d62728", "#1f77b4"
LW = 2.2


class Txt(elm.Element):
    def __init__(self, xy, s, size=11, color="black", ha="center", va="center", rot=0):
        super().__init__()
        self.segments.append(SegmentText(xy, s, align=(ha, va), rotation=rot,
                                         fontsize=size, color=color))


class Circle(elm.Element):
    def __init__(self, xy, r, color="black"):
        super().__init__()
        self.segments.append(SegmentCircle(xy, r, color=color, lw=LW))


def run():
    with schemdraw.Drawing(show=False) as d:
        d.config(fontsize=11, lw=LW)

        def wire(pts, color, lw=LW, ls="-"):
            for a, b in zip(pts, pts[1:]):
                d.add(elm.Line().at(a).to(b).color(color).linewidth(lw).linestyle(ls))

        def dot(xy, color):
            d.add(elm.Dot(radius=0.12).at(xy).color(color))

        def rect(c1, c2, ls="-", fill=None, color=BOX, lw=1.6):
            d.add(elm.Rect(corner1=c1, corner2=c2, ls=ls, fill=fill, lw=lw)
                  .color(color).at((0, 0)).theta(0))

        def text(xy, s, **kw):
            d.add(Txt(xy, s, **kw).at((0, 0)).theta(0))

        def res(a, b, color, lab, loc="top", fs=9):
            d.add(elm.Resistor().endpoints(a, b).color(color)
                  .label(lab, loc=loc, fontsize=fs, ofst=0.12))

        def v33(xy, ha="center", va="bottom"):
            text((xy[0], xy[1] + (0.12 if va == "bottom" else -0.12)), "3.3 V",
                 size=9, color=V33, ha=ha, va=va)

        def gnd(xy):
            d.add(elm.Ground().at(xy).color(GND))

        # ------------------------------------------------------------ zones
        rect((-1.0, 17.6), (44.0, 25.4), ls="--", fill="#f6f9ff")
        text((-0.6, 25.1), "HANDLEBAR", size=14, ha="left", va="top")
        rect((-1.0, -14.2), (44.0, 14.2), ls="--", fill="#fbfbf6")
        text((-0.6, -13.9), "DECK", size=14, ha="left", va="bottom")
        rect((3.8, 14.4), (38.6, 17.4), fill="#e6e6e6", color="#999999")
        text((21.2, 15.9), "steering shaft", size=11, color=BOX)

        # ------------------------------------------------------------ ESP32 board
        X0, X1, Y0, Y1 = 12.0, 22.0, 0.0, 10.0
        rect((X0, Y0), (X1, Y1), fill="#eef6ee", lw=2.0, color="black")
        text((17.0, 6.6), "ESP32 2-ch MOS board", size=12)
        text((17.0, 5.5), "Tasmota 16.0.0 (scooter build)\nbms.be · ina228.be · sniff.be\n"
             "BlinkerDriver.be", size=8.5, color=BOX)
        text((17.0, 3.2), "OUTx+ = VIN+ (12 V)\nOUTx− switched to GND", size=8, color=BOX)
        pins_r = {"34": 9.4, "35": 8.0, "26": 5.0, "27": 4.0, "G": 3.0}
        for p, y in pins_r.items():
            text((X1 - 0.15, y), "GND" if p == "G" else f"GPIO{p}", size=8, ha="right")
        text((X0 + 0.15, 8.5), "GPIO33", size=8, ha="left")   # left button
        text((X0 + 0.15, 5.0), "GPIO25", size=8, ha="left")   # right button (GPIO32 pad is dead)
        text((13.0, 0.35), "21", size=8, va="bottom")
        text((14.2, 0.35), "22", size=8, va="bottom")
        text((19.0, 0.35), "VIN+", size=8, va="bottom")
        text((21.0, 0.35), "VIN−", size=8, va="bottom")
        text((15.0, 9.65), "OUT1−", size=8, va="top")
        text((18.5, 9.65), "OUT2−", size=8, va="top")

        # ------------------------------------------------------------ blinkers
        for x, c, lab in ((15.0, LFT, "left blinkers\nfront + rear"),
                          (18.5, RGT, "right blinkers\nfront + rear")):
            wire([(x, Y1), (x, 10.8)], c)
            d.add(elm.Lamp().endpoints((x, 10.8), (x, 13.0)).color(c)
                  .label(lab, loc="bottom", ofst=0.2, fontsize=9))
            wire([(x, 13.0), (x, 13.5)], P12)
            text((x, 13.6), "+12 V", size=8.5, color=P12, va="bottom")

        # ------------------------------------------------------------ buttons + filter
        y32, y33 = 8.5, 5.0
        wire([(X0, y32), (10.6, y32)], SIG)
        dot((10.6, y32), SIG)
        res((10.6, y32), (10.6, 10.6), V33, "10k", loc="bottom")
        v33((10.6, 10.6))
        d.add(elm.Capacitor().endpoints((10.6, y32), (10.6, 6.6)).color(GND)
              .label("100n", loc="bottom", fontsize=9, ofst=0.12))
        gnd((10.6, 6.6))
        res((10.6, y32), (7.4, y32), SIG, "1k", loc="top")
        wire([(7.4, y32), (7.4, 18.4)], SIG)
        wire([(X0, y33), (11.5, y33)], SIG)
        rect((9.3, y33 - 0.55), (11.5, y33 + 0.55), fill="white", color=SIG)
        text((10.4, y33), "same\nfilter", size=7.5, color=SIG)
        wire([(9.3, y33), (5.4, y33), (5.4, 18.4)], SIG)
        for x, lab in ((5.4, "R"), (7.4, "L")):
            d.add(elm.Switch().endpoints((x, 18.4), (x, 20.8)).color(SIG))
            text((x + 0.45, 19.2), lab, size=11, color=SIG, ha="left")
            wire([(x, 20.8), (x, 21.6)], GND)
        wire([(5.4, 21.6), (7.4, 21.6)], GND)
        text((6.4, 21.75), "GND", size=8.5, va="bottom")
        text((6.4, 23.3), "blinker buttons", size=10)

        # ------------------------------------------------------------ dashboard + cable
        rect((30.4, 20.0), (39.4, 24.2), fill="white", color="black")
        text((34.9, 22.6), "dashboard", size=12)
        text((34.9, 21.2), "display · throttle · brake levers\nBluetooth (NIU app)", size=8, color=BOX)
        dash = ((32.0, D_GRN, "green  data"), (33.2, D_YEL, "yellow  data"),
                (34.4, D_BLK, "black  GND"), (35.6, D_RED, "red  S"), (36.8, D_BLU, "blue  P"))
        for x, c, lab in dash:
            wire([(x, 20.0), (x, 6.5)], c)
            text((x + 0.32, 12.6), lab, size=8.5, rot=90, color=c)
        text((40.0, 12.6), "dashboard cable\n5-pin, 38400 8E1\n(dashboard = master)",
             size=8.5, ha="left", color=BOX)

        # ------------------------------------------------------------ sniffer taps
        # green: tap at y 9.4 -> GPIO34; yellow: tap at y 8.0 -> GPIO35
        for xw, y, c, xj, up in ((32.0, 9.4, D_GRN, 28.4, True), (33.2, 8.0, D_YEL, 27.0, False)):
            dot((xw, y), c)
            d.add(elm.Schottky().endpoints((xj + 1.0, y), (xw, y)).color(c))
            wire([(xj, y), (xj + 1.0, y)], c)
            dot((xj, y), c)
            yp = y + 1.7 if up else y - 1.5
            res((xj, y), (xj, yp), V33, "8.2k", loc="bottom")
            v33((xj, yp), va="bottom" if up else "top")
            res((xj, y), (24.2, y), c, "1k", loc="top")
            wire([(24.2, y), (X1, y)], c)
        text((30.4, 11.2), "1N5817 ×2,\nring to the wire", size=8, color=BOX)
        text((25.9, 11.9), "listen-only taps", size=10)

        # ------------------------------------------------------------ battery COM (emulator)
        XC = 31.0                                  # controller left edge
        res((XC, 5.0), (25.5, 5.0), COM, "1k", loc="top")
        wire([(25.5, 5.0), (X1, 5.0)], COM)
        res((X1, 4.0), (25.5, 4.0), COM, "1k", loc="bottom")
        wire([(25.5, 4.0), (XC, 4.0)], COM)
        wire([(X1, 3.0), (XC, 3.0)], GND)
        text((XC - 0.15, 5.15), "TX", size=8, ha="right", va="bottom", color=COM)
        text((XC - 0.15, 4.15), "RX", size=8, ha="right", va="bottom", color=COM)
        text((XC - 0.15, 3.15), "GND", size=8, ha="right", va="bottom")
        text((26.8, 2.2), "battery COM port (was the pack's)\nonly ground link board ↔ scooter",
             size=8, color=COM)

        # ------------------------------------------------------------ controller + motor
        rect((XC, -12.8), (39.4, 6.5), fill="white", color="black")
        text((35.2, -2.5), "motor\ncontroller", size=13)
        for dy in (-0.45, 0.0, 0.45):
            wire([(39.4, -5.0 + dy), (40.9, -5.0 + dy)], "black", lw=1.8)
        d.add(Circle((42.0, -5.0), 1.05).at((0, 0)).theta(0))
        text((42.0, -5.0), "M\n3~", size=11)
        text((42.0, -6.6), "hub motor", size=9)

        # ------------------------------------------------------------ battery, shunt, INA228
        rect((0.0, -12.8), (7.6, -7.6), fill="#fff3e6", color="black")
        text((3.8, -9.4), "BATTERY\n13S, 40-54 V\nown BMS, no COM", size=10)
        text((3.8, -12.3), "charge port: own\ncharger (not measured)", size=7.5, color=BOX)
        YP, YN = -9.0, -11.6
        text((7.75, YP + 0.12), "XT60 +", size=8, ha="left", va="bottom", color=HV)
        text((7.75, YN + 0.12), "XT60 −", size=8, ha="left", va="bottom")
        wire([(7.6, YP), (10.0, YP)], HV, lw=3.2)
        d.add(elm.Resistor().endpoints((10.0, YP), (14.0, YP)).color(HV)
              .label("R002 shunt", loc="bottom", fontsize=9, ofst=0.15))
        wire([(14.0, YP), (XC, YP)], HV, lw=3.2)
        wire([(7.6, YN), (XC, YN)], GND, lw=3.2)
        text((XC - 0.15, YP + 0.12), "B+", size=9, ha="right", va="bottom", color=HV)
        text((XC - 0.15, YN + 0.12), "B−", size=9, ha="right", va="bottom")
        for x in (10.0, 14.0):
            dot((x, YP), HV)
            wire([(x, YP), (x, -7.0)], HV, lw=1.4)
        rect((9.2, -7.0), (15.2, -4.4), fill="white", color="black")
        text((12.2, -5.7), "INA228 (0x40)\nV, I, charge counter", size=8.5)
        text((10.0, -6.85), "VIN+", size=7, va="bottom")
        text((14.0, -6.85), "VIN−", size=7, va="bottom")
        # VBUS: thin wire from the pack side (VIN+) to the middle terminal
        dot((10.0, -8.1), HV)
        wire([(10.0, -8.1), (12.0, -8.1), (12.0, -7.0)], HV, lw=1.0)
        text((12.0, -6.85), "VBUS", size=7, va="bottom")
        text((12.15, -7.75), "pack V", size=6.5, ha="left", color=HV)
        wire([(13.0, Y0), (13.0, -4.4)], I2C)
        wire([(14.2, Y0), (14.2, -4.4)], I2C)
        text((12.8, -2.2), "SDA, SCL\n+ 3.3 V, GND", size=7.5, color=I2C, ha="right")

        # ------------------------------------------------------------ isolated DC-DC
        XI, XN = 18.0, 21.6
        rect((17.0, -6.6), (23.4, -3.4), fill="white", color="black")
        text((20.2, -4.6), "ISOLATED DC-DC\n36-75 V → 12 V", size=9)
        text((20.2, -6.25), "IN− ≠ OUT− (MΩ)", size=7.5, color=P12)
        dot((XI, YP), HV)
        d.add(elm.Fuse().endpoints((XI, YP), (XI, -6.6)).color(HV)
              .label("F2", loc="bottom", fontsize=8))
        dot((XN, YN), GND)
        wire([(XN, YN), (XN, -6.6)], GND)
        d.add(elm.Fuse().endpoints((19.0, -3.4), (19.0, Y0)).color(P12)
              .label("F1", loc="bottom", fontsize=8))
        wire([(21.0, -3.4), (21.0, Y0)], GND)
        text((21.15, -1.7), "isolated GND", size=7.5, ha="left")

        # ------------------------------------------------------------ title + legend
        text((11.0, 24.6), "NIU KQI3 v4: BMS emulator, INA228, dashboard sniffer, blinkers",
             size=15, ha="left", va="top")
        text((11.0, 23.3), "one ESP32 board; the dashboard bus is only listened to, never driven",
             size=9.5, ha="left", va="top", color=BOX)
        lx, ly = 45.0, 12.8
        text((lx, ly), "Wires", size=11, ha="left")
        for i, (c, s) in enumerate((
                (HV, "battery 40-54 V"), (GND, "GND / pack minus"),
                (P12, "+12 V isolated"), (LFT, "left blinkers − → OUT1−"),
                (RGT, "right blinkers − → OUT2−"), (SIG, "buttons → GPIO33 (L) / GPIO25 (R)"),
                (COM, "battery COM 38400 8E1"), (I2C, "I2C (INA228)"),
                (V33, "3.3 V pull-ups (board)"))):
            y = ly - 0.8 * (i + 1)
            wire([(lx, y), (lx + 1.4, y)], c)
            text((lx + 1.7, y), s, size=9, ha="left")
        ny = ly - 0.8 * 11
        text((lx, ny), "Rules", size=11, ha="left")
        for i, s in enumerate((
                "· board GND meets scooter minus only via",
                "  the COM GND wire (no second ground!)",
                "· nothing on the 12 V side touches the frame",
                "· never connect black, red or blue of the",
                "  dashboard cable to the board",
                "· 5 V from the bus never reaches a GPIO:",
                "  diode + 3.3 V pull-up per tap")):
            text((lx, ny - 0.7 * (i + 1)), s, size=8.5, ha="left")

        d.add(elm.Dot(radius=0.01).at((55.5, 0.0)).color("white"))   # keep the legend inside the image
        d.save(str(OUT / "wiring.svg"))
        d.save(str(OUT / "wiring.png"), dpi=150)


if __name__ == "__main__":
    run()
