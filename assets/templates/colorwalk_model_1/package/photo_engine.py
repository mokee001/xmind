"""Ten-frame RGB Colorwalk renderer for Figma node 967:6078.

No segmentation, object masks, foreground provider, external model, or network.
The local core module supplies stateless geometry, identity, and matching tools.
"""
from __future__ import annotations

import copy
import io
import json
import math
from pathlib import Path
import re
import time
import uuid

import numpy as np
from PIL import Image, ImageDraw, ImageEnhance
from exposure import resolve_options as exposure_options, apply_exposure

import engine as core

EngineError = core.EngineError
VERSION = "colorwalk-photo-rgb-0.8.3-experimental"


def _config(options=None):
    cfg = copy.deepcopy(core.DEFAULTS)
    cfg.update({"hue_ranges": {"blue": [195, 250], "yellow": [35, 58]},
                "saturation_min": .30, "max_crop_zoom": 1.12, "saturation_factor": 1.10,
                "crop_scales": [1.0, .95, .9], "grid_fractions": [0, .25, .5, .75, 1],
                "min_visible_theme_fraction": .15, "availability_min_theme_fraction": .06,
                "minimum_photo_coverage": .999, "max_refine_rounds": 3,
                "min_source_context": 0, "min_face_retention": 0,
                "min_critical_retention": 0, "min_attention_retention": 0})
    if options: cfg.update(options)
    try:
        cfg["exposure_correction"] = exposure_options(cfg.get("exposure_correction"))
    except (TypeError, ValueError) as exc:
        raise EngineError("invalid_photo_processing_parameters") from exc
    if cfg.get("foreground_segmentation_enabled") not in (None, False):
        raise EngineError("this_template_requires_rgb_without_segmentation")
    cfg["foreground_segmentation_enabled"] = False
    if not 1 <= cfg["max_crop_zoom"] <= 1.12 or not 1 <= cfg["saturation_factor"] <= 1.2:
        raise EngineError("invalid_photo_processing_parameters")
    if type(cfg["max_refine_rounds"]) is not int or not 1 <= cfg["max_refine_rounds"] <= 4:
        raise EngineError("invalid_local_refine_limit")
    for key in ("min_visible_theme_fraction", "availability_min_theme_fraction", "minimum_photo_coverage"):
        if type(cfg[key]) not in (int, float) or not math.isfinite(cfg[key]) or not 0 <= cfg[key] <= 1:
            raise EngineError("invalid_photo_threshold", key)
    cfg["experimental"] = True
    cfg["soft_score_profile"] = "visible_scene_structure_v2_no_subject_hard_gates"
    return cfg


def _layout(document):
    if not isinstance(document, dict): raise EngineError("invalid_photo_layout")
    doc = copy.deepcopy(document)
    canvas, slots, card = core._layout(doc)
    source = doc.get("source", {})
    node = source.get("figma_node", source.get("nodeId"))
    if node is not None and node != "967:6078": raise EngineError("wrong_photo_template_design_node")
    if doc.get("decorations"): raise EngineError("unexpected_non_photo_template_decorations")
    for slot in slots: slot["role"] = "photo"
    doc.update(canvas=canvas, slots=slots, card=card)
    return doc


def _clamp_roi(roi, width, height):
    if len(roi) != 4 or any(not math.isfinite(float(v)) for v in roi): raise EngineError("crop_roi_not_finite")
    l, t, r, b = map(float, roi)
    l, r = min(width, max(0., l)), min(width, max(0., r))
    t, b = min(height, max(0., t)), min(height, max(0., b))
    if r <= l or b <= t: raise EngineError("crop_roi_empty")
    return l, t, r, b


def _bbox(mask):
    ys, xs = np.where(mask > 0)
    return (int(xs.min()), int(ys.min()), int(xs.max()+1), int(ys.max()+1)) if len(xs) else None


def _local_free_masks(doc):
    return core.make_visibility(doc["canvas"], doc["slots"], doc["card"])[1]


def _soft_regions(photo, footprint):
    face_score = .5
    if photo["native"]["faces"]:
        l, t, r, b = max(photo["native"]["faces"], key=lambda q: (q[2]-q[0])*(q[3]-q[1]))
        box = (l+.2*(r-l), t+.15*(b-t), r-.2*(r-l), b-.15*(b-t))
        face_score = min(1., sum(core._intersection(rect, box) for rect in footprint)/core._area([box]))
    attention = photo["native"]["attention"]
    attention_score = (sum(min(1., sum(core._intersection(rect, box) for rect in footprint)/core._area([box]))
                           for box in attention)/len(attention)) if attention else .5
    return face_score, attention_score


