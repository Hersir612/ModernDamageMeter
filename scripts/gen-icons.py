#!/usr/bin/env python3
"""Build the window icons: art/icons/*.png -> Widgets/Textures/Icons/ + the "uiicons" group.

Two sources, one look (Details' title-bar icons: a flat white glyph with a dark outline):
  art/icons/details/*.png  cells of Details! Damage Meter's images/toolbar_icons_2.tga
                           (GPLv3, like this port) — the segment / mode / report / reset
                           glyphs and the red close button, used as they are
  drawn below              what Details has no cell for here: lock, unlock, the resize
                           corner, settings, arrows, swap, plus, minus, check — and the display icons of
                           the mode menu (damage, DPS, ... deaths). Details' own display icons
                           (images/atributos_icones_*.tga) are redrawn game spell icons, so they
                           are NOT taken: these are plain glyphs in the same outlined look,
                           tinted by family (damage warm, healing green, shields blue).
  art/icons/ace/*.png      the checkbox of LibAce-Allods (its Tetra theme, drawn by that
                           library's scripts/gen-skin.py: AceSkinCheckBox / AceSkinCheckMark,
                           16x16) — the box and the tick of the options window's toggles,
                           scaled to the cell size here.

Every icon is 32x32 (Details' cell size) and is shown at 16x16. Writes, per icon,
  art/icons/<Name>.png (the drawn ones), Widgets/Textures/Icons/<Name>.(UITexture).xdb + .bin
  and .(UISingleTexture).xdb, and the related-textures list Widgets/Textures/Icons.xdb whose
  items are named "<Name>Icon" (resolved by MDM.UiIcon through the "uiicons" group).

Usage:  AOUIEDITOR=/path/to/aouieditor scripts/gen-icons.py     (needs Pillow)
"""
import math
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
ART = ROOT / "art" / "icons"
OUT = ROOT / "Widgets" / "Textures" / "Icons"
GROUP = ROOT / "Widgets" / "Textures" / "Icons.xdb"
SIZE = 32
SS = 8  # supersampling factor
FILL = (232, 232, 232, 255)   # the glyph white of Details' cells
EDGE = (16, 16, 16, 255)      # ...and their outline
OUTLINE = 2                   # outline width in texture pixels


class Glyph:
    """A one-colour shape built at SS x resolution; `erase` cuts holes."""

    def __init__(self):
        self.mask = Image.new("L", (SIZE * SS, SIZE * SS), 0)
        self.d = ImageDraw.Draw(self.mask)

    @staticmethod
    def _s(points):
        return [(x * SS, y * SS) for x, y in points]

    def line(self, points, width, ink=255):
        self.d.line(self._s(points), fill=ink, width=round(width * SS), joint="curve")
        r = width * SS / 2
        for x, y in self._s(points):  # round caps
            self.d.ellipse((x - r, y - r, x + r, y + r), fill=ink)

    def poly(self, points, ink=255):
        self.d.polygon(self._s(points), fill=ink)

    def rect(self, box, radius=0, ink=255):
        x0, y0, x1, y1 = box
        self.d.rounded_rectangle((x0 * SS, y0 * SS, x1 * SS, y1 * SS), radius=radius * SS, fill=ink)

    def arc(self, box, start, end, width):
        x0, y0, x1, y1 = box
        self.d.arc((x0 * SS, y0 * SS, x1 * SS, y1 * SS), start, end, fill=255, width=round(width * SS))

    def dot(self, x, y, radius, ink=255):
        self.d.ellipse(((x - radius) * SS, (y - radius) * SS, (x + radius) * SS, (y + radius) * SS), fill=ink)

    def ring(self, x, y, radius, width):
        self.d.ellipse(((x - radius) * SS, (y - radius) * SS, (x + radius) * SS, (y + radius) * SS),
                       outline=255, width=round(width * SS))

    def render(self, fill=FILL):
        """The glyph in `fill` over its own dark outline (the shape grown by OUTLINE pixels)."""
        grown = self.mask.filter(ImageFilter.MaxFilter(2 * OUTLINE * SS + 1))
        small = (SIZE, SIZE)
        img = Image.new("RGBA", small, (0, 0, 0, 0))
        img.paste(Image.new("RGBA", small, EDGE), (0, 0), grown.resize(small, Image.LANCZOS))
        img.paste(Image.new("RGBA", small, fill), (0, 0), self.mask.resize(small, Image.LANCZOS))
        return img


