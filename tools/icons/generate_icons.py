"""Generates every app icon from docs/images/logo.svg.

Each size is rendered straight from the SVG by a Chromium-based browser in
headless mode, so small icons stay sharp. No Python packages are needed.

Usage (from the repository root):

    python tools/icons/generate_icons.py --browser "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe"

Any Chromium-based browser works (Edge, Chrome, Chromium).
"""

import argparse
import re
import struct
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LOGO = ROOT / "docs" / "images" / "logo.svg"


def variant(svg: str, name: str) -> str:
    """Returns the logo shaped for one platform's conventions."""
    if name == "tile":  # Rounded square on transparency: Windows, Android legacy, docs.
        return svg
    if name == "round":  # Android legacy round icon.
        return svg.replace('rx="112"', 'rx="256"')
    if name == "square":  # iOS: full bleed and opaque; the system rounds the corners.
        return svg.replace('rx="112"', 'rx="0"')
    if name == "macos":  # macOS: the tile inside the standard 824/1024 grid.
        return svg.replace('viewBox="0 0 512 512"', 'viewBox="-62 -62 636 636"')
    raise ValueError(name)


def render(browser: str, svg: str, size: int, out: Path) -> None:
    html = (
        "<!DOCTYPE html><html><head><style>html,body{margin:0;background:transparent}"
        f"svg{{display:block;width:{size}px;height:{size}px}}</style></head><body>{svg}</body></html>"
    )
    with tempfile.TemporaryDirectory() as temp:
        page = Path(temp) / "icon.html"
        page.write_text(html, encoding="utf-8")
        shot = Path(temp) / "shot.png"
        subprocess.run(
            [
                browser,
                "--headless=new",
                "--disable-gpu",
                "--hide-scrollbars",
                "--force-device-scale-factor=1",
                "--default-background-color=00000000",
                f"--window-size={size},{size}",
                f"--screenshot={shot}",
                page.as_uri(),
            ],
            check=True,
            capture_output=True,
        )
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(shot.read_bytes())
    width, height = struct.unpack(">II", out.read_bytes()[16:24])
    if (width, height) != (size, size):
        raise RuntimeError(f"{out}: rendered {width}x{height}, expected {size}x{size}")


def write_ico(pngs: list[tuple[int, bytes]], out: Path) -> None:
    """Writes an .ico whose entries are PNG images (supported since Windows Vista)."""
    header = struct.pack("<HHH", 0, 1, len(pngs))
    entries = b""
    data = b""
    offset = 6 + 16 * len(pngs)
    for size, png in pngs:
        dimension = 0 if size >= 256 else size  # 0 means 256 in the ICO format.
        entries += struct.pack("<BBBBHHII", dimension, dimension, 0, 0, 1, 32, len(png), offset + len(data))
        data += png
    out.write_bytes(header + entries + data)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--browser", required=True, help="path to a Chromium-based browser")
    args = parser.parse_args()
    svg = LOGO.read_text(encoding="utf-8")
    svg = re.sub(r"<\?xml[^>]*>", "", svg)

    def draw(name: str, size: int, out: Path) -> None:
        render(args.browser, variant(svg, name), size, out)
        print(f"{out.relative_to(ROOT)}  ({size}px)")

    # Android legacy launcher icons (adaptive icons are vector drawables).
    for folder, size in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        res = ROOT / "android" / "app" / "src" / "main" / "res" / f"mipmap-{folder}"
        draw("tile", size, res / "ic_launcher.png")
        draw("round", size, res / "ic_launcher_round.png")

    # Windows .ico with the sizes Explorer and the taskbar use.
    with tempfile.TemporaryDirectory() as temp:
        pngs = []
        for size in (16, 20, 24, 32, 40, 48, 64, 128, 256):
            path = Path(temp) / f"{size}.png"
            render(args.browser, variant(svg, "tile"), size, path)
            pngs.append((size, path.read_bytes()))
        ico = ROOT / "windows" / "runner" / "resources" / "app_icon.ico"
        write_ico(pngs, ico)
        print(f"{ico.relative_to(ROOT)}  ({len(pngs)} sizes)")

    # macOS.
    for size in (16, 32, 64, 128, 256, 512, 1024):
        draw("macos", size, ROOT / "macos" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset" / f"app_icon_{size}.png")

    # iOS: file names follow Contents.json.
    ios = ROOT / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
    for points, scales in {20: (1, 2, 3), 29: (1, 2, 3), 40: (1, 2, 3), 60: (2, 3), 76: (1, 2), 83.5: (2,), 1024: (1,)}.items():
        for scale in scales:
            label = f"{points:g}x{points:g}"
            draw("square", round(points * scale), ios / f"Icon-App-{label}@{scale}x.png")

    # Linux window icon and documentation images.
    draw("tile", 256, ROOT / "linux" / "runner" / "resources" / "app_icon.png")
    draw("tile", 512, ROOT / "docs" / "images" / "icon-512.png")


if __name__ == "__main__":
    main()
