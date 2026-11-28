"""Generate Afterglow's icons and Top Shelf images from one picture.

Run: python3 make_assets.py   (needs Pillow)

Design (art/icon-afterglow-rays.png, Luke's pick on 28 Nov 2026): a cream play button on kraft paper, with rays
in teal, aqua, cream, yellow, orange and dark teal fanning out to the right. The picture comes as a rounded tile on
black; the art inside the tile (clear of its rounded corners and bevelled edge) is used, with plain paper added on
the left so the play button keeps its room. iPhone: that art, square (iOS rounds the corners). Apple TV: a 5:3
band of it through the play button, middle and front layers clear (the picture moves as one when focused). Top
Shelf: an 8:3 band through the play button.
(Before: art/icon-afterglow-tv.png, the cream 1970s TV, 23 Nov 2026.)
"""
from pathlib import Path

from PIL import Image, ImageOps

HERE = Path(__file__).resolve().parent
SRC = Image.open(HERE / "art" / "icon-afterglow-rays.png").convert("RGB")
INNER = (140, 146, 1101, 1107)  # 961 square inside the tile, clear of its corners and bevel (measured)
PLAY_Y = 460  # the play button's middle in INNER (measured: 307..613)
EXTRA = 110  # plain paper added on the left
BRAND = HERE / "Resources" / "Assets.xcassets" / "App Icon & Top Shelf Image.brandassets"
PHONE = HERE / "Resources-iOS" / "Assets.xcassets" / "AppIcon.appiconset"


def canvas() -> Image.Image:
    """The inner art with plain paper (from its own top-left, mirrored to tile) faded in on the left."""
    art = SRC.crop(INNER)
    patch = art.crop((0, 0, EXTRA, 250))  # plain paper, above the play button's shadow
    ext = Image.new("RGB", (EXTRA, art.height))
    y, flip = 0, False
    while y < art.height:
        ext.paste(ImageOps.flip(patch) if flip else patch, (0, y))
        y, flip = y + patch.height, not flip
    out = Image.new("RGB", (art.width + EXTRA, art.height))
    out.paste(ext, (0, 0))
    out.paste(ext, (EXTRA, 0))
    ramp = 90
    mask = Image.new("L", art.size, 255)
    for x in range(ramp):
        mask.paste(round(255 * x / ramp), (x, 0, x + 1, art.height))
    out.paste(art, (EXTRA, 0), mask)
    return out


ART = canvas()


MIN_BAND = 560  # art rows a band keeps at least (the play button is 306 tall): wider frames get paper on the left


def paper(w: int, h: int) -> Image.Image:
    """Plain kraft paper of any size (the art's own top-left, mirrored to tile)."""
    patch = ART.crop((0, 0, 560, 230))  # the plain paper above the play button and left of the rays
    out = Image.new("RGB", (w, h))
    for y in range(0, h, patch.height):
        for x in range(0, w, patch.width):
            p = patch
            if (x // patch.width) % 2:
                p = ImageOps.mirror(p)
            if (y // patch.height) % 2:
                p = ImageOps.flip(p)
            out.paste(p, (x, y))
    return out


def band(w: int, h: int) -> Image.Image:
    """A w:h picture through the play button: the art's full width when that keeps MIN_BAND rows, else MIN_BAND rows
    of it on the right with plain paper filling the left (Top Shelf's wide frames)."""
    bh = max(MIN_BAND, round(ART.width * h / w))
    top = max(0, min(ART.height - bh, PLAY_Y - bh // 2))
    piece = ART.crop((0, top, ART.width, top + bh))
    s = h / bh
    piece = piece.resize((round(ART.width * s), h), Image.LANCZOS)
    if piece.width >= w:
        return piece.crop((0, 0, w, h)) if piece.width > w else piece
    pw = w - piece.width
    small = paper(round(pw / s) + 1, bh).resize((pw, h), Image.LANCZOS)
    out = Image.new("RGB", (w, h))
    out.paste(small, (0, 0))
    ramp = min(round(90 * s), piece.width)
    mask = Image.new("L", piece.size, 255)
    for x in range(ramp):
        mask.paste(round(255 * x / ramp), (x, 0, x + 1, h))
    out.paste(small.crop((pw - ramp, 0, pw, h)) if ramp <= pw else small, (pw, 0))
    out.paste(piece, (pw, 0), mask)
    return out


def clear(w, h):
    return Image.new("RGBA", (w, h), (0, 0, 0, 0))


def main():
    # iPhone: the art square (the left part, where the play button is), 1024, no transparency.
    ART.crop((0, 0, ART.height, ART.height)).resize((1024, 1024), Image.LANCZOS).save(PHONE / "icon-1024.png")
    # Apple TV icon layers: 400x240 @1x/@2x on the home screen, 1280x768 for the App Store.
    for stack, sizes in (("App Icon.imagestack", [(400, 240, ""), (800, 480, "@2x")]),
                         ("App Icon - App Store.imagestack", [(1280, 768, "")])):
        for w, h, suffix in sizes:
            layers = BRAND / stack
            band(w, h).save(layers / "Back.imagestacklayer" / "Content.imageset" / f"back{suffix}.png")
            for name in ("Middle", "Front"):
                clear(w, h).save(layers / f"{name}.imagestacklayer" / "Content.imageset" / f"{name.lower()}{suffix}.png")
    # Top Shelf: an 8:3 band (and the wide 29:9 one).
    for folder, w in (("Top Shelf Image.imageset", 1920), ("Top Shelf Image Wide.imageset", 2320)):
        for scale, suffix in ((1, ""), (2, "@2x")):
            band(w * scale, 720 * scale).save(BRAND / folder / f"topshelf{suffix}.png")
    print("icons and Top Shelf images written")


if __name__ == "__main__":
    main()