def _visible_scene_structure(patch, visible):
    rgb = np.asarray(patch, dtype=float)
    gray = .2126*rgb[..., 0]+.7152*rgb[..., 1]+.0722*rgb[..., 2]
    dx, dy = np.abs(np.diff(gray, axis=1)), np.abs(np.diff(gray, axis=0))
    values = np.concatenate((dx[visible[:, 1:] & visible[:, :-1]], dy[visible[1:, :] & visible[:-1, :]]))
    strength = float(values.mean()) if len(values) else 0.
    density = float(np.mean(values > 10)) if len(values) else 0.
    counts = np.bincount(np.minimum(15, (gray[visible]/16).astype(int)), minlength=16).astype(float)
    probabilities = counts[counts > 0]/max(1, counts.sum())
    entropy = float(-(probabilities*np.log2(probabilities)).sum()/4)
    detail = .60*min(1., density/.18)+.30*min(1., strength/12)+.10*entropy
    return detail, {"visible_structure": detail, "visible_mean_gradient": strength,
                    "visible_edge_density": density, "visible_luminance_entropy": entropy,
                    "scope": "technical visible-scene proxy, not model aesthetic scores"}


def _background_score(fraction, detail, face, attention, scale, upscale):
    penalty = (1-detail)*max(0., min(1., (fraction-.55)/.45))
    return (.36*min(1., fraction/.65)+.32*detail+.08*face+.04*attention+.12*scale
            +.08*min(1., 1/max(upscale, 1e-9))-.16*penalty), penalty


def _roi_options(photo, slot, mask, cfg):
    window = _bbox(mask)
    if window is None: return
    width, height = photo["size"]; l, t, r, b = window
    ratio = (r-l)/(b-t); base_w = min(float(width), height*ratio); base_h = base_w/ratio
    rectangles = core._mask_rectangles(mask)
    # Source content can pan toward the core of the largest face/attention region;
    # these are offsets only, never full-box preservation hard gates.
    boxes = photo["native"]["faces"] or photo["native"]["animals"] or photo["native"]["attention"]
    centers = [((q[0]+q[2])/2, (q[1]+q[3])/2) for q in boxes[:2]]
    visible = np.asarray(Image.fromarray(mask[t:b, l:r]).resize((48, 48), Image.Resampling.NEAREST)) > 0
    seen = set()
    for scale in cfg["crop_scales"]:
        if scale <= 0 or 1/scale > cfg["max_crop_zoom"]+1e-9: continue
        cw, ch = min(float(width), base_w*scale), min(float(height), base_h*scale)
        xs = {max(0., (width-cw)*g) for g in cfg["grid_fractions"]}
        ys = {max(0., (height-ch)*g) for g in cfg["grid_fractions"]}
        for x, y in centers:
            xs.add(min(max(0., width-cw), max(0., x*width-cw/2)))
            ys.add(min(max(0., height-ch), max(0., y*height-ch/2)))
        for y in sorted(ys):
            for x in sorted(xs):
                roi = _clamp_roi((x, y, x+cw, y+ch), width, height)
                key = tuple(round(v, 6) for v in roi)
                if key in seen: continue
                seen.add(key)
                yield roi, 1/scale, window, visible, rectangles


