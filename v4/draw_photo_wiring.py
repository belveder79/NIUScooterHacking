#!/usr/bin/env python3
"""Photo wiring plan (v4): INA228 breakout, ESP32 2-ch MOS board, KQi3 controller, buttons.

    python3 -m venv .venv && .venv/bin/pip install pillow matplotlib   # matplotlib only for its DejaVu font
    .venv/bin/python v4/draw_photo_wiring.py                            # writes v4/photo_wiring.jpg

Header holes of the ESP32 board come from the silkscreen on the back of the board
(the 2- and 4-channel versions share the pinout). Board photo = front view.
Controller connectors as labelled in bg.md.
"""
import sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else REPO / "v4" / "photo_wiring.jpg"
FONT = sys.argv[2] if len(sys.argv) > 2 else None
if FONT is None:
    try:
        import matplotlib
        FONT = str(Path(matplotlib.get_data_path()) / "fonts" / "ttf" / "DejaVuSans.ttf")
    except ImportError:
        FONT = "DejaVuSans.ttf"                                  # system font path
CTRL = sys.argv[3] if len(sys.argv) > 3 else str(REPO / "imgs" / "v4_controller.jpg")


def font(sz, bold=False):
    return ImageFont.truetype(FONT.replace("DejaVuSans.ttf", "DejaVuSans-Bold.ttf") if bold else FONT, sz)


def load_rgb(p):
    im = Image.open(p).convert("RGBA")
    bg = Image.new("RGBA", im.size, "white")
    bg.alpha_composite(im)
    return bg.convert("RGB")


# ---------------------------------------------------------------- images and placement
SB, SI, SC = 1.4, 0.8, 0.85                                  # scale: board, INA228, controller
board = load_rgb(REPO / "imgs" / "v3_board.png")             # 1099 x 966
board = board.resize((round(board.width * SB), round(board.height * SB)), Image.LANCZOS)
ina = load_rgb(REPO / "imgs" / "v4_ina228.jpg")              # 600 x 843, header at the bottom
INA_W0 = ina.width
ina = ina.rotate(90, expand=True)                            # header points right
ina = ina.resize((round(ina.width * SI), round(ina.height * SI)), Image.LANCZOS)
ctrl = load_rgb(CTRL)
CTRL_TOP = 130                                               # coordinates below are in the original listing photo
if ctrl.height > 1200:                                       # uncropped photo: cut the shop heading off
    ctrl = ctrl.crop((0, CTRL_TOP, ctrl.width, ctrl.height))
ctrl = ctrl.resize((round(ctrl.width * SC), round(ctrl.height * SC)), Image.LANCZOS)

BX, BY = 820, 560          # board
IX, IY = 40, 1150          # INA228
CX, CY = 2760, 470         # controller
W, H = CX + ctrl.width + 40, 2010
canvas = Image.new("RGB", (W, H), "white")
canvas.paste(board, (BX, BY))
canvas.paste(ina, (IX, IY))
canvas.paste(ctrl, (CX, CY))
d = ImageDraw.Draw(canvas)


def ina_pt(x, y):          # upright INA228 crop -> canvas
    return (IX + y * SI, IY + (INA_W0 - 1 - x) * SI)


def ctl_pt(x, y):          # original controller photo -> canvas
    return (CX + x * SC, CY + (y - CTRL_TOP) * SC)


def bpt(x, y):             # original board photo -> canvas
    return (BX + x * SB, BY + y * SB)


# header holes (board photo, front): x per column, y per row (row 1 = bottom)
COLX = {"LO": 425, "LI": 465, "RI": 942, "RO": 985}
ROWY = {1: 767, 2: 728, 3: 687, 4: 645, 5: 604, 6: 562, 7: 520, 8: 479, 9: 437, 10: 395}
PITCH = 41 * SB
# P4 (front, left to right): IO0, GND, GND, RX, TX, 5V (square pad)
P4X = {"IO0": 600, "GND1": 643, "GND2": 685, "RX": 727, "TX": 768, "5V": 810}


def hole(col, row):
    return bpt(COLX[col], ROWY[row])


