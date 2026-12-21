"""Portable, offline Colorwalk selection/processing engine.

No network, model, credentials, old evidence, or sample-image fallback. The
caller supplies fresh admission and SHA-bound native region evidence. All
numeric defaults are explicit experimental working choices, not final policy.
"""
from __future__ import annotations

import copy
import hashlib
import heapq
import io
import json
import math
from pathlib import Path
import re
import time
import uuid

import numpy as np
from PIL import Image, ImageCms, ImageDraw, ImageEnhance, ImageFont, ImageOps
from exposure import DEFAULT_OPTIONS as EXPOSURE_DEFAULTS, estimate_exposure, apply_exposure


VERSION = "colorwalk-portable-engine-1.0-experimental"
HUES = {"blue": (190.0, 250.0), "yellow": (35.0, 70.0)}
QUALITY_KEYS = ("clarity", "exposure", "color_naturalness", "crop_potential")
DEFAULTS = {
    "experimental": True,
    "exposure_correction": EXPOSURE_DEFAULTS,
    "max_crop_zoom": 1.12,
    "saturation_factor": 1.10,
    "crop_scales": [1.0, 0.95, 0.9],
    "grid_fractions": [0.0, 0.25, 0.5, 0.75, 1.0],
    "saturation_min": 0.25,
    "value_min": 0.15,
    "min_visible_theme_fraction": 0.15,
    "max_upscale": 2.0,
    "min_source_context": 0.22,
    "min_critical_retention": 0.98,
    "min_face_retention": 1.0,
    "min_attention_retention": 0.95,
    "critical_box_padding": 0.04,
    "analysis_long_edge": 512,
    "score_sample_size": 64,
    "allow_reuse": True,
    "reuse_max_occurrences": 2,
    "reuse_overlap_max": 0.30,
    "reuse_min_visible_texture_std": 8.0,
    "reuse_min_visible_patch_difference": 8.0,
    "allow_reflow": True,
    "input_has_pending": False,
    "font_path": None,
    "run_id": None,
    "profile": None,
    "fallback_parameters_status": "experimental_not_individually_confirmed",
    "admission_backend": "caller_supplied",
    "hue_ranges": {"blue": [190.0, 250.0], "yellow": [35.0, 70.0]},
}


class EngineError(ValueError):
    def __init__(self, category, detail=None):
        self.category, self.detail = category, detail
        super().__init__(category)


def _sha(data):
    return hashlib.sha256(data).hexdigest()


def _write(path, document):
    path = Path(path)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(json.dumps(document, ensure_ascii=False, indent=2,
                                    allow_nan=False) + "\n", encoding="utf-8")
    temporary.replace(path)


def _options(options):
    result = copy.deepcopy(DEFAULTS)
    if options:
        options = dict(options)
        for alias, canonical in (("reuse_max_overlap", "reuse_overlap_max"),
                                 ("face_visibility_min", "min_face_retention"),
                                 ("subject_visibility_min", "min_critical_retention")):
            if alias in options:
                if canonical in options and options[canonical] != options[alias]:
                    raise EngineError("conflicting_engine_options", alias)
                options[canonical] = options.pop(alias)
        unknown = set(options) - set(result)
        if unknown:
            raise EngineError("unknown_engine_options", sorted(unknown))
        result.update(options)
    if result["experimental"] is not True:
        raise EngineError("experimental_defaults_must_be_explicit")
    for name in ("min_source_context", "min_critical_retention", "min_face_retention", "min_attention_retention",
                 "min_visible_theme_fraction", "saturation_min", "value_min", "reuse_overlap_max"):
        if type(result[name]) not in (int, float) or not math.isfinite(result[name]) or not 0 <= result[name] <= 1:
            raise EngineError("invalid_engine_option", name)
    if not 1 <= result["max_crop_zoom"] <= 1.12 or not 1 <= result["max_upscale"] <= 4:
        raise EngineError("invalid_zoom_limit")
    if not 1 <= result["saturation_factor"] <= 1.2:
        raise EngineError("invalid_saturation_factor")
    for name in ("allow_reuse", "allow_reflow", "input_has_pending"):
        if type(result[name]) is not bool:
            raise EngineError("invalid_engine_option", name)
    if type(result["reuse_max_occurrences"]) is not int or not 1 <= result["reuse_max_occurrences"] <= 2:
        raise EngineError("invalid_reuse_limit")
    for name, low, high in (("analysis_long_edge", 128, 1600), ("score_sample_size", 24, 128)):
        if type(result[name]) is not int or not low <= result[name] <= high:
            raise EngineError("invalid_engine_option", name)
    if (not result["crop_scales"] or any(type(s) not in (int, float) or
            not math.isfinite(s) or s <= 0 or s > 1 for s in result["crop_scales"])):
        raise EngineError("invalid_crop_scales")
    if (not result["grid_fractions"] or any(type(s) not in (int, float) or
            not math.isfinite(s) or not 0 <= s <= 1 for s in result["grid_fractions"])):
        raise EngineError("invalid_crop_grid")
    if (not isinstance(result["hue_ranges"], dict) or set(result["hue_ranges"]) != set(HUES)
            or any(not isinstance(bounds, (list, tuple)) or len(bounds) != 2
                   or any(type(v) not in (int, float) or not math.isfinite(v) or not 0 <= v <= 360 for v in bounds)
                   or bounds[0] > bounds[1] for bounds in result["hue_ranges"].values())):
        raise EngineError("unsupported_hue_configuration")
    if result["run_id"] is not None and (not isinstance(result["run_id"], str)
            or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,79}", result["run_id"])):
        raise EngineError("invalid_run_id")
    return result


