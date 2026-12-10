"""Four icon proposals for Kawka's Cleanup (the Kawka's Rules jackdaw in cleaning form) plus a comparison sheet.

Usage: python make_proposals.py   (no arguments; writes proposal-1..4.png and preview.png next to this script)
Drawn at 4096 px and scaled down to 1024 px with LANCZOS. Coordinates are in percent of the icon (0-100).
"""
import math
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
CURRENT = HERE.parent / ".claude-plugin" / "icon.png"   # read only, for the comparison
S, F = 4096, 1024
def u(v): return int(round(v * S / 100))

# the jackdaw's colours (same as Kawka's Rules and the current cleanup icon)
BLACK, GREY, EYE, WING = (30, 30, 34, 255), (128, 132, 142, 255), (236, 240, 245, 255), (52, 54, 62, 255)
MINT = (120, 205, 170, 255)
WHITE = (250, 250, 247, 255)
WOOD, STRAW, RED = (150, 98, 52, 255), (244, 196, 78, 255), (214, 72, 64, 255)


def base(bg=MINT):
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([0, 0, S - 1, S - 1], radius=u(22), fill=bg)
    return img, d


def finish(img):
    """Clip everything to the rounded square (so nothing spills over the corners)."""
    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, S - 1, S - 1], radius=u(22), fill=255)
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    out.paste(img, (0, 0), mask)
    return out


def dot(d, x, y, r, c): d.ellipse([u(x - r), u(y - r), u(x + r), u(y + r)], fill=c)


def thick(d, pts, w, c):
    d.line([(u(x), u(y)) for x, y in pts], fill=c, width=u(w), joint="curve")
    for x, y in (pts[0], pts[-1]): dot(d, x, y, w / 2, c)


def sparkle(d, x, y, r, c=WHITE):
    """Four-pointed star."""
    k = r * 0.22
    d.polygon([(u(x), u(y - r)), (u(x + k), u(y - k)), (u(x + r), u(y)), (u(x + k), u(y + k)),
               (u(x), u(y + r)), (u(x - k), u(y + k)), (u(x - r), u(y)), (u(x - k), u(y - k))], fill=c)


def bird(d, ox, oy, s, legs=True):
    """The Kawka's Rules jackdaw (same shapes as option A), scaled by s and moved by (ox, oy)."""
    P = lambda x, y: (u(ox + x * s), u(oy + y * s))
    B = lambda x0, y0, x1, y1: [u(ox + x0 * s), u(oy + y0 * s), u(ox + x1 * s), u(oy + y1 * s)]
    d.polygon([P(30, 70), P(14, 85), P(25, 87), P(40, 76)], fill=BLACK)      # tail
    d.ellipse(B(24, 42, 74, 82), fill=BLACK)                                  # body
    d.chord(B(30, 50, 68, 80), 200, 340, fill=WING)                           # wing highlight
    d.ellipse(B(46, 20, 80, 54), fill=GREY)                                   # grey nape
    d.ellipse(B(52, 20, 82, 50), fill=BLACK)                                  # head
    d.polygon([P(79, 31), P(93, 37), P(79, 42)], fill=BLACK)                  # beak
    dot(d, ox + 70 * s, oy + 33 * s, 4.2 * s, EYE)                            # pale eye
    dot(d, ox + 71 * s, oy + 33 * s, 1.8 * s, BLACK)
    if legs:
        for x in (44, 54):
            d.line([P(x, 80), P(x, 90)], fill=BLACK, width=u(2.2 * s))
            d.line([P(x - 3, 90), P(x + 3, 90)], fill=BLACK, width=u(2.2 * s))