BLK, CY_, PK, RD, GR, PU = "#222222", "#0a9396", "#d6338c", "#b3261e", "#666666", "#7b2cbf"
DGRN, DYEL, OR, BL = "#2b9348", "#d4a200", "#e8590c", "#1c7ed6"


# ---------------------------------------------------------------- drawing helpers
def wire(pts, color, w=7):
    d.line(pts, fill="white", width=w + 6, joint="curve")
    d.line(pts, fill=color, width=w, joint="curve")


def hop_h(x0, x1, y, color, hops, w=7):
    """horizontal wire from x0 to x1 at y, jumping over the vertical wires at x in hops"""
    xs = sorted(hops, reverse=x0 > x1)
    cur = x0
    for hx in xs:
        a, b = (hx - 18, hx + 18) if x1 > x0 else (hx + 18, hx - 18)
        wire([(cur, y), (a, y)], color, w)
        d.arc((hx - 18, y - 18, hx + 18, y + 18), 180, 360, fill="white", width=w + 6)
        d.arc((hx - 18, y - 18, hx + 18, y + 18), 180, 360, fill=color, width=w)
        cur = b
    wire([(cur, y), (x1, y)], color, w)


def hop_v(x, y0, y1, color, hops, w=7):
    """vertical wire from y0 to y1 at x, jumping over the horizontal wires at y in hops"""
    ys = sorted(hops, reverse=y0 > y1)
    cur = y0
    for hy in ys:
        a, b = (hy - 18, hy + 18) if y1 > y0 else (hy + 18, hy - 18)
        wire([(x, cur), (x, a)], color, w)
        d.arc((x - 18, hy - 18, x + 18, hy + 18), 270, 90, fill="white", width=w + 6)
        d.arc((x - 18, hy - 18, x + 18, hy + 18), 270, 90, fill=color, width=w)
        cur = b
    wire([(x, cur), (x, y1)], color, w)


def ring(p, color, r=16):
    x, y = p
    d.ellipse((x - r - 1, y - r - 1, x + r + 1, y + r + 1), outline="white", width=8)
    d.ellipse((x - r, y - r, x + r, y + r), outline=color, width=5)


def tag(p, s, color, anchor="lm", sz=26, bold=True):
    f = font(sz, bold)
    box = d.textbbox(p, s, font=f, anchor=anchor)
    d.rounded_rectangle((box[0] - 8, box[1] - 5, box[2] + 8, box[3] + 5), 8, fill="white", outline=color, width=3)
    d.text(p, s, font=f, fill=color, anchor=anchor)


def note(p, s, sz=21, color=GR, anchor="lm"):
    d.text(p, s, font=font(sz), fill=color, anchor=anchor)


def jdot(p, color):
    x, y = p
    d.ellipse((x - 10, y - 10, x + 10, y + 10), fill=color, outline="white", width=2)


def resistor(a, b, color, label, side="r"):
    """IEC resistor box centred on the segment a-b (the segment itself is drawn by wire())"""
    (x0, y0), (x1, y1) = a, b
    mx, my = (x0 + x1) / 2, (y0 + y1) / 2
    vert = abs(x1 - x0) < abs(y1 - y0)
    L, Wd = 54, 22
    box = (mx - Wd / 2, my - L / 2, mx + Wd / 2, my + L / 2) if vert else (mx - L / 2, my - Wd / 2, mx + L / 2, my + Wd / 2)
    d.rectangle((box[0] - 3, box[1] - 3, box[2] + 3, box[3] + 3), fill="white")
    d.rectangle(box, fill="white", outline=color, width=5)
    if vert:
        p = (box[2] + 10, my) if side == "r" else (box[0] - 10, my)
        d.text(p, label, font=font(22, True), fill=color, anchor="lm" if side == "r" else "rm")
    else:
        d.text((mx, box[1] - 8) if side != "b" else (mx, box[3] + 8), label, font=font(22, True), fill=color,
               anchor="mb" if side != "b" else "mt")