def _layout(document):
    if not isinstance(document, dict):
        raise EngineError("invalid_layout")
    canvas = copy.deepcopy(document.get("canvas"))
    slots = copy.deepcopy(document.get("slots"))
    card = copy.deepcopy(document.get("card", document.get("designCard")))
    if not isinstance(canvas, dict) or not isinstance(slots, list) or not isinstance(card, dict):
        raise EngineError("layout_needs_canvas_slots_card")
    for key in ("width", "height"):
        if type(canvas.get(key)) is not int or not 64 <= canvas[key] <= 10000:
            raise EngineError("invalid_canvas")
    if len(slots) != 10:
        raise EngineError("standard_layout_requires_ten_slots")
    names = set()
    for index, slot in enumerate(slots):
        if not isinstance(slot.get("name"), str) or slot["name"] in names:
            raise EngineError("invalid_slot_name")
        names.add(slot["name"])
        for key in ("x", "y", "width", "height"):
            if type(slot.get(key)) is not int:
                raise EngineError("noninteger_slot_geometry")
        if min(slot["width"], slot["height"]) < 1 or slot.get("rotation", 0) != 0 or slot.get("shape", "rectangle") != "rectangle":
            raise EngineError("unsupported_slot_geometry")
        slot.setdefault("paintOrder", index)
        slot["fit_mode"] = "cover"
    slots.sort(key=lambda s: (s["paintOrder"], s["name"]))
    for key in ("x", "y", "width", "height"):
        if type(card.get(key)) is not int:
            raise EngineError("invalid_card_geometry")
    if min(card["width"], card["height"]) < 1:
        raise EngineError("invalid_card_geometry")
    card.setdefault("cornerRadius", 12)
    if not isinstance(card.get("sampleColor"), dict):
        inset = max(8, round(card["width"] * 0.026))
        side = card["width"] - 2 * inset
        card["sampleColor"] = {"x": card["x"] + inset, "y": card["y"] + inset,
                               "width": side, "height": side, "cornerRadius": 12}
    return canvas, slots, card


def make_visibility(canvas, slots, card):
    """Exact final owner pixels; card and later slots remove photo ownership."""
    width, height = canvas["width"], canvas["height"]
    owner = np.full((height, width), -1, dtype=np.int16)
    for index, slot in enumerate(slots):
        x, y, w, h = [slot[k] for k in ("x", "y", "width", "height")]
        l, t, r, b = max(0, x), max(0, y), min(width, x+w), min(height, y+h)
        if r > l and b > t:
            owner[t:b, l:r] = index
    cover = Image.new("L", (width, height))
    ImageDraw.Draw(cover).rounded_rectangle(
        (card["x"], card["y"], card["x"]+card["width"]-1, card["y"]+card["height"]-1),
        radius=card["cornerRadius"], fill=255)
    owner[np.asarray(cover) > 0] = -2
    masks = []
    for index, slot in enumerate(slots):
        x, y, w, h = [slot[k] for k in ("x", "y", "width", "height")]
        local = np.zeros((h, w), dtype=np.uint8)
        l, t, r, b = max(0, x), max(0, y), min(width, x+w), min(height, y+h)
        if r > l and b > t:
            local[t-y:b-y, l-x:r-x] = (owner[t:b, l:r] == index) * 255
        masks.append(local)
    return owner, masks


def _mask_rectangles(mask):
    """Disjoint rectangles exactly cover the final visible output pixel cells."""
    rectangles, previous, start = [], None, 0
    for y in range(mask.shape[0] + 1):
        if y == mask.shape[0]:
            runs = ()
        else:
            padded = np.pad(mask[y] > 0, (1, 1))
            edges = np.flatnonzero(padded[1:] != padded[:-1])
            runs = tuple(zip(edges[::2].tolist(), edges[1::2].tolist()))
        if runs != previous:
            if previous:
                rectangles.extend((l, start, r, y) for l, r in previous)
            previous, start = runs, y
    return rectangles


def _intersection(a, b):
    return max(0.0, min(a[2], b[2])-max(a[0], b[0])) * max(0.0, min(a[3], b[3])-max(a[1], b[1]))


def _area(rectangles):
    return sum((r-l)*(b-t) for l, t, r, b in rectangles)


def _footprint(roi, slot, rectangles, source_size, content_rect=None):
    """Back-project final visible pixel cells onto the oriented original plane."""
    sw, sh = source_size
    cx0, cy0, cx1, cy1 = content_rect or (0, 0, slot["width"], slot["height"])
    rw, rh = roi[2]-roi[0], roi[3]-roi[1]
    result = []
    for rect in rectangles:
        l, t, r, b = max(rect[0], cx0), max(rect[1], cy0), min(rect[2], cx1), min(rect[3], cy1)
        if r <= l or b <= t:
            continue
        result.append(((roi[0]+(l-cx0)*rw/(cx1-cx0))/sw,
                       (roi[1]+(t-cy0)*rh/(cy1-cy0))/sh,
                       (roi[0]+(r-cx0)*rw/(cx1-cx0))/sw,
                       (roi[1]+(b-cy0)*rh/(cy1-cy0))/sh))
    return result


def _boxes(value):
    if not isinstance(value, list):
        raise EngineError("native_boxes_unknown")
    result = []
    for item in value:
        box = item.get("bbox", item.get("box")) if isinstance(item, dict) else item
        if (not isinstance(box, (list, tuple)) or len(box) != 4 or
                any(type(v) not in (int, float) or not math.isfinite(v) for v in box)):
            raise EngineError("native_box_invalid")
        x, y, w, h = map(float, box)
        if min(x, y) < -1e-8 or min(w, h) <= 0 or x+w > 1+1e-8 or y+h > 1+1e-8:
            raise EngineError("native_box_invalid")
        result.append((max(0, x), max(0, y), min(1, x+w), min(1, y+h)))
    return result


def _native(record, render_sha):
    evidence = record.get("evidence", record.get("native_evidence", record.get("subject_evidence")))
    if not isinstance(evidence, dict) or evidence.get("status") not in ("known", "ok", "succeeded"):
        raise EngineError("native_evidence_unknown")
    if evidence.get("render_sha256") != render_sha:
        raise EngineError("native_evidence_digest_mismatch")
    if evidence.get("coordinate_basis") not in ("exif_oriented_normalized_top_left", "EXIF-oriented source pixels; normalized top-left"):
        raise EngineError("native_coordinate_basis_unknown")
    result = {}
    for name in ("faces", "animals", "attention"):
        value = evidence.get(name)
        if isinstance(value, dict):
            if value.get("status") not in ("known", "none", "ok", "succeeded"):
                raise EngineError("native_"+name+"_unknown")
            value = value.get("boxes")
        result[name] = _boxes(value)
    return result


