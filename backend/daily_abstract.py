"""Selection and composition adapter for the supplied cool_model_1 package."""

import base64
from datetime import datetime
from functools import lru_cache
from io import BytesIO
import json
import math
from pathlib import Path
import re
import xml.etree.ElementTree as ET
from zoneinfo import ZoneInfo

from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter, ImageOps, ImageStat

SVG = "http://www.w3.org/2000/svg"
HREF = "{http://www.w3.org/1999/xlink}href"
ET.register_namespace("", SVG)
ET.register_namespace("xlink", "http://www.w3.org/1999/xlink")
KINDS = {"head", "person", "cloth", "shoe", "pet", "plant", "object", "food", "scene"}


class InvalidGeometry(ValueError):
    """Bad coordinates can disqualify a target, never grant admission."""


def _coordinates(values, reason):
    # Some model responses use integer thousandths. Convert the complete box
    # or contour together, never clamp outliers or stretch one point at a time.
    if any(type(x) not in (int, float) or not 0 <= x <= 1000 for x in values):
        raise InvalidGeometry(reason)
    if any(x > 1 for x in values):
        if any(x != int(x) for x in values):
            raise InvalidGeometry(reason)
        return [x / 1000 for x in values]
    return values


def box(value):
    if not isinstance(value, list) or len(value) != 4:
        raise InvalidGeometry("invalid_region")
    value = _coordinates(value, "invalid_region")
    if value[0] >= value[2] or value[1] >= value[3]:
        raise InvalidGeometry("invalid_region")
    return value


def _polygon(points, *, cutout):
    if isinstance(points, dict):
        points = points.get("points")
    if not isinstance(points, list):
        raise InvalidGeometry("invalid_contour")
    if not points and not cutout:
        return []
    if points and type(points[0]) in (int, float):
        if len(points) % 2 or len(points) > 64:
            raise InvalidGeometry("invalid_contour")
        points = [points[i:i + 2] for i in range(0, len(points), 2)]
    if not (12 if cutout else 3) <= len(points) <= 32:
        raise InvalidGeometry("invalid_contour")
    coords = []
    for point in points:
        if isinstance(point, dict):
            point = [point.get("x"), point.get("y")]
        if not isinstance(point, list) or len(point) != 2:
            raise InvalidGeometry("invalid_contour")
        coords.extend(point)
    coords = _coordinates(coords, "invalid_contour")
    pairs = [coords[i:i + 2] for i in range(0, len(coords), 2)]
    if not math.fsum(a[0]*b[1] - b[0]*a[1] for a, b in zip(pairs, pairs[1:] + pairs[:1])):
        raise InvalidGeometry("invalid_contour")
    return pairs


def validate_analysis(fact):
    if (not isinstance(fact, dict) or fact.get("admission") not in ("pass", "exclude", "unknown")
            or not isinstance(fact.get("regions"), list)):
        raise ValueError("analysis_incomplete")
    result = {"admission": fact["admission"], "regions": []}
    for name in ("clarity", "exposure"):
        value = fact.get(name)
        if value is not None and (type(value) not in (int, float) or not 0 <= value <= 4):
            raise ValueError("invalid_quality")
        result[name] = value
    for region in fact["regions"]:
        if (not isinstance(region, dict) or not isinstance(region.get("kind"), str)
                or region["kind"] not in KINDS):
            raise ValueError("invalid_region_kind")
        try:
            clean = {"kind": region["kind"], "box": box(region.get("box"))}
        except InvalidGeometry:
            result["invalid_geometry_count"] = result.get("invalid_geometry_count", 0) + 1
            continue
        for name in ("complete", "front"):
            value = region.get(name)
            if value is not None and type(value) is not bool:
                raise ValueError("invalid_region_evidence")
            clean[name] = value
        value = region.get("fit")
        if value is not None and (type(value) not in (int, float) or not 0 <= value <= 4):
            raise ValueError("invalid_fit")
        clean["fit"] = value
        clean["view"] = region.get("view") if region.get("view") in ("front_top", "side") else "unknown"
        clean["toe_direction"] = region.get("toe_direction") if region.get("toe_direction") in ("up", "down", "left", "right", "forward") else "unknown"
        result["regions"].append(clean)
    return result


