"""Renders the icon's ray fan, already blurred and faded, for the page background (Backdrop).

A picture instead of a live blur: the live blur slowed every page on the screen check's simulators (the iPhone
Library and Guide test took 126 s instead of 53 s) and would cost the Apple TV HD the same. Run from the repo root:
    python3 art/make_rays.py
It writes Rays.imageset into both asset catalogs. Drawn at 1.5x the Apple TV size (940 x 640 points).
"""
from pathlib import Path
import json
import numpy as np
from PIL import Image, ImageFilter

HERE = Path(__file__).resolve().parent.parent
W, H = 1410, 960                    # 940 x 640 points at 1.5x
BLUR, OPACITY = 39, 0.34            # 26 points of blur at 1.5x; the rays stay faint
# (colour, from, to): angles in degrees from the apex at the left middle, 0 = straight right, positive = downward.
BANDS = [((0x01, 0x50, 0x4D), -28, -18), ((0x31, 0x9E, 0x92), -18, -10), ((0xF4, 0xD3, 0x99), -10, -3),
         ((0xF6, 0x9E, 0x02), -3, 6), ((0xDA, 0x4C, 0x01), 6, 15), ((0x04, 0x16, 0x1C), 15, 26)]

def main():
    y, x = np.mgrid[0:H, 0:W].astype(np.float32)
    angle = np.degrees(np.arctan2(y - H / 2, x + 0.5))
    rgba = np.zeros((H, W, 4), np.float32)
    for colour, a, b in BANDS:
        inside = (angle >= a) & (angle < b)
        rgba[inside, :3] = colour
        rgba[inside, 3] = 255
    img = Image.fromarray(rgba.astype(np.uint8), "RGBA").filter(ImageFilter.GaussianBlur(BLUR))
    out = np.asarray(img).astype(np.float32)
    fade = np.clip(x / (0.3 * W), 0, 1)                          # clear at the apex, full from 30% across
    fade = fade * np.clip((H - y) / (0.25 * H), 0, 1)            # and soft along the bottom edge
    out[..., 3] *= fade * OPACITY
    img = Image.fromarray(out.astype(np.uint8), "RGBA")
    for catalog in ("Resources/Assets.xcassets", "Resources-iOS/Assets.xcassets"):
        folder = HERE / catalog / "Rays.imageset"
        folder.mkdir(parents=True, exist_ok=True)
        img.save(folder / "rays.png", optimize=True)
        (folder / "Contents.json").write_text(json.dumps({
            "images": [{"filename": "rays.png", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
        print("wrote", folder / "rays.png")

if __name__ == "__main__":
    main()