def _open_rgb(path):
    with Image.open(path) as source:
        source.seek(0)
        oriented = ImageOps.exif_transpose(source)
        if oriented.mode in ("RGBA", "LA"):
            rgba = oriented.convert("RGBA")
            if np.any(np.asarray(rgba.getchannel("A")) < 255):
                raise EngineError("transparent_render_input_unsupported")
        rgb = oriented.convert("RGB")
        profile = source.info.get("icc_profile")
        if profile:
            rgb = ImageCms.profileToProfile(rgb, ImageCms.ImageCmsProfile(io.BytesIO(profile)),
                                            ImageCms.createProfile("sRGB"), outputMode="RGB")
        return rgb.copy()


def _state(value):
    return value.get("status") if isinstance(value, dict) else value


def _prepare(records, options):
    photos, pending, excluded, duplicates, seen_ids, seen_sha = [], [], [], [], set(), set()
    for record in records:
        if not isinstance(record, dict):
            raise EngineError("invalid_photo_record")
        image_id = record.get("image_id")
        if not isinstance(image_id, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,79}", image_id):
            raise EngineError("invalid_image_id")
        if image_id in seen_ids:
            raise EngineError("duplicate_image_id")
        seen_ids.add(image_id)
        admission = _state(record.get("admission", record.get("model_admission")))
        if admission in ("exclude", "excluded"):
            excluded.append({"image_id": image_id, "reason": "caller_admission_excluded"})
            continue
        if admission not in ("pass", "passed") or _state(record.get("local_privacy")) not in ("pass", "passed"):
            pending.append({"image_id": image_id, "reason": "admission_or_local_gate_pending"})
            continue
        try:
            path = Path(record.get("render_path", record.get("path", "")))
            if not path.is_file():
                raise EngineError("render_resource_unavailable")
            render_sha = _sha(path.read_bytes())
            if record.get("render_sha256") != render_sha:
                raise EngineError("render_digest_mismatch")
            original_sha = record.get("original_sha256", record.get("source_sha256"))
            if not isinstance(original_sha, str) or not re.fullmatch(r"[0-9a-f]{64}", original_sha):
                raise EngineError("original_identity_missing")
            if record.get("source_path"):
                if _sha(Path(record["source_path"]).read_bytes()) != original_sha:
                    raise EngineError("original_digest_mismatch")
            if original_sha in seen_sha:
                duplicates.append({"image_id": image_id, "original_sha256": original_sha})
                continue
            native = _native(record, render_sha)
            full = _open_rgb(path)
            size = full.size
            expected_size = record.get("oriented_size", record.get("source_oriented_size"))
            if expected_size is not None and list(size) != list(expected_size):
                raise EngineError("render_oriented_size_mismatch")
            full.thumbnail((options["analysis_long_edge"], options["analysis_long_edge"]), Image.Resampling.LANCZOS)
            values = np.asarray(full, dtype=float)
            if float(values.reshape(-1, 3).std(axis=0).max()) < 0.1:
                raise EngineError("near_constant_render_needs_resource_review")
            exposure_adjustment = estimate_exposure(full, native["faces"], record.get("labels", []),
                                                     options.get("exposure_correction"))
            if type(exposure_adjustment.get("selection_eligible")) is not bool:
                raise EngineError("exposure_selection_eligibility_unknown")
            if not exposure_adjustment["selection_eligible"]:
                if exposure_adjustment.get("exclusion_reason") != "unrecoverable_face_highlights":
                    raise EngineError("exposure_selection_exclusion_invalid")
                excluded.append({"image_id": image_id, "reason": "unrecoverable_face_highlights",
                                 "source_sha256": original_sha, "render_sha256": render_sha,
                                 "exposure_adjustment": exposure_adjustment})
                seen_sha.add(original_sha)
                continue
            corrected_analysis = apply_exposure(full, exposure_adjustment)
            processed_analysis = ImageEnhance.Color(corrected_analysis).enhance(options["saturation_factor"])
            quality = record.get("quality_scores", record.get("raw_aesthetic_scores", {})) or {}
            quality = {k: quality.get(k) for k in QUALITY_KEYS}
            complete = all(type(v) in (int, float) and math.isfinite(v) and 0 <= v <= 5 for v in quality.values())
            photos.append({"image_id": image_id, "path": path, "source_path": record.get("source_path"),
                           "render_sha256": render_sha, "original_sha256": original_sha,
                           "size": size, "analysis": processed_analysis, "native": native,
                           "exposure_adjustment": exposure_adjustment,
                           "quality_scores": quality, "quality_mean": sum(quality.values())/4 if complete else None})
            seen_sha.add(original_sha)
        except (EngineError, OSError, ValueError) as error:
            pending.append({"image_id": image_id, "reason": error.category if isinstance(error, EngineError) else "resource_decode_error"})
    return photos, pending, excluded, duplicates


def _theme_mask(image, theme, options):
    hsv = np.asarray(image.convert("HSV"), dtype=np.float32)
    hue = hsv[..., 0] * 360.0 / 255.0
    low, high = options["hue_ranges"][theme]
    return (hue >= low) & (hue <= high) & (hsv[..., 1] >= 255*options["saturation_min"]) & (hsv[..., 2] >= 255*options["value_min"])


def choose_theme(photos, options):
    evidence = {}
    for theme in HUES:
        fractions = [float(_theme_mask(p["analysis"], theme, options).mean()) for p in photos]
        qualified = [v for v in fractions if v >= options["min_visible_theme_fraction"]]
        evidence[theme] = {"full_frame_qualified_unique_count": len(qualified),
                           "mean_full_frame_theme_fraction": sum(fractions)/len(fractions) if fractions else 0.0}
    # Abundance first; mean coverage then blue is an explicit stable tie-break.
    theme = max(HUES, key=lambda c: (evidence[c]["full_frame_qualified_unique_count"],
                                    evidence[c]["mean_full_frame_theme_fraction"], c == "blue"))
    return theme, {"policy": "experimental full-frame abundance then mean coverage; only blue/yellow supported",
                   "candidates": evidence, "chosen": theme}