def _candidate_edges(photos, doc, cfg, theme):
    owner, masks = core.make_visibility(doc["canvas"], doc["slots"], doc["card"])
    edges = [[[] for _ in photos] for _ in doc["slots"]]
    complete_quality = bool(photos) and all(p["quality_mean"] is not None for p in photos)
    quality_multiplier = len(doc["slots"])*500+1
    for si, (slot, mask) in enumerate(zip(doc["slots"], masks)):
        for pi, photo in enumerate(photos):
            analysis = photo["analysis"]; aw, ah = analysis.size; width, height = photo["size"]
            for roi, zoom, window, visible, rectangles in _roi_options(photo, slot, mask, cfg):
                analysis_roi = _clamp_roi((roi[0]/width*aw, roi[1]/height*ah, roi[2]/width*aw, roi[3]/height*ah), aw, ah)
                patch = analysis.resize((48, 48), Image.Resampling.BILINEAR, box=analysis_roi)
                fraction = float(core._theme_mask(patch, theme, cfg)[visible].mean())
                if fraction < cfg["min_visible_theme_fraction"]: continue
                upscale = max((window[2]-window[0])/(roi[2]-roi[0]), (window[3]-window[1])/(roi[3]-roi[1]))
                if upscale > cfg["max_upscale"]: continue
                footprint = core._footprint(roi, slot, rectangles, photo["size"], window)
                face, attention = _soft_regions(photo, footprint)
                detail, structure = _visible_scene_structure(patch, visible)
                soft, penalty = _background_score(fraction, detail, face, attention, 1/zoom, upscale)
                exposure_penalty = float((photo.get("exposure_adjustment") or {}).get("quality_penalty", 0))
                soft -= exposure_penalty
                score = round(soft*1_000_000)
                if complete_quality: score = score*quality_multiplier+round(photo["quality_mean"]*100)
                rgb = np.asarray(patch, dtype=np.float32); fingerprint = rgb.copy()
                fingerprint[~visible] = rgb[visible].mean(0)
                fingerprint = np.asarray(Image.fromarray(fingerprint.astype(np.uint8)).resize((8, 8)), dtype=np.float32)
                edges[si][pi].append({"slot_index": si, "photo_index": pi, "role": "photo", "roi": roi,
                    "window": window, "content_rect": window, "zoom": zoom, "score": score,
                    "objective_raw": soft, "estimated_theme_fraction": fraction, "upscale": upscale,
                    "footprint": footprint, "fingerprint": fingerprint,
                    "visible_texture_std": float(rgb[visible].std(axis=0).max()),
                    "soft_metrics": {**structure, "core_face": face, "attention": attention, "featureless_penalty": penalty,
                                     "exposure_quality_penalty": exposure_penalty}})
            edges[si][pi].sort(key=lambda e: (-e["score"], e["roi"]))
    return edges, owner, masks, complete_quality


def _process(chosen, photos, doc, out, cfg, run_id, round_number=1):
    directory = out/"processed"; directory.mkdir(exist_ok=True); selected = []
    masks = _local_free_masks(doc)
    for si, (slot, edge, mask) in enumerate(zip(doc["slots"], chosen, masks)):
        photo = photos[edge["photo_index"]]
        if core._sha(photo["path"].read_bytes()) != photo["render_sha256"]: raise EngineError("rgb_source_changed_before_processing")
        if photo["source_path"] and core._sha(Path(photo["source_path"]).read_bytes()) != photo["original_sha256"]:
            raise EngineError("original_changed_before_processing")
        source = core._open_rgb(photo["path"])
        if source.size != photo["size"]: raise EngineError("rgb_source_dimensions_changed")
        l, t, r, b = map(int, edge["window"])
        outside = mask.copy(); outside[t:b, l:r] = 0
        if np.any(outside): raise EngineError("invisible_rgb_fill_would_be_visible")
        roi = _clamp_roi(edge["roi"], source.width, source.height)
        patch = source.transform((r-l, b-t), Image.Transform.EXTENT, roi, Image.Resampling.BICUBIC)
        patch = apply_exposure(patch, photo.get("exposure_adjustment"))
        patch = ImageEnhance.Color(patch).enhance(cfg["saturation_factor"])
        # One isotropic ROI supplies all visible pixels. Only mathematically
        # invisible border cells are extended from that SAME processed RGB ROI.
        values = np.pad(np.asarray(patch), ((t, slot["height"]-b), (l, slot["width"]-r), (0, 0)), mode="edge")
        tile = Image.fromarray(values, "RGB")
        file = directory/f"r{round_number:02d}-{si+1:02d}-{run_id}.png"; tile.save(file, format="PNG")
        selected.append({"slot": slot["name"], "slot_index": si, "role": "photo", "image_id": photo["image_id"], "run_id": run_id,
                         "source_sha256": photo["original_sha256"], "original_sha256": photo["original_sha256"],
                         "render_sha256": photo["render_sha256"], "source_oriented_size": list(photo["size"]),
                         "processed_path": file.relative_to(out).as_posix(), "processed_sha256": core._sha(file.read_bytes()),
                         "processed_size": list(tile.size), "processed_mode": "RGB", "roi_source_pixels": list(roi),
                         "visible_fit_window": [l, t, r, b], "extra_crop_zoom": edge["zoom"],
                         "invisible_fill_policy": "same_processed_ROI_edge_RGB_only_outside_final_visible_bbox",
                         "photo_transform": {"roi": list(roi), "resized_size": [r-l, b-t], "paste_position": [l, t],
                                             "isotropic_scale": (r-l)/(roi[2]-roi[0]), "geometry_unchanged": True},
                         "canonical_geometry": {k: slot[k] for k in ("x", "y", "width", "height", "paintOrder")},
                         "saturation_factor": cfg["saturation_factor"], "soft_metrics": edge.get("soft_metrics"),
                         "exposure_adjustment": photo.get("exposure_adjustment"),
                         "raw_quality_scores": photo["quality_scores"], "raw_quality_mean": photo["quality_mean"]})
    return selected


