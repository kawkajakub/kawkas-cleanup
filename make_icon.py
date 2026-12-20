"""Icon for Kawka's Cleanup: the Kawka's Rules jackdaw holding a broom, on mint green. 1024 px.

Usage: python make_icon.py .claude-plugin/icon.png
"""
import sys

if len(sys.argv) < 2:
    print(__doc__)
    sys.exit(1)

from PIL import Image, ImageDraw  # after the usage text, which needs no Pillow

OUT = sys.argv[1]
S, F = 4096, 1024
def u(v): return int(v * S / 100)

img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)
d.rounded_rectangle([0, 0, S - 1, S - 1], radius=u(22), fill=(120, 205, 170, 255))

BLACK, GREY, EYE = (30, 30, 34, 255), (128, 132, 142, 255), (236, 240, 245, 255)
WOOD, STRAW, BAND = (150, 98, 52, 255), (244, 196, 78, 255), (196, 70, 60, 255)

def dot(x, y, r, c): d.ellipse([u(x - r), u(y - r), u(x + r), u(y + r)], fill=c)

# broom (behind the bird): handle from upper right to lower left, bristles at the bottom left
d.line([(u(88), u(14)), (u(30), u(80))], fill=WOOD, width=u(3.2))
d.polygon([(u(30), u(74)), (u(38), u(82)), (u(26), u(97)), (u(8), u(90)), (u(14), u(84))], fill=STRAW)
d.line([(u(29), u(76)), (u(37), u(84))], fill=BAND, width=u(3))
for x0, y0, x1, y1 in ((22, 85, 13, 92), (26, 88, 18, 95), (30, 87, 24, 96)):
    d.line([(u(x0), u(y0)), (u(x1), u(y1))], fill=(214, 166, 58, 255), width=u(1))

# jackdaw (same shapes as the Kawka's Rules icon, a little smaller and shifted right)
def px(x): return 8 + x * 0.88
def py(y): return 4 + y * 0.88
def P(x, y): return (u(px(x)), u(py(y)))
def box(x0, y0, x1, y1): return [u(px(x0)), u(py(y0)), u(px(x1)), u(py(y1))]
d.polygon([P(30, 70), P(16, 84), P(26, 86), P(40, 76)], fill=BLACK)            # tail
d.ellipse(box(24, 42, 74, 82), fill=BLACK)                                       # body
d.chord(box(30, 50, 68, 80), 200, 340, fill=(52, 54, 62, 255))                    # wing highlight
d.ellipse(box(46, 20, 80, 54), fill=GREY)                                        # grey nape
d.ellipse(box(52, 20, 82, 50), fill=BLACK)                                       # head
d.polygon([P(79, 31), P(93, 37), P(79, 42)], fill=BLACK)                         # beak
dot(px(70), py(33), 4.2 * 0.88, EYE); dot(px(71), py(33), 1.8 * 0.88, BLACK)     # pale eye
for x in (44, 54):                                                               # legs
    d.line([P(x, 80), P(x, 90)], fill=BLACK, width=u(2))
    d.line([P(x - 3, 90), P(x + 3, 90)], fill=BLACK, width=u(2))
# wing tip over the handle, as if holding it
d.ellipse(box(56, 52, 70, 64), fill=BLACK)

img.resize((F, F), Image.LANCZOS).save(OUT, optimize=True)
print("saved", OUT)