def _protection(footprint, photo, options):
    result, worst = {}, 1.0
    for kind in ("faces", "animals", "attention"):
        values = []
        for raw_box in photo["native"][kind]:
            l, t, r, b = raw_box
            pad = options["critical_box_padding"] if kind != "attention" else 0.0
            dx, dy = (r-l)*pad, (b-t)*pad
            box = (max(0, l-dx), max(0, t-dy), min(1, r+dx), min(1, b+dy))
            fraction = min(1.0, sum(_intersection(rect, box) for rect in footprint)/((box[2]-box[0])*(box[3]-box[1])))
            threshold = (options["min_attention_retention"] if kind == "attention" else
                         options["min_face_retention"] if kind == "faces" else options["min_critical_retention"])
            if fraction + 1e-8 < threshold:
                return None
            values.append({"bbox": list(raw_box), "retained_fraction": fraction})
            worst = min(worst, fraction)
        result[kind] = values
    return {"minimum_retained_fraction": worst, "regions": result,
            "scope": "native face/animal/attention bounding regions; not proof of complete semantic recognition"}


def _rois(photo, slot, rectangles, options):
    width, height = photo["size"]
    if slot.get("fit_mode") == "contain":
        yield (0.0, 0.0, float(width), float(height)), 1.0
        return
    ratio = slot["width"] / slot["height"]
    base_w = min(float(width), height*ratio)
    base_h = base_w / ratio
    boxes = photo["native"]["faces"] + photo["native"]["animals"] + photo["native"]["attention"]
    centers = []
    if boxes:
        union = (min(b[0] for b in boxes), min(b[1] for b in boxes), max(b[2] for b in boxes), max(b[3] for b in boxes))
        largest = max(boxes, key=lambda b: (b[2]-b[0])*(b[3]-b[1]))
        centers = [((b[0]+b[2])/2, (b[1]+b[3])/2) for b in (union, largest)]
    targets = sorted(rectangles, key=lambda r: (r[2]-r[0])*(r[3]-r[1]), reverse=True)[:2]
    seen = set()
    for scale in options["crop_scales"]:
        if 1/scale > options["max_crop_zoom"] + 1e-10:
            continue
        cw, ch = base_w*scale, base_h*scale
        xs = {(width-cw)*g for g in options["grid_fractions"]}
        ys = {(height-ch)*g for g in options["grid_fractions"]}
        for sx, sy in centers:
            for target in targets:
                tx, ty = (target[0]+target[2])/2/slot["width"], (target[1]+target[3])/2/slot["height"]
                xs.add(min(width-cw, max(0, sx*width-tx*cw)))
                ys.add(min(height-ch, max(0, sy*height-ty*ch)))
        for y in sorted(ys):
            for x in sorted(xs):
                roi = (max(0.0, round(x, 7)), max(0.0, round(y, 7)),
                       min(float(width), round(x+cw, 7)), min(float(height), round(y+ch, 7)))
                if roi not in seen:
                    seen.add(roi)
                    yield roi, 1/scale


def _content_rect(photo, slot):
    if slot.get("fit_mode") != "contain":
        return (0, 0, slot["width"], slot["height"])
    scale = min(slot["width"]/photo["size"][0], slot["height"]/photo["size"][1])
    w, h = max(1, round(photo["size"][0]*scale)), max(1, round(photo["size"][1]*scale))
    x, y = (slot["width"]-w)//2, (slot["height"]-h)//2
    return (x, y, x+w, y+h)


def _edges(photos, slots, masks, theme, options):
    size = options["score_sample_size"]
    rectangle_sets = [_mask_rectangles(mask) for mask in masks]
    quality_complete = bool(photos) and all(p["quality_mean"] is not None for p in photos)
    edges = [[[] for _ in photos] for _ in slots]
    for si, (slot, mask, rectangles) in enumerate(zip(slots, masks, rectangle_sets)):
        if not rectangles:
            continue
        visible_sample = np.asarray(Image.fromarray(mask).resize((size, size), Image.Resampling.NEAREST)) > 0
        for pi, photo in enumerate(photos):
            content = _content_rect(photo, slot)
            for roi, zoom in _rois(photo, slot, rectangles, options):
                footprint = _footprint(roi, slot, rectangles, photo["size"], content)
                context = _area(footprint)
                if context + 1e-10 < options["min_source_context"]:
                    continue
                protection = _protection(footprint, photo, options)
                if protection is None:
                    continue
                upscale = max((content[2]-content[0])/(roi[2]-roi[0]), (content[3]-content[1])/(roi[3]-roi[1]))
                if upscale > options["max_upscale"]:
                    continue
                aw, ah = photo["analysis"].size
                box = (roi[0]/photo["size"][0]*aw, roi[1]/photo["size"][1]*ah,
                       roi[2]/photo["size"][0]*aw, roi[3]/photo["size"][1]*ah)
                tile = photo["analysis"].resize((size, size), Image.Resampling.BILINEAR, box=box)
                sample_mask = visible_sample
                if slot.get("fit_mode") == "contain":
                    # All contain tiles are outside the card; sample the actual image, excluding letterbox white.
                    sample_mask = np.ones((size, size), dtype=bool)
                theme_pixels = _theme_mask(tile, theme, options)
                coverage = float(np.count_nonzero(theme_pixels & sample_mask)/np.count_nonzero(sample_mask))
                if coverage < options["min_visible_theme_fraction"]:
                    continue
                rgb = np.asarray(tile, dtype=np.float32)
                gray = rgb.mean(axis=2)
                gradient = (float(np.abs(np.diff(gray, axis=0)).mean()) + float(np.abs(np.diff(gray, axis=1)).mean()))/2
                sharpness = min(1.0, gradient/24.0)
                continuity = float(((theme_pixels[:, 1:] & theme_pixels[:, :-1]).sum() +
                                    (theme_pixels[1:, :] & theme_pixels[:-1, :]).sum()) / max(1, 2*theme_pixels.sum()))
                technical = 0.45*sharpness + 0.25*continuity + 0.30*min(1.0, 1/max(upscale, 1e-9))
                priority = [round(protection["minimum_retained_fraction"]*1000), round(context*1000),
                            round(coverage*1000), round(technical*1000)]
                if quality_complete:
                    priority.append(round(photo["quality_mean"]*200))
                score = 0
                radix = len(slots)*1000 + 1
                for value in priority:
                    score = score*radix + value
                patch = rgb.copy()
                mean = rgb[sample_mask].mean(axis=0)
                patch[~sample_mask] = mean
                fingerprint = np.asarray(Image.fromarray(patch.astype(np.uint8)).resize((16, 16)), dtype=np.float32)
                edge = {"slot_index": si, "photo_index": pi, "roi": roi, "zoom": zoom,
                        "content_rect": content, "footprint": footprint, "protection": protection,
                        "theme_fraction": coverage, "context_fraction": context, "upscale": upscale,
                        "native_sharpness_proxy": sharpness, "score": score, "priority": priority,
                        "fingerprint": fingerprint, "visible_texture_std": float(rgb[sample_mask].std(axis=0).max())}
                edges[si][pi].append(edge)
            edges[si][pi].sort(key=lambda e: (-e["score"], e["roi"]))
    return edges, quality_complete