def lock(closed):
    g = Glyph()
    if closed:
        g.arc((10, 5, 22, 21), 180, 360, 3.2)
        g.line([(11.6, 13), (11.6, 16)], 3.2)
        g.line([(20.4, 13), (20.4, 16)], 3.2)
    else:  # the shackle swung open: it keeps its left leg in the body and lifts the right one
        g.arc((10, 2, 22, 18), 180, 360, 3.2)
        g.line([(11.6, 10), (11.6, 16)], 3.2)
    g.rect((7, 15, 25, 27), radius=2.5)
    g.dot(16, 20.5, 1.9, ink=0)
    g.line([(16, 21), (16, 24)], 1.6, ink=0)
    return g.render()


def grip():
    g = Glyph()
    for k in (9, 17, 25):
        g.line([(27, 28 - k), (28 - k, 27)], 2.4)
    return g.render()


def settings():
    g = Glyph()
    points = []
    for angle in range(0, 360, 60):
        for offset, radius in ((-30, 8.5), (-18, 8.5), (-12, 12.5), (12, 12.5), (18, 8.5)):
            rad = math.radians(angle + offset)
            points.append((16 + radius * math.cos(rad), 16 + radius * math.sin(rad)))
    g.poly(points)
    g.dot(16, 16, 5.2, ink=0)
    return g.render()


def arrow(direction):
    g = Glyph()
    g.poly({"left": [(21, 7), (21, 25), (9, 16)], "right": [(11, 7), (11, 25), (23, 16)]}[direction])
    return g.render()


def swap():
    g = Glyph()
    g.line([(7, 11), (22, 11)], 2.6)
    g.poly([(20, 6), (20, 16), (27, 11)])
    g.line([(25, 21), (10, 21)], 2.6)
    g.poly([(12, 16), (12, 26), (5, 21)])
    return g.render()


def plus():
    g = Glyph()
    g.line([(8, 16), (24, 16)], 4)
    g.line([(16, 8), (16, 24)], 4)
    return g.render()


def minus():
    g = Glyph()
    g.line([(8, 16), (24, 16)], 4)
    return g.render()


def check():
    g = Glyph()
    g.line([(7, 17), (13, 23), (25, 9)], 3.6)
    return g.render()


# ---- display icons of the mode menu -------------------------------------------------
WARM = (246, 150, 118, 255)    # damage family
GREEN = (128, 226, 140, 255)   # healing family
BLUE = (140, 190, 246, 255)    # shields
SHIELD = [(16, 4), (26, 8), (26, 15), (23, 22), (16, 28), (9, 22), (6, 15), (6, 8)]


def _sword(g, tip, hilt, width=3.2):
    """A sword from the hilt end to the tip, with a cross-guard a third of the way up."""
    (tx, ty), (hx, hy) = tip, hilt
    dx, dy = tx - hx, ty - hy
    gx, gy = hx + dx * 0.28, hy + dy * 0.28          # where the guard crosses the blade
    nx, ny = -dy, dx
    n = (nx * nx + ny * ny) ** 0.5
    nx, ny = nx / n * 5.2, ny / n * 5.2
    g.line([(gx, gy), (tx, ty)], width)
    g.line([(hx, hy), (gx, gy)], width - 1.0)
    g.line([(gx - nx, gy - ny), (gx + nx, gy + ny)], width - 0.6)
    g.dot(hx, hy, 1.9)


def damage():
    g = Glyph()
    _sword(g, (25, 6), (7, 25))
    return g.render(WARM)


def friendly_fire():
    g = Glyph()
    _sword(g, (26, 6), (7, 25), 2.6)
    _sword(g, (6, 6), (25, 25), 2.6)
    return g.render(WARM)


def per_second(fill):
    """A stopwatch: the 'per second' displays (DPS, HPS), tinted by family."""
    g = Glyph()
    g.ring(16, 18, 10, 2.8)
    g.rect((13.5, 3, 18.5, 7), radius=1)
    g.line([(16, 18), (16, 11.5)], 2.2)
    g.line([(16, 18), (20.5, 20.5)], 2.2)
    return g.render(fill)


def damage_taken():
    g = Glyph()
    g.poly(SHIELD)
    g.line([(10, 23), (22, 9)], 2.6, ink=0)           # the blow that got through
    return g.render(WARM)


def absorb():
    g = Glyph()
    g.poly(SHIELD)
    g.poly([(16 + (x - 16) * 0.58, 15.5 + (y - 15.5) * 0.58) for x, y in SHIELD], ink=0)
    g.dot(16, 15.5, 2.4)
    return g.render(BLUE)


def heal():
    g = Glyph()
    g.rect((12, 5, 20, 27), radius=1.5)
    g.rect((5, 12, 27, 20), radius=1.5)
    return g.render(GREEN)