def capacitor(a, b, color, label, side="r"):
    """capacitor plates across the vertical segment a-b"""
    (x, y0), (_, y1) = a, b
    my = (y0 + y1) / 2
    d.rectangle((x - 24, my - 10, x + 24, my + 10), fill="white")
    for dy in (-7, 7):
        d.line([(x - 22, my + dy), (x + 22, my + dy)], fill=color, width=6)
    p = (x + 32, my) if side == "r" else (x - 32, my)
    d.text(p, label, font=font(22, True), fill=color, anchor="lm" if side == "r" else "rm")


def diode(c, color, label):
    """Schottky on a horizontal wire: anode left (GPIO side), cathode/ring right (bus side)"""
    x, y = c
    h = 20
    d.rectangle((x - h - 4, y - h - 4, x + h + 8, y + h + 4), fill="white")
    d.polygon([(x - h, y - h), (x - h, y + h), (x + h - 4, y)], fill=color)
    d.line([(x + h - 2, y - h), (x + h - 2, y + h)], fill=color, width=6)
    d.line([(x + h - 2, y - h), (x + h + 6, y - h)], fill=color, width=4)
    d.line([(x + h - 2, y + h), (x + h - 10, y + h)], fill=color, width=4)
    d.text((x, y + h + 10), label, font=font(19), fill=color, anchor="mt")


def switch(a, b, color, label, above=True):
    """push button on the vertical segment a-b (a above b); label above or below"""
    (x, y0), (_, y1) = a, b
    my = (y0 + y1) / 2
    d.rectangle((x - 30, my - 26, x + 30, my + 26), fill="white")
    for yy in (my - 18, my + 18):
        d.ellipse((x - 7, yy - 7, x + 7, yy + 7), outline=color, width=4)
    d.line([(x - 24, my - 26), (x - 24, my + 26)], fill=color, width=5)
    d.line([(x - 24, my), (x - 44, my)], fill=color, width=5)
    tag((x, y0 - 34) if above else (x, y1 + 34), label, color, "mm", sz=21)


def to_hole(start, xc, col, row, color, w=7, via=None, enter=None):
    """start -> (via) -> channel xc -> vertical -> into the hole from the right.
    enter: y at which to run the last horizontal (between two rows), then straight into the hole."""
    hx, hy = hole(col, row)
    ya = enter if enter is not None else hy
    last = (via or [start])[-1]
    wire([start] + (via or []) + [(xc, last[1]), (xc, ya), (hx, ya), (hx, hy)], color, w)
    ring((hx, hy), color)
    return (hx, hy)


# ---------------------------------------------------------------- zones + title
d.rounded_rectangle((BX - 10, 180, CX - 60, BY + 40), 16, outline="#9aa5b1", width=3)
note((BX + 10, 205), "HANDLEBAR (via the steering shaft)", 22, "#5c6b7a")
d.text((30, 45), "v4 photo wiring: INA228 · ESP32 board · controller · buttons", font=font(40, True), fill="black",
       anchor="lm")

# ---------------------------------------------------------------- INA228 -> left header
tips = {k: ina_pt(x, 800) for k, x in {"GND": 197, "ALE": 262, "SCL": 325, "SDA": 388, "VCC": 450}.items()}
v33_l = hole("LO", 10)
for k, xc, col, row, c, enter in (("VCC", 800, "LO", 10, PK, None), ("SDA", 780, "LO", 3, CY_, None),
                                  ("SCL", 755, "LI", 2, CY_, hole("LI", 2)[1] - PITCH / 2),
                                  ("GND", 730, "LI", 1, BLK, hole("LI", 1)[1] - PITCH / 2)):
    hx, hy = hole(col, row)
    ya = enter if enter is not None else hy
    wire([tips[k], (xc, tips[k][1]), (xc, ya), (hx, ya), (hx, hy)], c)
    ring((hx, hy), c)
tag((v33_l[0] - 30, v33_l[1] - 40), "3V3", PK, "rm", sz=24)
tag((hole("LO", 3)[0] - 30, hole("LO", 3)[1] - 34), "GPIO21 SDA", CY_, "rm", sz=24)
tag((hole("LI", 2)[0] + 34, hole("LI", 2)[1] + 4), "GPIO22 SCL", CY_, "lm", sz=24)
tag((hole("LI", 1)[0] + 34, hole("LI", 1)[1] + 30), "GND", BLK, "lm", sz=24)