def maximum_weight_assignment(weights):
    """Exact-integer rectangular Hungarian, all candidate columns retained."""
    n = len(weights)
    if n == 0:
        return []
    m = len(weights[0])
    if m < n or any(len(row) != m for row in weights):
        return None
    infinity = 10**100
    costs = [[-value if value is not None else infinity for value in row] for row in weights]
    u, v, p, way = [0]*(n+1), [0]*(m+1), [0]*(m+1), [0]*(m+1)
    for i in range(1, n+1):
        p[0], j0 = i, 0
        minimum, used = [infinity]*(m+1), [False]*(m+1)
        while True:
            used[j0] = True
            i0, delta, j1 = p[j0], infinity, 0
            for j in range(1, m+1):
                if not used[j]:
                    current = costs[i0-1][j-1]-u[i0]-v[j]
                    if current < minimum[j]:
                        minimum[j], way[j] = current, j0
                    if minimum[j] < delta:
                        delta, j1 = minimum[j], j
            if delta >= infinity//2:
                return None
            for j in range(m+1):
                if used[j]:
                    u[p[j]] += delta
                    v[j] -= delta
                else:
                    minimum[j] -= delta
            j0 = j1
            if p[j0] == 0:
                break
        while True:
            j1 = way[j0]
            p[j0], j0 = p[j1], j1
            if j0 == 0:
                break
    assignment = [-1]*n
    for j in range(1, m+1):
        if p[j]:
            assignment[p[j]-1] = j-1
    return None if any(c < 0 or weights[r][c] is None for r, c in enumerate(assignment)) else assignment


def _solve(edges, multiplicity=1, banned=frozenset()):
    n, count = len(edges), len(edges[0]) if edges else 0
    if not count:
        return None
    best = [[next((e for ri, e in enumerate(options) if (si, pi, ri) not in banned), None)
             for pi, options in enumerate(row)] for si, row in enumerate(edges)]
    max_score = max((e["score"] for row in best for e in row if e), default=0)
    # Additional occurrences cost more than any possible semantic/technical total difference.
    reuse_penalty = n*max_score + 1
    weights = [[None if e is None else e["score"]-occurrence*reuse_penalty
                for occurrence in range(multiplicity) for e in row] for row in best]
    mapping = maximum_weight_assignment(weights)
    if mapping is None:
        return None
    chosen = [best[si][column % count] for si, column in enumerate(mapping)]
    total = sum(weights[si][column] for si, column in enumerate(mapping))
    return total, chosen


def _region_pair(a, b, options):
    overlap = sum(_intersection(x, y) for x in a["footprint"] for y in b["footprint"])
    overlap /= max(1e-15, min(_area(a["footprint"]), _area(b["footprint"])))
    difference = float(np.abs(a["fingerprint"]-b["fingerprint"]).mean())
    valid = (overlap <= options["reuse_overlap_max"] + 1e-10 and
             min(a["visible_texture_std"], b["visible_texture_std"]) >= options["reuse_min_visible_texture_std"] and
             difference >= options["reuse_min_visible_patch_difference"])
    return valid, {"effective_visible_overlap_over_smaller_area": overlap,
                   "visible_patch_mean_absolute_difference": difference,
                   "content_difference_method": "experimental texture and spatial RGB proxy, not semantic proof"}


def _solve_reuse(edges, options):
    initial = _solve(edges, options["reuse_max_occurrences"])
    if initial is None:
        return None, {"search_complete": True, "pair_checks": 0}
    # A ten-bit subset DP avoids a factorial search over equivalent repeated
    # columns. For each original, consider zero, one slot, or the best compatible
    # pair. All original candidates and every generated local ROI remain in play.
    n, count, pair_checks = len(edges), len(edges[0]), 0

    def best_pair(first, second):
        nonlocal pair_checks
        if not first or not second:
            return None
        queue = [(-(first[0]["score"]+second[0]["score"]), 0, 0)]
        seen = {(0, 0)}
        while queue:
            _, i, j = heapq.heappop(queue)
            pair_checks += 1
            if _region_pair(first[i], second[j], options)[0]:
                return first[i], second[j]
            for a, b in ((i+1, j), (i, j+1)):
                if a < len(first) and b < len(second) and (a, b) not in seen:
                    seen.add((a, b))
                    heapq.heappush(queue, (-(first[a]["score"]+second[b]["score"]), a, b))
        return None

    states = {0: (0, 0, ())}
    for pi in range(count):
        choices = []
        for si in range(n):
            if edges[si][pi]:
                edge = edges[si][pi][0]
                choices.append((1 << si, edge["score"], (edge,)))
        for si in range(n):
            for sj in range(si+1, n):
                pair = best_pair(edges[si][pi], edges[sj][pi])
                if pair:
                    choices.append(((1 << si) | (1 << sj), sum(e["score"] for e in pair), pair))
        updated = dict(states)
        for mask, (distinct, total, mapping) in states.items():
            for extra_mask, score, mapping_part in choices:
                if mask & extra_mask:
                    continue
                target = mask | extra_mask
                objective = distinct+1, total+score
                previous = updated.get(target)
                if previous is None or objective > previous[:2]:
                    updated[target] = (*objective, mapping+mapping_part)
        states = updated
    final = states.get((1 << n)-1)
    report = {"search_complete": True, "solver": "exact_original_group_subset_dynamic_programming",
              "all_originals_examined": count, "pair_checks": pair_checks, "states": len(states),
              "objective": "maximum distinct originals first, then content/subject/theme lexicographic total"}
    return (sorted(final[2], key=lambda e: e["slot_index"]) if final else None), report