def validate_refinement(fact, kind):
    if (not isinstance(fact, dict) or type(fact.get("usable")) is not bool
            or not isinstance(kind, str) or kind not in KINDS or fact.get("kind") != kind):
        raise ValueError("invalid_refinement")
    if not fact["usable"]:
        return {"usable": False, "kind": kind}
    result = {"usable": True, "kind": kind, "box": box(fact.get("box"))}
    result["polygon"] = _polygon(fact.get("polygon"), cutout=kind not in ("cloth", "scene", "food"))
    result["view"] = fact.get("view") if fact.get("view") in ("front_top", "side") else "unknown"
    result["toe_direction"] = fact.get("toe_direction") if fact.get("toe_direction") in ("up", "down", "left", "right", "forward") else "unknown"
    return result


def rank_regions(photos, facts, config):
    choices = {}
    for slot, kinds in config["kinds"].items():
        pool = []
        for photo in photos:
            fact = facts[photo["id"]]
            if fact["admission"] != "pass":
                continue
            for index, region in enumerate(fact["regions"]):
                if region["kind"] not in kinds or slot == "9" and region["complete"] is not True:
                    continue
                l, t, r, b = region["box"]
                pixels = min((r - l) * photo["size"][0], (b - t) * photo["size"][1])
                if pixels < config["minimum_roi_short_side"][slot]:
                    continue
                known = [region.get("fit"), fact["clarity"], fact["exposure"]]
                score = (-kinds.index(region["kind"]), region["complete"] is True,
                         region.get("front") is True if slot == "9" else False,
                         pixels, sum(x for x in known if x is not None))
                pool.append({**region, "photo_id": photo["id"], "region_id": index, "score": score})
        pool.sort(key=lambda row: (row["photo_id"], row["region_id"]))
        pool.sort(key=lambda row: row["score"], reverse=True)
        choices[slot] = pool[:config["max_processing_candidates_per_slot"]]
    # Equal-category / completeness 01 and 02 prefer distinct actual targets.
    if choices["1"] and choices["2"]:
        first = choices["1"][0]
        alternate = next((r for r in choices["2"] if (r["photo_id"], r["region_id"]) !=
                          (first["photo_id"], first["region_id"]) and r["score"][:2] == choices["2"][0]["score"][:2]), None)
        if alternate:
            choices["2"].remove(alternate)
            choices["2"].insert(0, alternate)
    return choices


def crop_image(path, region, padding=0):
    with Image.open(path) as source:
        image = ImageOps.exif_transpose(source).convert("RGB")
    l, t, r, b = region
    dx, dy = (r - l) * padding, (b - t) * padding
    rect = (max(0, math.floor((l - dx) * image.width)), max(0, math.floor((t - dy) * image.height)),
            min(image.width, math.ceil((r + dx) * image.width)), min(image.height, math.ceil((b + dy) * image.height)))
    return image.crop(rect)


def refine_mask(image, refinement, slot):
    if refinement.get("usable") is not True:
        return None
    box(refinement.get("box"))
    points = _polygon(refinement.get("polygon"), cutout=True)
    # Two rounds of corner cutting retain a rounded contour for the head.
    if slot == "9":
        for _ in range(2):
            points = [value for a, b in zip(points, points[1:] + points[:1])
                      for value in ([.75*a[0]+.25*b[0], .75*a[1]+.25*b[1]],
                                    [.25*a[0]+.75*b[0], .25*a[1]+.75*b[1]])]
    mask = Image.new("L", image.size)
    ImageDraw.Draw(mask).polygon([(x * image.width, y * image.height) for x, y in points], fill=255)
    image.putalpha(ImageChops.multiply(image.getchannel("A"), mask))
    bounds = image.getchannel("A").getbbox()
    if bounds is None:
        return None
    if slot == "9":
        alpha = image.crop(bounds).getchannel("A")
        def longest(values):
            longest_run = run = 0
            for value in values:
                run = run + 1 if value > 240 else 0
                longest_run = max(longest_run, run)
            return longest_run
        top = max(longest([alpha.getpixel((x, y)) for x in range(alpha.width)]) for y in range(max(1, math.ceil(alpha.height * .01))))
        sides = max(longest([alpha.getpixel((x, y)) for y in range(alpha.height)])
                    for x in list(range(max(1, math.ceil(alpha.width*.01)))) + list(range(max(0, alpha.width-math.ceil(alpha.width*.01)), alpha.width)))
        if top > alpha.width * .29 or sides > alpha.height * .34:
            return None
    return image