# shunt side: VIN+ pad, VIN- pad, VBUS screw
vinp, vinm, vbus = ina_pt(115, 320), ina_pt(465, 320), ina_pt(360, 128)
wire([vinp, (IX + 35, vinp[1]), (IX + 35, vbus[1]), vbus], RD, w=4)
wire([vinp, (vinp[0], IY + ina.height + 120)], RD, w=11)
for p in (vinp, vinm):
    ring(p, RD, 24)
ring(vbus, RD, 20)
tag((IX + 10, IY + ina.height + 40), "VBUS wire", RD, "lm", sz=24)
tag((vinp[0] + 20, IY + ina.height + 145), "from pack + (XT60)", RD, "mm", sz=24)

# ---------------------------------------------------------------- power to the controller
xt60 = ctl_pt(860, 255)
y_top = 110
wire([vinm, (vinm[0], y_top), (xt60[0] - 230, y_top), (xt60[0] - 230, xt60[1]), (xt60[0] - 34, xt60[1])], RD, w=11)
ring(xt60, RD, 34)
tag((vinm[0] + 30, y_top + 38), "+ out of the shunt (VIN−) → Y-cable → controller XT60 +  (and isolated DC-DC in)",
    RD, "lm", sz=24)
tag((xt60[0] - 195, xt60[1] - 105), "XT60 −: straight from the pack", BLK, "lm", sz=21)

# ---------------------------------------------------------------- controller connectors
com = ctl_pt(298, 793)       # battery serial (3 of 4 pins used)
hall = ctl_pt(402, 790)
dash = ctl_pt(474, 800)      # dashboard serial
rear = ctl_pt(400, 950)
ring(com, PU, 46)
ring(dash, DGRN, 48)

# battery COM: GND -> GND (right header top), controller TX -> 1k -> GPIO26, GPIO27 -> 1k -> controller RX
c_gnd, c_tx, c_rx = (com[0] - 46, com[1] - 24), (com[0] - 46, com[1]), (com[0] - 46, com[1] + 24)
XG, XT, XR = 2330, 2380, 2430
to_hole(c_gnd, XG, "RO", 10, BLK)
to_hole(c_tx, XT, "RI", 6, PU, enter=hole("RI", 6)[1] - PITCH / 2)
to_hole(c_rx, XR, "RO", 6, PU)
resistor((XT, c_tx[1]), (XT, hole("RI", 6)[1] - PITCH / 2), PU, "1k", side="l")
resistor((XR, c_rx[1]), (XR, hole("RO", 6)[1]), PU, "1k", side="r")

# dashboard taps: per wire Schottky (ring to the bus wire) -> junction (8.2k to 3V3) -> 1k -> GPIO
v33_r = hole("RO", 1)
Y_Y, Y_G = CY + ctrl.height + 40, CY + ctrl.height + 250     # yellow, green
Y_R = (Y_Y + Y_G) / 2                                        # 3V3 rail between them
XCG, XCY = 2480, 2530
# 5-pin connector, top to bottom: blue, red, yellow (middle), green, black GND
d_y, d_g = ctl_pt(474, 803), ctl_pt(474, 828)
JX_Y, JX_G = 3000, 2950
g35_enter = hole("RI", 4)[1] - PITCH / 2
x_y, x_g = dash[0] + 105, dash[0] + 70
to_hole(d_y, XCY, "RI", 4, DYEL, via=[(x_y, d_y[1]), (x_y, Y_Y)], enter=g35_enter)
wire([d_g, (x_g, d_g[1])], DGRN)
hop_v(x_g, d_g[1], Y_G, DGRN, [Y_Y])                      # green jumps over the yellow channel
to_hole((x_g, Y_G), XCG, "RO", 3, DGRN)
for (px, py), c in ((ctl_pt(474, 755), BL), (ctl_pt(474, 779), RD), (d_y, DYEL), (d_g, DGRN), (ctl_pt(474, 855), BLK)):
    d.ellipse((px - 7, py - 7, px + 7, py + 7), fill=c, outline="white", width=2)