def reflow_layout(count, canvas, card):
    """Independent experimental 1..9-photo layout; never presented as Figma."""
    if not 1 <= count <= 9:
        raise EngineError("invalid_reflow_photo_count")
    width, height = canvas["width"], canvas["height"]
    margin = max(8, round(min(width, height)*0.012))
    x, y, cw, ch = [card[k] for k in ("x", "y", "width", "height")]
    zones = [(margin, margin, width-2*margin, y-2*margin),
             (margin, y+ch+margin, width-2*margin, height-y-ch-2*margin),
             (margin, y, x-2*margin, ch), (x+cw+margin, y, width-x-cw-2*margin, ch)]
    zones = [z for z in zones if min(z[2:]) >= 16]
    zones.sort(key=lambda z: (-z[2]*z[3], z[1], z[0]))
    if not zones:
        raise EngineError("card_leaves_no_reflow_space")
    chosen = zones[:min(count, len(zones))]
    while len(chosen) < count:
        index = max(range(len(chosen)), key=lambda i: chosen[i][2]*chosen[i][3])
        x, y, w, h = chosen.pop(index)
        if w >= h:
            half = (w-margin)//2
            parts = [(x, y, half, h), (x+half+margin, y, w-half-margin, h)]
        else:
            half = (h-margin)//2
            parts = [(x, y, w, half), (x, y+half+margin, w, h-half-margin)]
        if any(min(rect[2:]) < 8 for rect in parts):
            raise EngineError("reflow_geometry_too_small")
        chosen.extend(parts)
    chosen.sort(key=lambda z: (z[1], z[0]))
    return [{"name": f"reflow{index+1:02d}", "x": x, "y": y, "width": w, "height": h,
             "paintOrder": index, "rotation": 0, "shape": "rectangle", "fit_mode": "contain"}
            for index, (x, y, w, h) in enumerate(chosen)]


def _font(size, options, prefer_cjk=False):
    candidates = [options.get("font_path"), "/System/Library/Fonts/PingFang.ttc",
                  "/System/Library/Fonts/Supplemental/Arial.ttf",
                  "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"]
    if prefer_cjk:
        candidates[2:2] = ["/System/Library/Fonts/Hiragino Sans GB.ttc",
                           "/System/Library/Fonts/STHeiti Medium.ttc",
                           "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"]
    for name in candidates:
        if name and Path(name).is_file():
            return ImageFont.truetype(name, size=size)
    return ImageFont.load_default(size=size)


def _draw_card(canvas, card, color, hex_color, pantone, options):
    draw = ImageDraw.Draw(canvas)
    x, y, w, h = [card[k] for k in ("x", "y", "width", "height")]
    draw.rounded_rectangle((x, y, x+w-1, y+h-1), radius=card["cornerRadius"], fill="white")
    block = card["sampleColor"]
    draw.rounded_rectangle((block["x"], block["y"], block["x"]+block["width"]-1,
                            block["y"]+block["height"]-1), radius=block.get("cornerRadius", 12),
                           fill=color if color is not None else "#E4E4E4")
    label = "NO PHOTOS" if hex_color is None else "PMS " + pantone["match_code"] if pantone else "PMS —"
    left, top = block["x"], block["y"]+block["height"]+max(8, round(w*.04))
    title_size, label_size = max(14, round(w*60/615)), max(10, round(w*40/615))
    for text, yy, font_size in (("PANTONE", top, title_size),
                                (label, top+round(w*76/615), label_size),
                                (hex_color or "—", top+round(w*132/615), label_size)):
        font = _font(font_size, options)
        while draw.textbbox((0, 0), text, font=font)[2] > block["width"] and font_size > 8:
            font_size -= 1
            font = _font(font_size, options)
        draw.text((left, yy), text, fill="black", font=font, anchor="lt")


