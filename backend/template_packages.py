from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from PIL import Image, ImageDraw, ImageFont, ImageOps


ROOT = Path(__file__).resolve().parent.parent
ASSET_ROOT = ROOT / "assets" / "templates"
PACKAGE_IDS = ("template_1",)


def is_package(template_id: str) -> bool:
    return template_id in PACKAGE_IDS


def load_package(template_id: str) -> dict[str, Any]:
    if not is_package(template_id):
        raise ValueError(f"Unknown template package: {template_id}")
    path = ASSET_ROOT / template_id / "template.json"
    with path.open("r", encoding="utf-8") as source:
        return json.load(source)


def required_photo_count(template_id: str) -> int:
    package = load_package(template_id)
    return int(package["image_requirement"]["total_images"])


def render(
    template_id: str,
    photo_paths: list[str],
    context: dict[str, str] | None = None,
) -> Image.Image:
    required = required_photo_count(template_id)
    if len(photo_paths) < required:
        raise ValueError(f"{template_id} requires {required} photos, got {len(photo_paths)}")
    return _render_template_1(photo_paths[:required], context or {})


def _open_image(path: str | Path) -> Image.Image:
    with Image.open(path) as source:
        return ImageOps.exif_transpose(source).convert("RGBA")


def _cover(image: Image.Image, width: int, height: int, align_y: str = "center") -> Image.Image:
    centering_y = 0.0 if align_y == "top" else 1.0 if align_y == "bottom" else 0.5
    return ImageOps.fit(
        image,
        (max(1, width), max(1, height)),
        method=Image.Resampling.LANCZOS,
        centering=(0.5, centering_y),
    )


def _rounded(image: Image.Image, radius: int) -> Image.Image:
    if radius <= 0:
        return image
    mask = Image.new("L", image.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, image.width - 1, image.height - 1),
        radius=radius,
        fill=255,
    )
    result = image.copy()
    result.putalpha(mask)
    return result


def _paste_transformed(
    canvas: Image.Image,
    image: Image.Image,
    frame: dict[str, Any],
    *,
    rotation: float = 0.0,
    radius: float = 0.0,
    scale_x: float = 1.0,
    scale_y: float = 1.0,
) -> None:
    width = max(1, round(float(frame.get("width", frame.get("w", 1)))))
    height = max(1, round(float(frame.get("height", frame.get("h", 1)))))
    tile = _cover(image, width, height, str(frame.get("alignY", "center")))
    tile = _rounded(tile, round(radius))
    if scale_x < 0:
        tile = ImageOps.mirror(tile)
    if scale_y < 0:
        tile = ImageOps.flip(tile)
    if rotation:
        tile = tile.rotate(-rotation, expand=True, resample=Image.Resampling.BICUBIC)
    center_x = float(frame.get("x", 0)) + width / 2
    center_y = float(frame.get("y", 0)) + height / 2
    canvas.alpha_composite(tile, (round(center_x - tile.width / 2), round(center_y - tile.height / 2)))


def _font(size: int, path: Path | None = None) -> ImageFont.FreeTypeFont:
    candidates = [
        path,
        Path("/System/Library/Fonts/PingFang.ttc"),
        Path("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"),
    ]
    for candidate in candidates:
        if candidate and candidate.exists():
            try:
                return ImageFont.truetype(str(candidate), size)
            except OSError:
                continue
    return ImageFont.load_default()


def _fitted_font(text: str, width: int, start_size: int, minimum: int, path: Path | None = None) -> ImageFont.FreeTypeFont:
    probe = ImageDraw.Draw(Image.new("RGB", (1, 1)))
    for size in range(start_size, minimum - 1, -2):
        font = _font(size, path)
        bounds = probe.textbbox((0, 0), text, font=font)
        if bounds[2] - bounds[0] <= width:
            return font
    return _font(minimum, path)


def _render_template_1(photo_paths: list[str], context: dict[str, str]) -> Image.Image:
    package = load_package("template_1")
    canvas = _cover(_open_image(ASSET_ROOT / "template_1" / "bg.png"), 2000, 2668)
    for path, slot in zip(photo_paths, package["slots"]):
        _paste_transformed(canvas, _open_image(path), slot["frame"])

    defaults = package.get("default_copy", {})
    values = {
        "sentence_line_1": context.get("line1", defaults.get("line_1", "")),
        "sentence_line_2": context.get("line2", defaults.get("line_2", "")),
        "sentence_line_3": context.get("line3", defaults.get("line_3", "")),
        "theme_or_mood_tag": context.get("tag", defaults.get("tag", "")),
    }
    draw = ImageDraw.Draw(canvas)
    for text_slot in package.get("text_slots", []):
        role = text_slot.get("role")
        frame = text_slot["frame"]
        if role == "user_nickname_signature":
            nickname = context.get("nickname", defaults.get("nickname", "Me"))[:18]
            text = str(text_slot.get("template", "{nickname}Plog")).format(nickname=nickname)
            font_path = ASSET_ROOT / "template_1" / "fonts" / "momo-zhuanji-handwriting-4.0.ttf"
            font = _fitted_font(text, int(frame["width"]), 64, 36, font_path)
            bounds = draw.textbbox((0, 0), text, font=font)
            x = int(frame["x"] + (frame["width"] - (bounds[2] - bounds[0])) / 2)
            draw.text((x, int(frame["y"])), text, font=font, fill=(255, 255, 255, 204))
            continue
        text = values.get(str(role), "")
        if not text:
            continue
        style = text_slot.get("style", {})
        font = _fitted_font(text, int(frame["width"]), int(style.get("font_size", 44)), 28)
        draw.text((int(frame["x"]), int(frame["y"])), text, font=font, fill=style.get("color", "#C4CED1"))
    return canvas.convert("RGB")