def _stage_assets(doc, output):
    title = doc["card"].get("title_asset")
    if not title: return []
    root = Path(doc.get("asset_root", Path(__file__).resolve().parent))
    path = root/title; raw = path.read_bytes()
    with Image.open(io.BytesIO(raw)) as image:
        if image.format != "PNG": raise EngineError("title_asset_not_png")
    directory = output/"static"; directory.mkdir(exist_ok=True)
    file = directory/"title.png"; file.write_bytes(raw)
    return [{"kind": "title", "path": file.relative_to(output).as_posix(), "sha256": core._sha(raw),
             "position": doc["card"].get("title_position", [609, 1443])}]


def _bound_png(output, record, path_key="processed_path", sha_key="processed_sha256"):
    output = Path(output).resolve(); relative = Path(record[path_key]); path = output/relative
    if relative.is_absolute() or ".." in relative.parts or path.is_symlink() or not path.resolve().is_relative_to(output):
        raise EngineError("current_run_png_path_invalid")
    raw = path.read_bytes()
    if core._sha(raw) != record[sha_key]: raise EngineError("current_run_png_digest_mismatch")
    with Image.open(io.BytesIO(raw)) as image:
        if image.format != "PNG": raise EngineError("processed_file_not_png")
        if path_key == "processed_path":
            if image.mode != "RGB" or len(image.getexif()): raise EngineError("processed_photo_must_be_opaque_RGB")
            return image.copy()
        return image.convert("RGBA")