def place(image, slot, geometry, refinement=None):
    image = image.convert("RGBA")
    if slot not in ("4", "5", "7", "10"):
        bounds = image.getchannel("A").getbbox()
        if bounds is None:
            return None
        image = image.crop(bounds)
    if slot == "8":
        refinement = refinement or {}
        view, direction = refinement.get("view"), refinement.get("toe_direction")
        if view not in ("front_top", "side") or direction not in ("up", "down", "left", "right", "forward"):
            return None
        current = {"up": 90, "down": -90, "left": 180, "right": 0, "forward": -90}[direction]
        target = 0 if view == "side" else -90
        image = image.rotate(target - current, expand=True)
    _, _, w, h = geometry["slots"][slot]
    layer = Image.new("RGBA", (round(w), round(h)))
    mean = ImageStat.Stat(image.convert("RGB").convert("L")).mean[0]
    image = ImageEnhance.Brightness(image).enhance(min(1.22, max(.9, 145 / max(1, mean))))
    image = image.filter(ImageFilter.UnsharpMask(radius=1, percent=70, threshold=3))
    if slot in ("4", "5", "7", "10"):
        return ImageOps.fit(image, layer.size, method=Image.Resampling.LANCZOS)
    pad = 22 if slot in geometry["outlines"] else 0
    if slot in ("1", "2"):
        base_h = 138 if slot == "1" else 131
        scale = min(72 / image.width, (base_h - 44) / image.height) * geometry["object_subject_linear_scale"]
    else:
        scale = (max if slot == "3" else min)((w - pad*2) / image.width, (h - pad*2) / image.height)
    image = image.resize((max(1, round(image.width*scale)), max(1, round(image.height*scale))), Image.Resampling.LANCZOS)
    layer.alpha_composite(image, ((layer.width-image.width)//2, (layer.height-image.height)//2))
    if slot in geometry["outlines"]:
        width, blur, color = geometry["outlines"][slot]
        halo = layer.getchannel("A").filter(ImageFilter.MaxFilter(width*2+1)).filter(ImageFilter.GaussianBlur(blur/2))
        under = Image.new("RGBA", layer.size, color)
        under.putalpha(halo)
        under.alpha_composite(layer)
        layer = under
    return layer


def data_url(image):
    stream = BytesIO()
    image.save(stream, format="PNG")
    return "data:image/png;base64," + base64.b64encode(stream.getvalue()).decode()


@lru_cache(maxsize=2)
def _angular_png(style):
    """Rasterize only the fixed, opaque Figma conic fills at output resolution."""
    import numpy as np

    prefix = "background:conic-gradient(from 90deg,"
    suffix = ");height:100%;width:100%;opacity:1"
    if not style.startswith(prefix) or not style.endswith(suffix):
        raise ValueError("unsupported_conic_fill")
    body = style[len(prefix):-len(suffix)]
    stop = r"rgba\((\d{1,3}), (\d{1,3}), (\d{1,3}), 1\) (\d+(?:\.\d+)?)deg"
    if not re.fullmatch(stop + "(?:," + stop + ")+", body):
        raise ValueError("invalid_conic_fill")
    stops = np.array(re.findall(stop, body), dtype=float)
    angles = stops[:, 3]
    if (angles[0] != 0 or angles[-1] != 360 or np.any(np.diff(angles) <= 0)
            or np.any(stops[:, :3] > 255)):
        raise ValueError("invalid_conic_stops")
    # The two square fills are transformed to at most 1024 output pixels.
    # CSS from 90deg starts on the right and increases clockwise (y down).
    axis = np.arange(1024, dtype=np.float32) - 511.5
    theta = np.degrees(np.arctan2(axis[:, None], axis[None, :])) % 360
    rgb = np.empty((1024, 1024, 3), dtype=np.uint8)
    for channel in range(3):
        rgb[:, :, channel] = np.rint(np.interp(theta, angles, stops[:, channel]))
    return data_url(Image.fromarray(rgb))


def _mobile_svg(root):
    # Keep the parent transform and clip path. Never send HTML to the phone.
    for node in list(root.iter("{" + SVG + "}foreignObject")):
        if len(node) != 1 or node[0].tag != "{http://www.w3.org/1999/xhtml}div":
            raise ValueError("unsupported_svg_content")
        fill = _angular_png(node[0].get("style", ""))
        rect = {key: node.attrib[key] for key in ("x", "y", "width", "height")}
        node.clear()
        node.tag = "{" + SVG + "}image"
        node.attrib.update(rect, preserveAspectRatio="none")
        node.set(HREF, fill)
    svg = ET.tostring(root, encoding="unicode")
    if re.search(r"<(?:[\w.-]+:)?(?:foreignobject|script)\b", svg, re.I):
        raise ValueError("unsupported_svg_content")
    return svg


def mobile_composition(path):
    data = path.read_bytes()
    # Older tasks can already be waiting for the phone. Do not rerun selection.
    if re.search(rb"<(?:[\w.-]+:)?(?:foreignobject|script)\b", data, re.I):
        return _mobile_svg(ET.fromstring(data)).encode("utf-8")
    return data


def compose(package, job_dir, processed, generated_at):
    package, job_dir = Path(package), Path(job_dir)
    root = ET.parse(package / "layout.svg").getroot()
    parents = {child: parent for parent in root.iter() for child in parent}
    geometry = json.loads((package / "geometry.json").read_text())
    if processed and "8" not in processed:
        with Image.open(package / "shoe.png") as shoe:
            layer = Image.new("RGBA", (400, 455))
            shoe = ImageOps.contain(shoe.convert("RGBA"), layer.size)
            layer.alpha_composite(shoe, ((400-shoe.width)//2, (455-shoe.height)//2))
            layer.save(job_dir / "slot-8.png")
        processed = {**processed, "8": "slot-8.png"}
    for node in list(root.iter()):
        match = re.fullmatch(r"photo(\d{2})_.+", node.get("id", ""))
        if not match:
            continue
        slot = str(int(match[1]))
        parent = parents[node]
        index = list(parent).index(node)
        parent.remove(node)
        if slot not in processed:
            continue
        x, y, w, h = geometry["slots"][slot]
        with Image.open(job_dir / processed[slot]) as image:
            href = data_url(image)
        parent.insert(index, ET.Element("{"+SVG+"}image", {
            "id": node.get("id"), "x": str(x), "y": str(y), "width": str(w), "height": str(h), HREF: href}))
    date = json.loads((package / "date-art.json").read_text())
    moment = datetime.fromisoformat(generated_at).astimezone(ZoneInfo(date["timezone"]))
    for node in root.iter():
        if node.get("id") == "text_month":
            node.set("d", date["monthPaths"][moment.strftime("%b").upper()])
        if node.get("id") == "text_year":
            # Preserve exact outlined glyphs, centering by actual ink bounds.
            from fontTools.pens.boundsPen import BoundsPen
            from fontTools.svgLib.path import parse_path
            paths, x, previous = [], 0, None
            for digit in str(moment.year):
                x += date["yearPairKerning"].get((previous or "") + digit, 0)
                glyph = date["yearDigitsYUp"][digit]
                paths.append((glyph["path"], x))
                x += glyph["advance"]
                previous = digit
            from fontTools.pens.transformPen import TransformPen
            from fontTools.pens.svgPathPen import SVGPathPen
            bounds = BoundsPen(None)
            for path, offset in paths:
                parse_path(path, TransformPen(bounds, (1, 0, 0, 1, offset, 0)))
            l, b, r, t = bounds.bounds
            bx, by, bw, bh = date["yearBounds"]
            scale = min(bw/(r-l), bh/(t-b))
            tx, ty = bx+(bw-(r-l)*scale)/2-l*scale, by+(bh-(t-b)*scale)/2+t*scale
            pen = SVGPathPen(None)
            for path, offset in paths:
                parse_path(path, TransformPen(pen, (scale, 0, 0, -scale, tx+offset*scale, ty)))
            node.set("d", pen.getCommands())
    root.set("width", "1800")
    root.set("height", "2400")
    return _mobile_svg(root)