def _representative(canvas, owner, selected, theme, options):
    if not selected:
        return None, {"status": "zero_photos_no_dynamic_color"}
    array, mask = np.asarray(canvas), _theme_mask(canvas, theme, options)
    grouped = {}
    for index, record in enumerate(selected):
        pixels = array[(owner == index) & mask]
        if not len(pixels):
            raise EngineError("selected_photo_has_no_final_theme_pixels")
        pixels = pixels[::max(1, len(pixels)//4096)].astype(float)
        grouped.setdefault(record["original_sha256"], []).append(pixels)
    representatives, all_pixels = [], []
    for entries in grouped.values():
        values = np.concatenate(entries)
        target = np.median(values, axis=0)
        representatives.append(values[np.argmin(((values-target)**2).sum(axis=1))])
        all_pixels.append(values)
    target = np.median(np.asarray(representatives), axis=0)
    values = np.concatenate(all_pixels)
    actual = values[np.argmin(((values-target)**2).sum(axis=1))].astype(int)
    return tuple(actual.tolist()), {"status": "computed", "distinct_original_count": len(grouped),
                                  "algorithm": "experimental_equal_original_RGB_median_then_actual_visible_pixel",
                                  "excludes_card_canvas_outside_and_occluded_pixels": True}


def _process(chosen, photos, slots, output, run_id, options):
    directory = output/"processed"
    directory.mkdir(exist_ok=True)
    selected = []
    for index, edge in enumerate(chosen):
        photo, slot = photos[edge["photo_index"]], slots[index]
        if _sha(photo["path"].read_bytes()) != photo["render_sha256"]:
            raise EngineError("render_changed_before_processing")
        if photo["source_path"] and _sha(Path(photo["source_path"]).read_bytes()) != photo["original_sha256"]:
            raise EngineError("original_changed_before_processing")
        source = _open_rgb(photo["path"])
        if source.size != photo["size"]:
            raise EngineError("render_dimensions_changed")
        l, t, r, b = edge["content_rect"]
        cropped = source.transform((r-l, b-t), Image.Transform.EXTENT, edge["roi"], Image.Resampling.BICUBIC)
        cropped = ImageEnhance.Color(cropped).enhance(options["saturation_factor"])
        tile = Image.new("RGB", (slot["width"], slot["height"]), "white")
        tile.paste(cropped, (l, t))
        path = directory/f"slot-{index+1:02d}-{run_id}.png"
        Image.frombytes("RGB", tile.size, tile.tobytes()).save(path, format="PNG")
        selected.append({"slot": slot["name"], "image_id": photo["image_id"], "run_id": run_id,
                         "original_sha256": photo["original_sha256"], "render_sha256": photo["render_sha256"],
                         "source_oriented_size": list(photo["size"]), "roi_source_pixels": list(edge["roi"]),
                         "extra_crop_zoom": edge["zoom"], "content_rect_in_processed": list(edge["content_rect"]),
                         "processed_path": path.relative_to(output).as_posix(), "processed_sha256": _sha(path.read_bytes()),
                         "processed_size": list(tile.size), "saturation_factor": options["saturation_factor"],
                         "subject_retention": edge["protection"], "source_context_fraction": edge["context_fraction"],
                         "estimated_visible_theme_fraction": edge["theme_fraction"],
                         "native_sharpness_proxy": edge["native_sharpness_proxy"],
                         "raw_quality_scores": photo["quality_scores"], "raw_quality_mean": photo["quality_mean"]})
    return selected


def compose_current_run(output_dir, pantone_reference=None):
    """Read only this run's processed PNGs and bound selection, never originals."""
    output = Path(output_dir).resolve()
    manifest_path = output/"selection.json"
    if manifest_path.is_symlink():
        raise EngineError("selection_symlink_not_allowed")
    manifest = json.loads(manifest_path.read_text())
    canvas, slots, card = manifest["canvas"], manifest["slots"], manifest["card"]
    selected, options, run_id = manifest["selected"], manifest["options"], manifest["run_id"]
    if len(selected) != len(slots):
        raise EngineError("processed_slot_count_mismatch")
    image = Image.new("RGB", (canvas["width"], canvas["height"]), "white")
    consumed = []
    for slot, record in zip(slots, selected):
        relative = Path(record["processed_path"])
        path = output/relative
        if (relative.is_absolute() or ".." in relative.parts or relative.parts[0] != "processed"
                or path.is_symlink() or path.parent.is_symlink() or not path.resolve().is_relative_to(output)
                or record["run_id"] != run_id or record["slot"] != slot["name"]):
            raise EngineError("processed_identity_mismatch")
        raw = path.read_bytes()
        if _sha(raw) != record["processed_sha256"]:
            raise EngineError("processed_digest_mismatch")
        with Image.open(io.BytesIO(raw)) as tile:
            if tile.format != "PNG" or list(tile.size) != [slot["width"], slot["height"]] or len(tile.getexif()):
                raise EngineError("processed_png_invalid")
            image.paste(tile.convert("RGB"), (slot["x"], slot["y"]))
        consumed.append({"slot": slot["name"], "path": relative.as_posix(), "sha256": record["processed_sha256"], "run_id": run_id})
    owner, _ = make_visibility(canvas, slots, card)
    # Contain letterbox pixels are static white, not photograph color samples.
    for index, (slot, record) in enumerate(zip(slots, selected)):
        if slot.get("fit_mode") == "contain":
            l, t, r, b = record["content_rect_in_processed"]
            keep = np.zeros(owner.shape, dtype=bool)
            keep[slot["y"]+t:slot["y"]+b, slot["x"]+l:slot["x"]+r] = True
            owner[(owner == index) & ~keep] = -1
    final_theme = _theme_mask(image, manifest["theme_color"], options)
    final_metrics = []
    for index, record in enumerate(selected):
        region = owner == index
        count = int(region.sum())
        if count == 0:
            raise EngineError("selected_photo_has_no_final_visible_pixels")
        fraction = float(np.count_nonzero(final_theme & region)/count)
        if fraction + 1e-9 < options["min_visible_theme_fraction"]:
            raise EngineError("final_visible_theme_fraction_below_threshold", record["slot"])
        final_metrics.append({"slot": record["slot"], "visible_photo_pixels": count,
                              "actual_visible_theme_fraction": fraction})
    color, color_evidence = _representative(image, owner, selected, manifest["theme_color"], options)
    hex_color = "#"+"".join(f"{c:02X}" for c in color) if color else None
    if pantone_reference is not None:
        if (not isinstance(pantone_reference, dict) or pantone_reference.get("input_hex") != hex_color
                or not isinstance(pantone_reference.get("match_code"), str)
                or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 .-]{0,55} C", pantone_reference["match_code"])
                or not (pantone_reference.get("source_url") or pantone_reference.get("source"))):
            raise EngineError("pantone_reference_not_bound_to_actual_hex")
    _draw_card(image, card, color, hex_color, pantone_reference, options)
    target = output/"composition.png"
    image.save(target, format="PNG")
    result = {"path": "composition.png", "composition_path": str(target.resolve()),
              "sha256": _sha(target.read_bytes()), "consumed": consumed,
              "per_slot_final_metrics": final_metrics,
              "representative_hex": hex_color, "color_evidence": color_evidence,
              "pantone_status": "matched_external_reference" if pantone_reference else "pending_lookup" if selected else "not_applicable_zero_photos",
              "pantone_reference": pantone_reference}
    report_path = output/"run-report.json"
    if report_path.exists():
        report = json.loads(report_path.read_text())
        if report.get("run_id") != run_id:
            raise EngineError("run_report_identity_mismatch")
        report.update(composition=result, composition_path=result["path"], representative_hex=hex_color)
        _write(report_path, report)
    return result


def run_engine(photo_records, layout_doc, output_dir, theme="auto", options=None):
    """Fresh all-pool selection -> current processed PNGs -> bound composition.

    Input records: image_id, source_path, original_sha256, render_path,
    render_sha256, oriented_size, admission='pass', local_privacy='passed',
    quality_scores (may be null), and native evidence documented in _native.
    Layout: canvas, slots (ten exact Figma rectangles), card/designCard.
    """
    started = time.monotonic()
    options = _options(options)
    if theme not in ("auto", *HUES):
        raise EngineError("unsupported_theme_color")
    if not isinstance(photo_records, list):
        raise EngineError("photo_records_must_be_list")
    output = Path(output_dir)
    output.mkdir(parents=True, exist_ok=True)
    if any(output.iterdir()):
        raise EngineError("output_directory_must_be_fresh_no_cache")
    run_id = options["run_id"] or uuid.uuid4().hex
    canvas, standard_slots, card = _layout(layout_doc)
    photos, pending, excluded, duplicates = _prepare(photo_records, options)
    auto_theme, theme_evidence = choose_theme(photos, options)
    chosen_theme = auto_theme if theme == "auto" else theme
    report = {"version": VERSION, "run_id": run_id, "status": "selecting", "theme_color": chosen_theme,
              "theme_selection": theme_evidence if theme == "auto" else {"policy": "caller_explicit", "chosen": theme},
              "input_count": len(photo_records), "eligible_resource_count": len(photos),
              "pending": pending, "excluded": excluded, "exact_original_duplicates": duplicates,
              "options": options, "all_candidate_ids": [p["image_id"] for p in photos],
              "no_candidate_truncation": True, "model_calls": 0, "network_calls": 0,
              "experimental_rules": ["numeric thresholds/weights", "reuse max2 and overlap30%/texture proxy", "independent few-photo layouts"],
              "objective": "all-pool joint selection and slot assignment; lexicographic total native protected-region retention, source content context, theme coverage, technical proxies, then original quality only if complete pool-wide",
              "known_limits": ["Vision boxes are not proof of complete semantic subject understanding", "unknown evidence is never treated as no subject", "not user visual approval"]}
    if not photos and (pending or options["input_has_pending"]):
        report.update(status="pending_inputs", layout_kind=None, selected=[], selection=[], processed=[], processing_manifest=[])
        _write(output/"run-report.json", report)
        return report
    slots, chosen, layout_kind = standard_slots, None, "figma_standard"
    reuse_search = None
    if photos:
        _, masks = make_visibility(canvas, slots, card)
        edges, quality_complete = _edges(photos, slots, masks, chosen_theme, options)
        distinct = _solve(edges)
        chosen = distinct[1] if distinct else None
        report["raw_quality_tiebreak_applied"] = quality_complete
        report["standard_feasible_photo_counts_by_slot"] = {s["name"]: sum(bool(v) for v in row) for s, row in zip(slots, edges)}
        if chosen is None and options["allow_reuse"] and options["reuse_max_occurrences"] > 1:
            chosen, reuse_search = _solve_reuse(edges, options)
            if chosen:
                layout_kind = "figma_standard_experimental_reuse"
        if chosen is None and options["allow_reflow"]:
            for count in range(min(9, len(photos)), 0, -1):
                reflow = reflow_layout(count, canvas, card)
                _, masks = make_visibility(canvas, reflow, card)
                alternatives, _ = _edges(photos, reflow, masks, chosen_theme, options)
                result = _solve(alternatives)
                if result:
                    slots, chosen, layout_kind = reflow, result[1], "independent_experimental_reflow"
                    break
    if chosen is None:
        if photos and (pending or options["input_has_pending"]):
            report.update(status="pending_inputs_no_feasible_layout", layout_kind=None, selected=[], selection=[], processed=[], processing_manifest=[])
            _write(output/"run-report.json", report)
            return report
        chosen, slots, layout_kind = [], [], "zero_photo_static_card"
    selected = _process(chosen, photos, slots, output, run_id, options)
    reused = []
    for index, first in enumerate(chosen):
        for other_index, second in enumerate(chosen[index+1:], index+1):
            if first["photo_index"] == second["photo_index"]:
                valid, evidence = _region_pair(first, second, options)
                if not valid:
                    raise EngineError("reuse_pair_invalid_after_selection")
                reused.append({"slots": [slots[index]["name"], slots[other_index]["name"]], **evidence})
    processing_manifest = [{k: r[k] for k in ("slot", "image_id", "run_id", "original_sha256", "render_sha256", "processed_path", "processed_sha256", "processed_size")} for r in selected]
    report.update(status="rendered_with_pending_inputs" if pending or options["input_has_pending"] else "rendered",
                  layout_kind=layout_kind, selected=selected, selection=selected,
                  processed=processing_manifest, processing_manifest=processing_manifest,
                  distinct_original_count=len({r["original_sha256"] for r in selected}),
                  selected_slot_count=len(selected), reuse_pairs=reused, reuse_search=reuse_search,
                  reflow_is_figma=False if layout_kind == "independent_experimental_reflow" else None,
                  source_content_preserved_by_contain=layout_kind == "independent_experimental_reflow",
                  zero_reason="no_qualifying_supported_theme_photo" if not selected and photos else "no_input_photos" if not selected and not photo_records else "all_inputs_confirmed_excluded" if not selected else None,
                  elapsed_seconds=round(time.monotonic()-started, 3))
    _write(output/"selection.json", {"version": VERSION, "run_id": run_id, "theme_color": chosen_theme,
                                   "canvas": canvas, "slots": slots, "card": card,
                                   "selected": selected, "options": options})
    _write(output/"run-report.json", report)
    composition = compose_current_run(output)
    report.update(composition=composition, composition_path=composition["path"],
                  representative_hex=composition["representative_hex"], elapsed_seconds=round(time.monotonic()-started, 3))
    _write(output/"run-report.json", report)
    return report
