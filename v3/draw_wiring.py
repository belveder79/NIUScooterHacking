#!/usr/bin/env python3
"""Draw the e-scooter wiring diagram (wiring.svg / wiring.png) with schemdraw.

    python3 -m venv .venv && .venv/bin/pip install schemdraw matplotlib
    .venv/bin/python draw_wiring.py

Board: ESP32-32E 2-channel MOS switch board (DC 5-60 V in, N-MOSFET low-side
outputs). OUTx+ is tied to VIN+ on the board, OUTx- is switched to GND, so
the blinkers share +12 V and their minus side goes back to OUT1-/OUT2-.
"""
from pathlib import Path

import schemdraw
import schemdraw.elements as elm
from schemdraw.segments import SegmentCircle, SegmentText

OUT = Path(__file__).resolve().parent

# wire colours
P12 = "#d62728"   # +12 V
GND = "#222222"   # ground
LFT = "#ff7f0e"   # left blinker return (OUT1-)
RGT = "#1f77b4"   # right blinker return (OUT2-)
SIG = "#2ca02c"   # switch signals to ESP inputs
HV = "#8c1c13"    # battery 40-54 V
CTL = "#888888"   # COM bus
BOX = "#555555"
LW = 2.2

# x positions of the six steering-shaft cables (left -> right)
X_L, X_R, X_12, X_G, X_SL, X_SR = 9.0, 10.8, 12.6, 14.4, 16.2, 18.0
Y_GND, Y_12 = 2.0, 0.0          # deck rails (GND above +12 V)
SHAFT_TOP, SHAFT_BOT = 13.15, 10.45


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

        # ------------------------------------------------------------ regions
        rect((-1.0, 13.4), (25.2, 23.9), ls="--", fill="#f6f9ff")
        text((-0.6, 23.6), "HANDLEBAR (Lenker)", size=14, ha="left", va="top")
        rect((-1.0, -10.4), (40.2, 10.2), ls="--", fill="#fbfbf6")
        text((-0.6, -9.9), "DECK (bottom board)", size=14, ha="left", va="bottom")
        rect((8.3, SHAFT_BOT), (18.7, SHAFT_TOP), fill="#e6e6e6", color="#999999")
        text((19.1, 11.8), "steering shaft\n6 cables", size=12, ha="left")

        # ------------------------------------------------------------ handlebar
        y_p = 22.6   # +12 V bus
        wire([(1.5, y_p), (21.85, y_p)], P12)
        text((1.5, y_p + 0.35), "+12 V", size=10, ha="left", va="bottom", color=P12)

        # front blinkers: + on the shared +12 V, - back to OUT1-/OUT2-
        wire([(X_L, SHAFT_TOP), (X_L, 14.2), (1.5, 14.2), (1.5, 15.8)], LFT)
        d.add(elm.Lamp().endpoints((1.5, 15.8), (1.5, 18.8)).color(LFT)
              .label("front L", loc="bottom", ofst=0.2))
        wire([(X_R, SHAFT_TOP), (X_R, 15.0), (4.8, 15.0), (4.8, 15.8)], RGT)
        d.add(elm.Lamp().endpoints((4.8, 15.8), (4.8, 18.8)).color(RGT)
              .label("front R", loc="bottom", ofst=0.2))
        for x in (1.5, 4.8):
            wire([(x, 18.8), (x, y_p)], P12)
            dot((x, y_p), P12)
        text((1.5, 15.55), "−", size=10, ha="right", color=LFT)
        text((4.8, 15.55), "−", size=10, ha="right", color=RGT)

        # shared +12 V cable
        wire([(X_12, SHAFT_TOP), (X_12, y_p)], P12)
        dot((X_12, y_p), P12)

        # shared GND cable -> blinker switch common and heated grips
        y_g = 20.9
        wire([(X_G, SHAFT_TOP), (X_G, y_g), (19.3, y_g), (19.3, 14.6), (23.2, 14.6)], GND)
        text((X_G + 0.15, y_g + 0.15), "GND", size=9, ha="left", va="bottom", color=GND)

        rect((15.5, 16.3), (18.9, 20.4), ls=":", color=BOX)
        text((18.6, 18.35), "blinker switch", size=9, rot=90)
        for x, lab in ((X_SL, "L"), (X_SR, "R")):
            wire([(x, SHAFT_TOP), (x, 16.8)], SIG)
            d.add(elm.Switch().endpoints((x, 16.8), (x, 19.6)).color(SIG))
            text((x + 0.4, 17.3), lab, size=11, color=SIG)
            wire([(x, 19.6), (x, y_g)], GND)
            dot((x, y_g), GND)

        # heated grips: +12 V -> onboard switch -> both grips -> GND
        rect((19.8, 13.65), (24.6, 21.9), ls=":", color=BOX)
        text((22.2, 13.95), "heated grips", size=10)
        wire([(21.85, y_p), (21.85, 21.3)], P12)
        dot((21.85, y_p), P12)
        d.add(elm.Switch().endpoints((21.85, 21.3), (21.85, 19.2)).color(P12)
              .label("onboard\nswitch", loc="bottom", ofst=0.15, fontsize=9))
        dot((21.85, 19.2), P12)
        wire([(20.5, 19.2), (23.2, 19.2)], P12)
        d.add(elm.Resistor().endpoints((20.5, 19.2), (20.5, 15.4)).color(P12)
              .label("grip L", loc="bottom", ofst=0.15, fontsize=9))
        d.add(elm.Resistor().endpoints((23.2, 19.2), (23.2, 15.4)).color(P12)
              .label("grip R", loc="bottom", ofst=0.15, fontsize=9))
        wire([(20.5, 15.4), (20.5, 14.6)], GND)
        wire([(23.2, 15.4), (23.2, 14.6)], GND)
        dot((20.5, 14.6), GND)

        # ------------------------------------------------------------ shaft labels
        for x, s, c in ((X_L, "3 L−", LFT), (X_R, "4 R−", RGT), (X_12, "1 +12V", P12),
                        (X_G, "2 GND", GND), (X_SL, "5 SW-L", SIG), (X_SR, "6 SW-R", SIG)):
            text((x + 0.42, 11.8), s, size=9.5, color=c, rot=90)

        # ------------------------------------------------------------ ESP32 MOS board
        rect((6.0, 3.1), (19.0, 9.0), fill="#eef6ee")
        text((6.4, 6.05), "ESP32 2-ch MOS switch board", size=10, rot=90)
        text((6.85, 6.05), "DC 5-60 V in · N-MOSFET 60 V", size=8, rot=90, color=BOX)
        # low-side N-MOSFETs: drain = OUTx-, source = GND
        for x, q, out, c, rev in ((X_L, "Q1", "OUT1−", LFT, True), (X_R, "Q2", "OUT2−", RGT, False)):
            fet = elm.NFet().theta(0).anchor("drain").at((x, 7.0)).color(c)
            d.add(fet.reverse() if rev else fet)
            wire([(x, 7.0), (x, SHAFT_BOT)], c)
            wire([(x, 5.5), (x, Y_GND)], GND)
            dot((x, Y_GND), GND)
            text((x + (-0.15 if rev else 0.15), 7.75), out, size=8, color=c,
                 ha="right" if rev else "left")
            text((x + (-0.3 if rev else 0.3), 4.4), q, size=9, ha="right" if rev else "left")
        # ESP32 module / logic
        rect((15.6, 3.6), (18.6, 8.2), fill="white")
        text((X_SL, 7.75), "IN L\nGPIO32", size=7, color=SIG)
        text((X_SR, 7.75), "IN R\nGPIO33", size=7, color=SIG)
        text((17.1, 5.75), "ESP32-32E\n4 MB\n\nQ1/Q2 gates:\nGPIO ?\n\nOUT1+ = OUT2+\n= VIN+", size=7.5)
        text((X_SL, 4.0), "VIN−", size=7.5, color=GND)
        text((X_SR, 4.0), "VIN+", size=7.5, color=P12)
        wire([(X_SL, 8.2), (X_SL, SHAFT_BOT)], SIG)
        wire([(X_SR, 8.2), (X_SR, SHAFT_BOT)], SIG)
        # board supply
        wire([(X_SL, 3.6), (X_SL, Y_GND)], GND)
        dot((X_SL, Y_GND), GND)
        wire([(X_SR, 3.6), (X_SR, Y_12)], P12)
        dot((X_SR, Y_12), P12)

        # shaft +12 V and GND to the rails
        wire([(X_12, SHAFT_BOT), (X_12, Y_12)], P12)
        dot((X_12, Y_12), P12)
        wire([(X_G, SHAFT_BOT), (X_G, Y_GND)], GND)
        dot((X_G, Y_GND), GND)

        # ------------------------------------------------------------ rear blinkers
        dot((X_L, 9.5), LFT)
        wire([(X_L, 9.5), (4.8, 9.5), (4.8, 7.6)], LFT)
        dot((X_R, 9.95), RGT)
        wire([(X_R, 9.95), (1.5, 9.95), (1.5, 7.6)], RGT)
        d.add(elm.Lamp().endpoints((4.8, 7.6), (4.8, 4.6)).color(LFT)
              .label("rear L", loc="top", ofst=0.2))
        d.add(elm.Lamp().endpoints((1.5, 7.6), (1.5, 4.6)).color(RGT)
              .label("rear R", loc="top", ofst=0.2))
        wire([(4.8, 4.6), (4.8, Y_12)], P12)
        wire([(1.5, 4.6), (1.5, Y_12)], P12)
        dot((4.8, Y_12), P12)
        text((3.15, 3.4), "rear blinkers\n(near rear end)", size=9, color=BOX)

        # ------------------------------------------------------------ rails
        wire([(X_L, Y_GND), (21.5, Y_GND)], GND, lw=3.2)
        wire([(1.5, Y_12), (18.6, Y_12)], P12, lw=3.2)
        text((6.0, Y_12 + 0.12), "+12 V rail", size=10, color=P12, ha="left", va="bottom")
        text((18.3, Y_GND + 0.12), "GND rail", size=10, color=GND, ha="left", va="bottom")
        d.add(elm.Fuse().endpoints((18.6, Y_12), (21.5, Y_12)).color(P12)
              .label("F1 12 V", loc="bottom", fontsize=9))

        # ------------------------------------------------------------ DC-DC
        rect((21.5, -1.0), (25.5, 3.0), fill="white", color="black")
        text((23.5, 1.0), "DC-DC\n40-54 V → 12 V", size=10)
        text((21.65, Y_GND), "OUT−", size=8, ha="left")
        text((21.65, Y_12), "OUT+", size=8, ha="left")
        text((22.5, -0.7), "IN−", size=8)
        text((24.5, -0.7), "IN+", size=8)

        # ------------------------------------------------------------ battery, controller, motor
        rect((20.5, -9.2), (27.0, -5.4), fill="#fff3e6", color="black")
        text((23.75, -7.4), "BATTERY 13S\n40-54 V", size=12)
        wire([(24.5, -5.4), (24.5, -4.6)], HV)
        d.add(elm.Fuse().endpoints((24.5, -4.6), (24.5, -2.0)).color(HV)
              .label("F2", loc="bottom", fontsize=9))
        wire([(24.5, -2.0), (24.5, -1.0)], HV)
        wire([(22.5, -5.4), (22.5, -1.0)], GND)
        text((24.75, -5.75), "+", size=10)
        text((22.75, -5.75), "−", size=11)
        rect((31.5, -9.2), (35.5, -5.4), fill="white", color="black")
        text((33.5, -7.3), "motor\ncontroller", size=11)
        wire([(27.0, -6.1), (31.5, -6.1)], HV, lw=3.2)
        wire([(27.0, -7.1), (31.5, -7.1)], GND, lw=3.2)
        wire([(27.0, -8.4), (31.5, -8.4)], CTL, lw=1.6, ls="--")
        text((29.25, -5.95), "B+", size=9, va="bottom", color=HV)
        text((29.25, -6.95), "B−", size=9, va="bottom")
        text((29.25, -8.25), "COM (data)", size=9, va="bottom", color=CTL)
        for dy in (-0.45, 0.0, 0.45):
            wire([(35.5, -7.3 + dy), (37.1, -7.3 + dy)], "black", lw=1.8)
        d.add(Circle((38.1, -7.3), 1.0).at((0, 0)).theta(0))
        text((38.1, -7.3), "M\n3~", size=11)
        text((38.1, -5.8), "hub motor", size=10)

        # ------------------------------------------------------------ legend + title
        text((27.0, 12.6), "E-scooter wiring", size=18, ha="left")
        text((27.0, 11.4), "12 V auxiliaries via DC-DC, blinkers via ESP32 MOS board (low-side)",
             size=10, ha="left", color=BOX)
        lx, ly = 27.0, 8.8
        text((lx, ly), "Wires", size=11, ha="left")
        for i, (c, s, ls) in enumerate((
                (P12, "+12 V (DC-DC out, blinker +)", "-"), (GND, "GND (common)", "-"),
                (LFT, "left blinkers − → OUT1−", "-"), (RGT, "right blinkers − → OUT2−", "-"),
                (SIG, "switch → ESP input", "-"), (HV, "battery 40-54 V", "-"),
                (CTL, "COM data line", "--"))):
            y = ly - 0.85 * (i + 1)
            wire([(lx, y), (lx + 1.4, y)], c, ls=ls)
            text((lx + 1.7, y), s, size=9.5, ha="left")
        text((lx + 7.4, ly), "Shaft cables", size=11, ha="left")
        for i, s in enumerate(("1  +12 V → grips + front blinkers",
                               "2  GND → grips + switch common",
                               "3  front L− → OUT1−", "4  front R− → OUT2−",
                               "5  switch L → ESP", "6  switch R → ESP")):
            text((lx + 7.4, ly - 0.85 * (i + 1)), s, size=9.5, ha="left")

        d.save(str(OUT / "wiring.svg"))
        d.save(str(OUT / "wiring.png"), dpi=150)


if __name__ == "__main__":
    run()