def _compose_photos(output, manifest):
    doc, selected = manifest["layout"], manifest["selected"]
    canvas, slots, card = doc["canvas"], doc["slots"], doc["card"]
    if len(slots) != len(selected): raise EngineError("processed_photo_count_mismatch")
    image = Image.new("RGB", (canvas["width"], canvas["height"]), "white"); consumed = []
    owner, masks = core.make_visibility(canvas, slots, card)
    for slot, row, mask in zip(slots, selected, masks):
        if row["run_id"] != manifest["run_id"] or row["slot"] != slot["name"]: raise EngineError("processed_identity_mismatch")
        tile = _bound_png(output, row)
        if tile.size != (slot["width"], slot["height"]): raise EngineError("processed_dimensions_mismatch")
        if row.get("visible_fit_window"):
            l, t, r, b = row["visible_fit_window"]; outside = mask.copy(); outside[t:b, l:r] = 0
            if outside.any(): raise EngineError("invisible_rgb_fill_would_be_visible")
        image.paste(tile, (slot["x"], slot["y"]))
        consumed.append({"slot": slot["name"], "path": row["processed_path"], "sha256": row["processed_sha256"], "run_id": row["run_id"]})
    array = np.asarray(image); theme = core._theme_mask(image, manifest["theme_color"], manifest["options"])
    metrics, groups = [], {}
    for index, row in enumerate(selected):
        visible = owner == index; count = int(visible.sum())
        fraction = float(theme[visible].mean()) if count else 0.
        metrics.append({"slot": row["slot"], "final_visible_photo_pixels": count, "actual_visible_theme_fraction": fraction})
        pixels = array[visible & theme]
        if len(pixels): groups.setdefault(row["source_sha256"], []).append(pixels[::max(1, len(pixels)//4096)].astype(float))
    color = None
    if groups:
        medoids, pooled = [], []
        for entries in groups.values():
            values = np.concatenate(entries); median = np.median(values, 0)
            medoids.append(values[np.argmin(((values-median)**2).sum(1))]); pooled.append(values)
        median = np.median(medoids, 0); values = np.concatenate(pooled)
        color = tuple(values[np.argmin(((values-median)**2).sum(1))].astype(int).tolist())
    noncard = owner != -2
    coverage = float((owner >= 0).sum()/max(1, noncard.sum()))
    return image, metrics, consumed, coverage, color


def _draw_card(image, manifest, color, reference):
    card = manifest["layout"]["card"]; draw = ImageDraw.Draw(image)
    draw.rounded_rectangle((card["x"], card["y"], card["x"]+card["width"]-1, card["y"]+card["height"]-1), radius=card["cornerRadius"], fill="white")
    block = card["sampleColor"]; hex_color = "#"+"".join(f"{c:02X}" for c in color)
    draw.rounded_rectangle((block["x"], block["y"], block["x"]+block["width"]-1, block["y"]+block["height"]-1), radius=block.get("cornerRadius", 12), fill=color)
    titles = [a for a in manifest["assets"] if a["kind"] == "title"]
    if titles:
        asset = titles[0]; title = _bound_png(Path(manifest["_output"]), asset, "path", "sha256")
        image.paste(title, tuple(asset["position"]), title)
    else: draw.text(tuple(card.get("title_position", [609, 1443])), "PANTONE", fill="black", font=core._font(60, manifest["options"]), anchor="lt")
    label = "PMS "+reference["match_code"] if reference else "PMS —"
    for text, pos in ((label, card.get("label_position", [609, 1519])), (hex_color, card.get("hex_position", [609, 1575]))):
        size = 40; font = core._font(size, manifest["options"])
        while draw.textbbox((0, 0), text, font=font)[2] > block["width"] and size > 12:
            size -= 1; font = core._font(size, manifest["options"])
        draw.text(tuple(pos), text, fill="black", font=font, anchor="lt")
    return hex_color


def compose_current_run(output_dir, pantone_reference=None):
    output = Path(output_dir).resolve(); manifest = json.loads((output/"selection.json").read_text())
    if str(manifest.get("version", "")).startswith("colorwalk-photo-few-"):
        from photo_fallback import compose_current_run as compose_few
        return compose_few(output, pantone_reference)
    image, metrics, consumed, coverage, color = _compose_photos(output, manifest)
    if color is None: raise EngineError("actual_visible_theme_color_missing")
    if coverage < manifest["options"]["minimum_photo_coverage"]: raise EngineError("photo_coverage_below_canonical_layout")
    hex_color = "#"+"".join(f"{c:02X}" for c in color)
    if pantone_reference and (pantone_reference.get("input_hex") != hex_color or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 .-]{0,55} C", pantone_reference.get("match_code", ""))):
        raise EngineError("pms_reference_not_bound_to_actual_hex")
    manifest["_output"] = str(output); _draw_card(image, manifest, color, pantone_reference)
    path = output/"composition.png"; image.save(path, format="PNG")
    result = {"path": path.name, "composition_path": str(path), "sha256": core._sha(path.read_bytes()), "consumed": consumed,
              "coverage_excluding_card": coverage, "per_slot_final_metrics": metrics, "representative_hex": hex_color,
              "representative_algorithm": "equal_original_final_visible_RGB_median_nearest_actual_theme_pixel",
              "pantone_reference": pantone_reference, "pantone_status": "external_reference_matched" if pantone_reference else "pending_lookup"}
    report_path = output/"run-report.json"
    if report_path.exists():
        report = json.loads(report_path.read_text()); report.update(composition=result, composition_path=str(path), representative_hex=hex_color)
        core._write(report_path, report)
    return result


def run_engine(records, layout, out, theme="blue", options=None):
    started = time.monotonic(); cfg = _config(options)
    if theme not in ("blue", "yellow", "auto"): raise EngineError("unsupported_photo_theme")
    doc = _layout(layout); output = Path(out).resolve(); output.mkdir(parents=True, exist_ok=True)
    if any(output.iterdir()): raise EngineError("output_directory_must_be_fresh")
    prep = {key: cfg[key] for key in core.DEFAULTS}; photos, pending, excluded, duplicates = core._prepare(records, prep)
    theme_info = {"policy": "explicit", "chosen": theme}
    if theme == "auto": theme, theme_info = core.choose_theme(photos, cfg)
    cfg["theme_color"] = theme; run_id = cfg.get("run_id") or uuid.uuid4().hex
    theme_count = sum(float(core._theme_mask(p["analysis"], theme, cfg).mean()) >= cfg["availability_min_theme_fraction"] for p in photos)
    if len(photos) < 10 or (theme_count < 10 and not pending and not cfg["input_has_pending"]):
        from photo_fallback import run_few
        return run_few(records, layout, output, theme=theme, options=cfg, prepared=(photos, pending, excluded, duplicates))
    assets = _stage_assets(doc, output); edges, owner, masks, quality_complete = _candidate_edges(photos, doc, cfg, theme)
    report = {"version": VERSION, "run_id": run_id, "status": "selecting", "theme_color": theme, "theme_selection": theme_info,
              "input_count": len(records), "eligible_resource_count": len(photos), "theme_qualified_resource_count": theme_count,
              "all_candidate_ids": [p["image_id"] for p in photos], "no_candidate_truncation": True,
              "pending": pending, "excluded": excluded, "duplicates": duplicates, "options": cfg,
              "layout_kind": "figma_967_6078_ten_rgb_photos", "layout": {k: v for k, v in doc.items() if k != "asset_root"},
              "foreground_segmentation_enabled": False, "foreground_model_calls": 0, "external_model_api_calls": 0,
              "network_calls_in_engine": 0, "raw_quality_tiebreak_applied": quality_complete,
              "canonical_uncovered_photo_pixels": int((owner == -1).sum()),
              "subject_policy": "face/attention placement soft; unrecoverable face highlights excluded before matching",
              "invisible_fill_policy": "same_ROI_edge_RGB_only_where_final_owner_is_invisible",
              "rounds": []}
    banned = set()
    for attempt in range(1, cfg["max_refine_rounds"]+1):
        solved = core._solve(edges, banned=banned)
        if solved is None:
            report.update(status="incomplete", reason="no_ten_distinct_photo_matching", selection=[], selected=[], processed=[], processing_manifest=[])
            break
        chosen = solved[1]; selected = _process(chosen, photos, doc, output, cfg, run_id, attempt)
        manifest = {"version": VERSION, "run_id": run_id, "theme_color": theme,
                    "layout": report["layout"], "options": cfg, "assets": assets, "selected": selected}
        core._write(output/"selection.json", manifest)
        _, metrics, _, coverage, color = _compose_photos(output, manifest)
        failures = [i for i, m in enumerate(metrics) if not m["final_visible_photo_pixels"] or m["actual_visible_theme_fraction"] < cfg["min_visible_theme_fraction"]]
        report["rounds"].append({"round": attempt, "selected_ids": [r["image_id"] for r in selected], "failed_slot_indices": failures})
        if not failures and color is not None and coverage >= cfg["minimum_photo_coverage"]:
            processed = [{k: r[k] for k in ("slot", "image_id", "run_id", "source_sha256", "original_sha256", "processed_path", "processed_sha256", "processed_size", "processed_mode")} for r in selected]
            report.update(status="rendered", selection=selected, selected=selected, processed=processed, processing_manifest=processed,
                          selected_slot_count=10, distinct_original_count=10)
            core._write(output/"run-report.json", report); composition = compose_current_run(output)
            report.update(composition=composition, composition_path=composition["composition_path"], representative_hex=composition["representative_hex"], coverage_excluding_card=coverage)
            active = {r["processed_path"] for r in selected}
            for file in (output/"processed").glob("*.png"):
                if file.relative_to(output).as_posix() not in active: file.unlink()
            break
        for si in failures:
            edge = chosen[si]; pi = edge["photo_index"]
            ri = next(index for index, value in enumerate(edges[si][pi]) if value is edge)
            banned.add((si, pi, ri))
    else:
        report.update(status="incomplete", reason="bounded_visible_color_refinement_exhausted", selection=[], selected=[], processed=[], processing_manifest=[])
    if report["status"] != "rendered" and (output/"selection.json").exists(): (output/"selection.json").unlink()
    report["elapsed_seconds"] = round(time.monotonic()-started, 3); core._write(output/"run-report.json", report)
    return report