def overheal():
    g = Glyph()                                       # a smaller cross and what spills over it
    g.rect((8.5, 11, 14.5, 27), radius=1.2)
    g.rect((3.5, 16, 19.5, 22), radius=1.2)
    g.line([(25, 24), (25, 10)], 2.8)
    g.poly([(20, 12), (30, 12), (25, 4.5)])
    return g.render(GREEN)


def heal_taken():
    g = Glyph()
    g.dot(11.3, 12, 5.6)
    g.dot(20.7, 12, 5.6)
    g.poly([(6.2, 14.6), (25.8, 14.6), (16, 27)])
    return g.render(GREEN)


def deaths():
    g = Glyph()
    g.d.ellipse((7 * SS, 4 * SS, 25 * SS, 21 * SS), fill=255)
    g.rect((11, 17, 21, 26), radius=2)
    g.dot(12.3, 13.2, 2.7, ink=0)
    g.dot(19.7, 13.2, 2.7, ink=0)
    g.poly([(16, 15.5), (14.6, 18.6), (17.4, 18.6)], ink=0)
    for x in (14.2, 17.8):
        g.line([(x, 22.5), (x, 26)], 1.0, ink=0)
    return g.render()


DRAWN = {
    "ModeDamage": damage, "ModeDps": lambda: per_second(WARM), "ModeTaken": damage_taken,
    "ModeFriendlyFire": friendly_fire, "ModeAbsorb": absorb, "ModeHeal": heal,
    "ModeHps": lambda: per_second(GREEN), "ModeOverheal": overheal, "ModeHealTaken": heal_taken,
    "ModeDeaths": deaths,
    "Lock": lambda: lock(True), "Unlock": lambda: lock(False), "Grip": grip,
    "Settings": settings,
    "ArrowLeft": lambda: arrow("left"), "ArrowRight": lambda: arrow("right"),
    "Swap": swap, "Plus": plus, "Minus": minus, "Check": check,
}
FROM_DETAILS = ["Segment", "Mode", "Report", "Reset", "Close"]
FROM_ACE = ["CheckBox", "CheckMark"]   # art/icons/ace/<Name>.png, 16x16, scaled up to the cell

HEADER = '<?xml version="1.0" encoding="UTF-8" ?>\n'
NOTE = "<!-- Generated by scripts/gen-icons.py — edit there, not this file. -->\n"


def main():
    tool = os.environ.get("AOUIEDITOR") or shutil.which("aouieditor")
    if not tool:
        sys.exit("gen-icons: set AOUIEDITOR to the aouieditor binary (or put it on PATH)")
    if OUT.exists():
        shutil.rmtree(OUT)
    OUT.mkdir(parents=True)
    sources = {}
    for name, fn in DRAWN.items():
        png = ART / f"{name}.png"
        fn().save(png)
        sources[name] = png
    for name in FROM_DETAILS:
        sources[name] = ART / "details" / f"{name}.png"
    for name in FROM_ACE:
        png = ART / f"{name}.png"
        Image.open(ART / "ace" / f"{name}.png").convert("RGBA").resize((SIZE, SIZE), Image.LANCZOS).save(png)
        sources[name] = png
    env = dict(os.environ, QT_QPA_PLATFORM="offscreen")
    items = []
    for name in sorted(sources):
        tex = OUT / f"{name}.(UITexture).xdb"
        subprocess.run([tool, "--convert-texture", str(sources[name]), str(tex), "DXT5"],
                       check=True, env=env, stdout=subprocess.DEVNULL)
        text = re.sub(r"\t<sourceFile(CRC)?[ >].*\n", "", tex.read_text(encoding="utf-8"))
        tex.write_text(text, encoding="utf-8")
        (OUT / f".{tex.name}.aouisrc").unlink(missing_ok=True)
        (OUT / f"{name}.(UISingleTexture).xdb").write_text(
            HEADER + NOTE + "<UISingleTexture>\n"
            f'\t<singleTexture href="{name}.(UITexture).xdb#xpointer(/UITexture)" />\n'
            "\t<permanentCache>0</permanentCache>\n</UISingleTexture>\n", encoding="utf-8")
        items.append(f"\t\t<Item><name>{name}Icon</name>"
                     f'<textureItem href="Icons/{name}.(UISingleTexture).xdb" /></Item>\n')
        print(name)
    GROUP.write_text(
        HEADER + NOTE
        + '<!-- Window icons, the "uiicons" group in AddonDesc: resolved in Init.lua via\n'
        + '     common.GetAddonRelatedTextureGroup("uiicons"):GetTexture("<Name>Icon"). -->\n'
        + "<UIRelatedTextures>\n\t<Items>\n" + "".join(items) + "\t</Items>\n</UIRelatedTextures>\n",
        encoding="utf-8")


if __name__ == "__main__":
    main()