# 3V3 from the right header's bottom hole along the rail, hopping over the green channel
wire([v33_r, (v33_r[0], Y_R)], PK)
hop_h(v33_r[0], JX_Y, Y_R, PK, [XCG])
ring(v33_r, PK)
wire([(JX_Y, Y_Y), (JX_Y, Y_R)], PK, w=5)
wire([(JX_G, Y_G), (JX_G, Y_R)], PK, w=5)
resistor((JX_Y, Y_Y), (JX_Y, Y_R), PK, "8.2k", side="l")
resistor((JX_G, Y_R), (JX_G, Y_G), PK, "8.2k", side="l")
for p, c in (((JX_Y, Y_Y), DYEL), ((JX_G, Y_G), DGRN), ((JX_G, Y_R), PK)):
    jdot(p, c)
diode((3090, Y_Y), DYEL, "1N5817")
diode((3090, Y_G), DGRN, "1N5817")
resistor((XCY, Y_Y), (XCY, g35_enter), DYEL, "1k", side="r")
resistor((XCG, Y_G), (XCG, hole("RO", 3)[1]), DGRN, "1k", side="l")
tag((2720, Y_R - 30), "3.3 V for the pull-ups", PK, "mm", sz=20)

# labels at the controller
tag((com[0] - 40, com[1] - 140), "battery serial: GND, T2 = TX, R2 = RX", PU, "rm", sz=22)
d.line([(com[0] - 40, com[1] - 140), (com[0] - 10, com[1] - 48)], fill=PU, width=3)
tag((dash[0] + 150, dash[1] - 210), "dashboard serial (top→bottom: blue, red, yellow, green, black GND): tap green + yellow only", DGRN, "mm", sz=22)
d.line([(dash[0] + 40, dash[1] - 190), (dash[0] + 10, dash[1] - 48)], fill=DGRN, width=3)
for p, s_, y in ((hall, "motor hall", ctl_pt(0, 905)[1]), (rear, "rear light", ctl_pt(0, 1010)[1])):
    x = ctl_pt(130, 0)[0]
    d.line([(x, y), (p[0], p[1])], fill=GR, width=3)
    tag((x, y), s_, GR, "rm", sz=20)
tag(ctl_pt(150, 330), "motor phases → hub motor", BLK, "mm", sz=22)

# ---------------------------------------------------------------- buttons (handlebar)
# button -> 1k -> junction (10k to 3V3, 100n to GND) -> GPIO33 (left) / GPIO25 (right)
# GPIO32 is not used: its pad is dead on this board
g32, g33, g25 = hole("RO", 4), hole("RI", 5), hole("RO", 5)
LX32, LX33 = hole("RI", 1)[0] - 52, hole("RI", 1)[0] - 34      # lanes left of the right header
Y33, Y_GN, Y32 = 330, 430, 530                                   # right button, GND rail, left button
Y_V1, Y_V2 = 250, 610                                            # 3V3 rails
SWX = 1540                                                       # buttons (right of the 3V3 riser)
J33, J32 = 1880, 1840                                            # junctions
gnd_p4 = bpt(P4X["GND2"], ROWY[10])
# GPIO25 (outer, right button): leave upwards between rows 5/6, pass the inner column, up the inner lane
y_ex = g25[1] - PITCH / 2
wire([g25, (g25[0], y_ex), (LX33, y_ex), (LX33, Y33), (SWX, Y33)], OR)
# GPIO33 (inner, left button): straight out to the left, up the outer lane
wire([g33, (LX32, g33[1]), (LX32, Y32), (SWX, Y32)], BL)
ring(g25, OR)
ring(g33, BL)
# dead GPIO32 pad
gx, gy = g32
for dx in (-1, 1):
    d.line([(gx - 13, gy - 13 * dx), (gx + 13, gy + 13 * dx)], fill="white", width=9)
    d.line([(gx - 13, gy - 13 * dx), (gx + 13, gy + 13 * dx)], fill=RD, width=5)