def file_icon(img, cx, cy, w, ang, c=WHITE, line=(150, 170, 180, 255)):
    """A small document with a folded corner, rotated by ang degrees, centred at (cx, cy)."""
    n = 400
    t = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    td = ImageDraw.Draw(t)
    x0, y0, x1, y1, f = 80, 40, 320, 360, 80
    td.polygon([(x0, y0), (x1 - f, y0), (x1, y0 + f), (x1, y1), (x0, y1)], fill=c)
    td.polygon([(x1 - f, y0), (x1 - f, y0 + f), (x1, y0 + f)], fill=line)
    for i, yy in enumerate((150, 210, 270)):
        td.rounded_rectangle([x0 + 40, yy, x1 - 40 - (60 if i == 2 else 0), yy + 22], radius=11, fill=line)
    size = u(w)
    t = t.rotate(ang, resample=Image.BICUBIC, expand=False).resize((size, size), Image.LANCZOS)
    img.alpha_composite(t, (u(cx) - size // 2, u(cy) - size // 2))


def feather(img, x, y, ang, length, width, c):
    """An elongated feather (ellipse) starting at (x, y) and pointing at angle ang (degrees, 0 = right)."""
    n = 600
    t = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    ImageDraw.Draw(t).ellipse([n // 2, n // 2 - n * width / length / 4, n, n // 2 + n * width / length / 4], fill=c)
    t = t.rotate(-ang, resample=Image.BICUBIC)
    size = u(2 * length)
    t = t.resize((size, size), Image.LANCZOS)
    img.alpha_composite(t, (u(x) - size // 2, u(y) - size // 2))


# 1 ------------------------------------------------------------------------------------------------------------
# Pixel art: the band's 12x12 jackdaw sweeps coloured pixels into a dustpan. One grid of 18 x 18 cells.
SPRITE = [
    '....kkk.....',
    '...kkkkk....',
    '..gggkkkk...',
    '..ggkkwkyyy.',
    '..gkkkkkyy..',
    '.kkkkkkk....',
    '.kkkkkkkk...',
    '..kkkkkkk...',
    '...kkkkk....',
    '....k.k.....',
    '....k.k.....',
    '...kk.kk....',
]

def pixel():
    img, d = base(MINT)
    N = 20
    c = 100 / N
    PIX = {'k': BLACK, 'g': GREY, 'w': EYE, 'y': (240, 138, 43, 255),
           'h': WOOD, 'b': RED, 's': STRAW, 'p': (64, 78, 98, 255),
           '1': (231, 76, 60, 255), '2': (52, 120, 230, 255), '3': (255, 214, 64, 255), '4': (166, 92, 220, 255)}
    grid = [['.'] * N for _ in range(N)]
    def put(col, row, ch):
        if 0 <= col < N and 0 <= row < N: grid[row][col] = ch
    for r, row in enumerate(SPRITE):
        for i, ch in enumerate(row):
            if ch != '.': put(i + 1, r + 5, ch)
    # broom: a long handle from the wing down to the right, red band, straw bristles on the floor (row 16)
    for k in range(3): put(10 + k, 11 + k, 'h')
    put(12, 14, 'b'); put(13, 14, 'b')
    for col in (11, 12, 13, 14): put(col, 15, 's')
    for col in (11, 12, 13, 14): put(col, 16, 's')
    # dustpan at the right: floor, back wall and handle
    for col in (16, 17, 18): put(col, 16, 'p')
    for row in (12, 13, 14, 15): put(18, row, 'p')
    put(18, 11, 'p'); put(18, 10, 'p')
    # coloured pixels (junk) jumping ahead of the broom and lying in the pan
    put(17, 15, '1'); put(16, 15, '3'); put(17, 14, '2'); put(16, 12, '4'); put(15, 10, '3'); put(14, 8, '2')
    for r in range(N):
        for i in range(N):
            ch = grid[r][i]
            if ch != '.':
                x0, y0 = i * c, r * c
                d.rectangle([u(x0), u(y0), u(x0 + c) - 1, u(y0 + c) - 1], fill=PIX[ch])
    return finish(img)


# 2 ------------------------------------------------------------------------------------------------------------
# Vacuum cleaner: the jackdaw holds the wand of a coral canister vacuum; files fly into the nozzle.
def vacuum():
    img, d = base((112, 200, 168, 255))
    CORAL, CORAL_D, STEEL, DARK = (236, 104, 86, 255), (196, 76, 64, 255), (196, 204, 212, 255), (60, 64, 74, 255)
    for (x0, y0, x1, y1) in ((70, 34, 80, 24), (64, 28, 70, 20), (76, 40, 86, 32)):     # suction lines
        thick(d, [(x0, y0), (x1, y1)], 1.4, (196, 236, 220, 255))
    file_icon(img, 84, 17, 17, -28)
    file_icon(img, 66, 12, 12, 18)
    file_icon(img, 90, 37, 12, -60)
    d = ImageDraw.Draw(img)
    # canister on the floor, behind the bird
    d.rounded_rectangle([u(4), u(72), u(34), u(93)], radius=u(9), fill=CORAL)
    d.rounded_rectangle([u(8), u(75), u(26), u(80)], radius=u(2.5), fill=(248, 150, 132, 255))
    dot(d, 12, 93, 4, DARK); dot(d, 28, 93, 4, DARK)
    d.arc([u(18), u(52), u(50), u(86)], 180, 300, fill=DARK, width=u(3.2))              # hose
    bird(d, 2, 26, 0.70)
    thick(d, [(46, 66), (66, 44)], 3.6, STEEL)                                          # wand
    # nozzle: a funnel widening towards the files (up-right), coral rim at the mouth
    ux, uy, px_, py_ = 0.707, -0.707, 0.707, 0.707
    def q(t, w): return (u(64 + ux * t + px_ * w), u(46 + uy * t + py_ * w))
    d.polygon([q(0, -3), q(0, 3), q(10, 8), q(10, -8)], fill=DARK)
    d.polygon([q(9, -8.5), q(9, 8.5), q(12, 8.5), q(12, -8.5)], fill=CORAL_D)
    dot(d, 2 + 63 * 0.70, 26 + 58 * 0.70, 5.4, BLACK)                                    # wing tip on the wand
    return finish(img)


# 3 ------------------------------------------------------------------------------------------------------------
# Feather duster: the jackdaw stands on a shiny hard disk and dusts it; sparkles show it is clean.
def duster():
    img, d = base(MINT)
    SILVER, SILVER_D, SHINE = (214, 222, 228, 255), (150, 162, 172, 255), (248, 252, 255, 255)
    LED = (80, 220, 120, 255)
    d.rounded_rectangle([u(10), u(70), u(90), u(92)], radius=u(5), fill=SILVER_D)
    d.rounded_rectangle([u(10), u(68), u(90), u(88)], radius=u(5), fill=SILVER)
    d.polygon([(u(18), u(70)), (u(30), u(70)), (u(22), u(86)), (u(12), u(86))], fill=SHINE)
    d.polygon([(u(34), u(70)), (u(38), u(70)), (u(30), u(86)), (u(26), u(86))], fill=SHINE)
    dot(d, 80, 78, 2.6, LED)
    for x in (56, 62, 68):
        d.rounded_rectangle([u(x), u(76), u(x + 3), u(80)], radius=u(1), fill=SILVER_D)
    thick(d, [(50, 58), (74, 26)], 2.6, WOOD)                                           # duster handle
    FEATH = [(240, 120, 150, 255), (255, 170, 120, 255), (250, 214, 96, 255), (180, 130, 230, 255)]
    for ang, k in ((-150, 3), (-120, 1), (-90, 0), (-60, 2), (-30, 3), (0, 1), (-105, 2), (-75, 1), (-45, 0)):
        feather(img, 75, 25, ang, 17, 7, FEATH[k])
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([u(72), u(24), u(77), u(29)], radius=u(1), fill=RED)
    bird(d, 6, 4, 0.66)
    dot(d, 6 + 62 * 0.66, 4 + 60 * 0.66, 4.6, BLACK)                                     # wing tip on the handle
    for x, y, r in ((20, 30, 7), (52, 60, 3.2), (92, 62, 5), (84, 46, 3)):
        sparkle(d, x, y, r)
    return finish(img)


# 4 ------------------------------------------------------------------------------------------------------------
# Portrait: a big jackdaw head in a red polka-dot headscarf, with a spray bottle.
def portrait():
    img, d = base((132, 212, 180, 255))
    SCARF, SCARF_D, DOT = (214, 64, 62, 255), (176, 46, 50, 255), (252, 236, 226, 255)
    BOTTLE, TRIG = (70, 150, 232, 255), (250, 250, 247, 255)
    d.ellipse([u(6), u(64), u(80), u(124)], fill=BLACK)                                 # shoulders
    d.ellipse([u(4), u(26), u(64), u(86)], fill=GREY)                                   # grey nape
    d.ellipse([u(14), u(22), u(78), u(84)], fill=BLACK)                                 # head
    d.polygon([(u(72), u(46)), (u(97), u(56)), (u(72), u(64))], fill=BLACK)             # beak
    dot(d, 58, 48, 7.2, EYE); dot(d, 60, 48, 3.2, BLACK); dot(d, 58.6, 46.6, 1.0, EYE)  # pale eye
    # headscarf: a cap over the top of the head, knot with two ears at the back
    d.chord([u(10), u(8), u(82), u(70)], 180, 360, fill=SCARF)
    d.rounded_rectangle([u(10), u(36), u(82), u(41)], radius=u(2.5), fill=SCARF_D)       # hem
    d.polygon([(u(16), u(26)), (u(2), u(12)), (u(0), u(24)), (u(12), u(32))], fill=SCARF)
    d.polygon([(u(16), u(30)), (u(0), u(34)), (u(6), u(44)), (u(18), u(34))], fill=SCARF)
    dot(d, 14, 30, 4.4, SCARF_D)
    for x, y in ((30, 20), (46, 16), (62, 20), (38, 29), (54, 28), (70, 30), (24, 31), (6, 20), (7, 37)):
        dot(d, x, y, 2.2, DOT)
    # spray bottle at the bottom right, mist to the right
    d.rounded_rectangle([u(68), u(78), u(88), u(104)], radius=u(4), fill=BOTTLE)
    d.rounded_rectangle([u(72), u(85), u(84), u(95)], radius=u(1.5), fill=(150, 200, 246, 255))
    d.rectangle([u(73), u(73), u(83), u(79)], fill=TRIG)
    d.polygon([(u(72), u(67)), (u(90), u(67)), (u(93), u(72)), (u(72), u(75))], fill=TRIG)
    d.polygon([(u(76), u(73)), (u(80), u(73)), (u(75), u(82)), (u(72), u(81))], fill=TRIG)
    for x, y, r in ((96, 66, 1.6), (97, 72, 1.3), (95, 61, 1.2)):
        dot(d, x, y, r, WHITE)
    return finish(img)


def main():
    icons = []
    for i, mk in enumerate([pixel, vacuum, duster, portrait], 1):
        out = mk().resize((F, F), Image.LANCZOS)
        out.save(HERE / f"proposal-{i}.png", optimize=True)
        icons.append(out)

    # comparison sheet: current icon + the four proposals, each with a row of 128 / 64 / 32 px
    names = ["Obecna (miotła)", "1. Pikselowa kawka", "2. Kawka z odkurzaczem",
             "3. Miotełka na dysku", "4. Kawka w chustce"]
    cur = Image.open(CURRENT).convert("RGBA").resize((F, F), Image.LANCZOS) if CURRENT.exists() else \
        Image.new("RGBA", (F, F), (200, 200, 200, 255))
    allicons = [cur] + icons
    BIG, GAP, COLW = 320, 40, 360
    W = GAP + len(allicons) * (COLW + GAP)
    H = 60 + BIG + 70 + 140 + 40
    prev = Image.new("RGB", (W, H), (255, 255, 255))
    dp = ImageDraw.Draw(prev)
    try:
        font = ImageFont.truetype(r"C:\Windows\Fonts\segoeui.ttf", 30)
        small = ImageFont.truetype(r"C:\Windows\Fonts\segoeui.ttf", 20)
    except OSError:
        font = small = ImageFont.load_default()
    dp.rectangle([0, 60 + BIG + 60, W, H], fill=(236, 238, 240))
    for k, (name, im) in enumerate(zip(names, allicons)):
        x = GAP + k * (COLW + GAP)
        big = im.resize((BIG, BIG), Image.LANCZOS)
        prev.paste(big, (x + (COLW - BIG) // 2, 30), big)
        dp.text((x + COLW // 2, 30 + BIG + 34), name, fill=(30, 30, 30), font=font, anchor="mm")
        sx, sy = x + 10, 60 + BIG + 80
        for sz in (128, 64, 32):
            t = im.resize((sz, sz), Image.LANCZOS)
            prev.paste(t, (sx, sy + (128 - sz)), t)
            dp.text((sx + sz // 2, sy + 128 + 16), f"{sz}", fill=(90, 90, 90), font=small, anchor="mm")
            sx += sz + 26
    prev.save(HERE / "preview.png", optimize=True)
    print("ok", HERE)


if __name__ == "__main__":
    main()