resistor((J33 - 40, Y33), (SWX + 120, Y33), OR, "1k")
resistor((J32 - 40, Y32), (SWX + 120, Y32), BL, "1k", side="b")
# 3V3 from the left header top hole: up, branch to the lower rail, on up to the upper rail
X_V = v33_l[0]
wire([v33_l, (X_V, Y_V1), (J33, Y_V1)], PK)
wire([(X_V, Y_V2), (J32, Y_V2)], PK)
jdot((X_V, Y_V2), PK)
# GND from P4 up to the GND rail between the two button wires (hop over the GPIO32 wire)
hop_v(gnd_p4[0], gnd_p4[1], Y_GN, BLK, [Y32, Y_V2])
wire([(SWX, Y_GN), (J33, Y_GN)], BLK)
jdot((gnd_p4[0], Y_GN), BLK)
ring(gnd_p4, BLK)
# pull-ups and capacitors
wire([(J33, Y33), (J33, Y_V1)], PK, w=5)
wire([(J33, Y33), (J33, Y_GN)], BLK, w=5)
wire([(J32, Y32), (J32, Y_V2)], PK, w=5)
wire([(J32, Y32), (J32, Y_GN)], BLK, w=5)
resistor((J33, Y_V1), (J33, Y33), PK, "10k")
capacitor((J33, Y33), (J33, Y_GN), BLK, "100n")
resistor((J32, Y32), (J32, Y_V2), PK, "10k")
capacitor((J32, Y_GN), (J32, Y32), BLK, "100n")
for p, c in (((J33, Y33), OR), ((J32, Y32), BL), ((J33, Y_GN), BLK), ((J32, Y_GN), BLK)):
    jdot(p, c)
# the buttons: wire -> switch -> GND rail
wire([(SWX, Y33), (SWX, Y_GN), (SWX, Y32)], BLK, w=5)
switch((SWX, Y33), (SWX, Y_GN), OR, "right button")
switch((SWX, Y_GN), (SWX, Y32), BL, "left button", above=False)
jdot((SWX, Y_GN), BLK)
# labels at the right header
lx = LX32 - 30
tag((lx, g25[1] - 24), "GPIO25 right button", OR, "rm", sz=21)
tag((lx, g33[1] + 14), "GPIO33 left button", BL, "rm", sz=21)
tag((lx, g32[1] + 18), "GPIO32 dead pad, not used", RD, "rm", sz=21)
tag((lx, hole("RI", 6)[1] - 4), "GPIO26 ← TX · GPIO27 → RX", PU, "rm", sz=21)
tag((lx, hole("RI", 3)[1] + 8), "GPIO35 ← yellow · GPIO34 ← green", DGRN, "rm", sz=21)
tag((hole("RO", 10)[0] + 40, hole("RO", 10)[1] - 34), "GND", BLK, "lm", sz=21)
tag((v33_r[0] + 30, v33_r[1] + 34), "3V3", PK, "lm", sz=21)
tag((gnd_p4[0] - 26, gnd_p4[1] + 36), "P4 GND", BLK, "rm", sz=21)
tag((J33 + 60, Y_V1), "3.3 V from the left header", PK, "lm", sz=20)

# ---------------------------------------------------------------- notes
y0 = H - 120
note((BX, y0), "Dashboard taps: Schottky 1N5817 with the ring (cathode) toward the bus wire, 8.2 kΩ pull-up to 3V3, "
               "1 kΩ into the GPIO. Battery COM: 1 kΩ in series in TX and RX. Buttons switch to GND.", 22)
note((BX, y0 + 34), "Header holes from the silkscreen on the back of the board (2- and 4-channel version share the pinout). "
                    "Wires that cross with a hop are not connected.", 22)
note((BX, y0 + 68), "Controller connectors as labelled in bg.md. Find TX with a meter: ~3.2 V with the scooter on, 0 V off. "
                    "Board power (isolated 12 V) not shown.", 22)

canvas.save(OUT, quality=90) if OUT.suffix.lower() in (".jpg", ".jpeg") else canvas.save(OUT)
print(OUT, canvas.size)
