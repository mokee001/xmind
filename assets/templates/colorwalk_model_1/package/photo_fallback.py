"""Current RGB-only few-photo paths for the 967:6078 ten-slot template.

The complete known pool is screened for the requested theme before any reflow.
Ten theme-qualified originals remain the standard engine's responsibility.
For five to nine originals, disjoint local reuse is tried before dense reflow.
All numeric preferences are experimental; originals are never modified.
"""
from __future__ import annotations

import copy
import itertools
import json
import math
from pathlib import Path
import re
import time
import uuid

import numpy as np
from PIL import Image, ImageDraw, ImageEnhance
from exposure import apply_exposure

import engine as core

EngineError = core.EngineError
VERSION = "colorwalk-photo-few-0.8.3-experimental"


def _config(options):
    import photo_engine as photo
    cfg = photo._config(options)
    cfg.setdefault("availability_min_theme_fraction", .06)
    cfg.setdefault("minimum_photo_coverage", .999)
    for key in ("availability_min_theme_fraction", "minimum_photo_coverage"):
        if type(cfg[key]) not in (int, float) or not math.isfinite(cfg[key]) or not 0 < cfg[key] <= 1:
            raise EngineError("invalid_few_photo_threshold", key)
    if (type(cfg["reuse_max_occurrences"]) is not int or not 1 <= cfg["reuse_max_occurrences"] <= 2
            or not 0 <= cfg["reuse_overlap_max"] <= .30):
        raise EngineError("invalid_few_photo_reuse_bounds")
    return cfg


def _source_count(records):
    values = set()
    for record in records:
        if not isinstance(record, dict): raise EngineError("invalid_photo_record")
        digest = record.get("original_sha256", record.get("source_sha256"))
        if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
            raise EngineError("few_photo_source_count_unknown")
        values.add(digest)
    return len(values)


def _row_groups(count):
    for boundaries in range(1 << (count-1)):
        groups, start = [], 0
        for index in range(count-1):
            if boundaries & (1 << index): groups.append((start, index+1)); start = index+1
        groups.append((start, count))
        yield groups


def _orders(photos):
    count = len(photos)
    if count <= 4:
        yield from itertools.permutations(range(count)); return
    orders = [tuple(range(count)), tuple(sorted(range(count), key=lambda i: photos[i]["size"][0]/photos[i]["size"][1]))]
    seen = set()
    for order in orders:
        for sequence in (order, order[::-1]):
            for offset in range(count):
                candidate = sequence[offset:]+sequence[:offset]
                if candidate not in seen: seen.add(candidate); yield candidate


def _dense_layout(photos, document):
    """Aspect-adaptive rows partition every canvas pixel without margins."""
    doc = copy.deepcopy(document); width, height = doc["canvas"]["width"], doc["canvas"]["height"]
    best = None
    for order in _orders(photos):
        aspects = [photos[i]["size"][0]/photos[i]["size"][1] for i in order]
        for groups in _row_groups(len(photos)):
            ideal = [width/sum(aspects[a:b]) for a, b in groups]; total = sum(ideal)
            minimum = min(min(width*aspects[i]/sum(aspects[a:b]), height*ideal[j]/total)
                          for j, (a, b) in enumerate(groups) for i in range(a, b))
            objective = (abs(math.log(total/height))+max(0, .12-minimum/min(width, height))*.8,
                         len(groups), order, groups)
            if best is None or objective < best[0]: best = objective, order, groups, ideal
    _, order, groups, ideal = best
    slots, photo_order, y = [], [], 0
    for row_index, (a, b) in enumerate(groups):
        bottom = height if row_index == len(groups)-1 else round(height*sum(ideal[:row_index+1])/sum(ideal))
        aspects = [photos[order[i]]["size"][0]/photos[order[i]]["size"][1] for i in range(a, b)]; x = 0
        for local, index in enumerate(range(a, b)):
            right = width if index == b-1 else round(width*sum(aspects[:local+1])/sum(aspects))
            if min(right-x, bottom-y) < 1: raise EngineError("few_photo_tile_too_small")
            slots.append({"name": f"few{len(slots)+1:02d}", "x": x, "y": y, "width": right-x,
                          "height": bottom-y, "paintOrder": len(slots), "rotation": 0,
                          "shape": "rectangle", "fit_mode": "cover", "role": "photo"})
            photo_order.append(order[index]); x = right
        y = bottom
    doc["slots"] = slots
    return doc, photo_order


def _soft_regions(photo, footprint):
    scores = []
    for kind in ("faces", "animals", "attention"):
        boxes = photo["native"][kind]
        values = [min(1., sum(core._intersection(rect, box) for rect in footprint)/core._area([box])) for box in boxes]
        scores.append(sum(values)/len(values) if values else 1.)
    partial = sum(.05 < sum(core._intersection(rect, box) for rect in footprint)/core._area([box]) < .90
                  for box in photo["native"]["faces"])
    return scores, partial


def _candidates(photo, pi, slot, si, visible, theme, cfg, threshold):
    rectangles = core._mask_rectangles(visible)
    if not rectangles: return []
    size = cfg.get("score_sample_size", 64)
    sampled = np.asarray(Image.fromarray(visible).resize((size, size), Image.Resampling.NEAREST)) > 0
    if not sampled.any(): return []
    width, height = photo["size"]; aw, ah = photo["analysis"].size; choices = []
    for roi, zoom in core._rois(photo, slot, rectangles, cfg):
        if max(slot["width"]/(roi[2]-roi[0]), slot["height"]/(roi[3]-roi[1])) > cfg["max_upscale"]: continue
        patch = photo["analysis"].resize((size, size), Image.Resampling.BILINEAR,
                    box=(roi[0]/width*aw, roi[1]/height*ah, roi[2]/width*aw, roi[3]/height*ah))
        fraction = float(core._theme_mask(patch, theme, cfg)[sampled].mean())
        if fraction+1e-10 < threshold: continue
        footprint = core._footprint(roi, slot, rectangles, photo["size"])
        scores, partial = _soft_regions(photo, footprint)
        values = np.asarray(patch, dtype=np.float32)
        fingerprint = values.copy(); fingerprint[~sampled] = values[sampled].mean(axis=0)
        texture = float(values[sampled].std(axis=0).max())
        context = core._area(footprint)
        score = .65*fraction+.15*scores[0]+.04*scores[1]+.02*scores[2]+.10*min(1, context)+.04/zoom-.12*partial
        score -= float((photo.get("exposure_adjustment") or {}).get("quality_penalty", 0))
        choices.append({"slot_index": si, "photo_index": pi, "roi": roi, "zoom": zoom,
                        "score": round(score*1_000_000), "footprint": footprint,
                        "fingerprint": np.asarray(Image.fromarray(fingerprint.astype(np.uint8)).resize((16, 16)), dtype=np.float32),
                        "visible_texture_std": texture, "estimated_visible_theme_fraction": fraction,
                        "source_context_fraction": context,
                        "readability_soft_metrics": {"face_retention": scores[0], "animal_retention": scores[1],
                                                     "attention_retention": scores[2], "partial_face_count": partial}})
    choices.sort(key=lambda edge: (-edge["score"], edge["roi"]))
    return choices


def _local_reuse(photos, doc, theme, cfg):
    _, visible = core.make_visibility(doc["canvas"], doc["slots"], doc["card"])
    if any(not np.any(region) for region in visible):
        return None, {"attempted": True, "reason": "canonical_slot_structurally_hidden"}
    edges = [[_candidates(photo, pi, slot, si, region, theme, cfg, cfg["min_visible_theme_fraction"])
              for pi, photo in enumerate(photos)] for si, (slot, region) in enumerate(zip(doc["slots"], visible))]
    chosen, search = core._solve_reuse(edges, cfg)
    search.update(attempted=True, max_occurrences=cfg["reuse_max_occurrences"], overlap_max=cfg["reuse_overlap_max"],
                  parameters_status="experimental_working_defaults_not_permanent_policy")
    if not chosen:
        search["reason"] = "no_compatible_distinct_local_assignment"; return None, search
    if len({edge["photo_index"] for edge in chosen}) != len(photos):
        search["reason"] = "reuse_would_discard_a_theme_qualified_source"; return None, search
    pairs = []
    for pi, photo in enumerate(photos):
        group = [edge for edge in chosen if edge["photo_index"] == pi]
        if len(group) == 2:
            _, evidence = core._region_pair(*group, cfg)
            pairs.append({"image_id": photo["image_id"], "slots": [doc["slots"][edge["slot_index"]]["name"] for edge in group], **evidence})
    search.update(succeeded=True, pairs=pairs)
    return chosen, search


def _process(photos, chosen, doc, output, cfg, run_id):
    directory = output/"processed"; directory.mkdir(exist_ok=True); selected = []
    for index, (slot, edge) in enumerate(zip(doc["slots"], chosen)):
        photo = photos[edge["photo_index"]]; source_path = Path(photo["path"])
        if core._sha(source_path.read_bytes()) != photo["render_sha256"]: raise EngineError("render_changed_before_processing")
        if photo.get("source_path") and core._sha(Path(photo["source_path"]).read_bytes()) != photo["original_sha256"]:
            raise EngineError("original_changed_before_processing")
        source = core._open_rgb(source_path)
        if source.size != photo["size"]: raise EngineError("render_dimensions_changed")
        tile = source.transform((slot["width"], slot["height"]), Image.Transform.EXTENT, edge["roi"], Image.Resampling.BICUBIC)
        tile = apply_exposure(tile, photo.get("exposure_adjustment"))
        tile = ImageEnhance.Color(tile).enhance(cfg["saturation_factor"]).convert("RGB")
        path = directory/f"photo-{index+1:02d}-{run_id}.png"; tile.save(path, format="PNG")
        selected.append({"slot": slot["name"], "slot_index": index, "role": "photo", "image_id": photo["image_id"], "run_id": run_id,
                         "source_sha256": photo["original_sha256"], "original_sha256": photo["original_sha256"],
                         "render_sha256": photo["render_sha256"], "source_oriented_size": list(photo["size"]),
                         "source_analysis_theme_fraction": photo["source_analysis_theme_fraction"],
                         "processed_path": path.relative_to(output).as_posix(), "processed_sha256": core._sha(path.read_bytes()),
                         "processed_size": list(tile.size), "processed_mode": "RGB", "pixel_mode": "RGB", "photo_is_opaque": True,
                         "geometry": {key: slot[key] for key in ("x", "y", "width", "height", "paintOrder")},
                         "roi_source_pixels": list(edge["roi"]), "extra_crop_zoom": edge["zoom"],
                         "saturation_factor": cfg["saturation_factor"], "raw_quality_scores": photo["quality_scores"],
                         "exposure_adjustment": photo.get("exposure_adjustment"),
                         "estimated_visible_theme_fraction": edge["estimated_visible_theme_fraction"],
                         "readability_soft_metrics": edge["readability_soft_metrics"]})
    return selected


def _draw_static_card(image, manifest, color=None, hex_color=None, pantone_reference=None):
    import photo_engine as photo
    card = manifest["layout"]["card"]; draw = ImageDraw.Draw(image)
    draw.rounded_rectangle((card["x"], card["y"], card["x"]+card["width"]-1, card["y"]+card["height"]-1), radius=card["cornerRadius"], fill="white")
    block = card["sampleColor"]
    if color is not None:
        draw.rounded_rectangle((block["x"], block["y"], block["x"]+block["width"]-1, block["y"]+block["height"]-1),
                               radius=block.get("cornerRadius", 12), fill=tuple(map(int, color)))
    for asset in manifest["assets"]:
        title = photo._bound_png(Path(manifest["output_root"]), asset, "path", "sha256")
        if title.mode == "RGBA": image.paste(title, tuple(asset["position"]), title.getchannel("A"))
        else: image.paste(title.convert("RGB"), tuple(asset["position"]))
    draw = ImageDraw.Draw(image)
    if not any(asset["kind"] == "title" for asset in manifest["assets"]):
        draw.text(tuple(card.get("title_position", [609, 1443])), "PANTONE", fill="black", font=core._font(60, manifest["options"]), anchor="lt")
    if color is None:
        font = core._font(max(12, min(36, block["width"]//10)), manifest["options"], prefer_cjk=True)
        draw.text((block["x"]+block["width"]//2, block["y"]+block["height"]//2), "暂无可用照片", fill="#777777", font=font, anchor="mm")
        return
    label = "PMS "+pantone_reference["match_code"] if pantone_reference else "PMS —"
    for text, position in ((label, card.get("label_position", [609, 1519])), (hex_color, card.get("hex_position", [609, 1575]))):
        size = 40; font = core._font(size, manifest["options"])
        while draw.textbbox((0, 0), text, font=font)[2] > block["width"] and size > 12:
            size -= 1; font = core._font(size, manifest["options"])
        draw.text(tuple(position), text, fill="black", font=font, anchor="lt")


def compose_current_run(output_dir, pantone_reference=None):
    """Consume only this run's bound opaque RGB photos and fixed title PNG."""
    import photo_engine as photo
    output = Path(output_dir).resolve(); manifest_path = output/"selection.json"
    if manifest_path.is_symlink(): raise EngineError("selection_symlink_not_allowed")
    manifest = json.loads(manifest_path.read_text()); manifest["output_root"] = str(output)
    if manifest.get("status") == "no_photos":
        if pantone_reference is not None: raise EngineError("empty_photo_pool_has_no_pantone_reference")
        canvas = manifest["layout"]["canvas"]
        image = Image.new("RGB", (canvas["width"], canvas["height"]), "white")
        metrics, consumed, coverage, color = [], [], None, None
    else:
        image, metrics, consumed, coverage, color = photo._compose_photos(output, manifest)
        minimum = 1.0 if manifest["layout_kind"] == "independent_experimental_dense_mosaic" else manifest["options"]["minimum_photo_coverage"]
        if coverage+1e-10 < minimum: raise EngineError("few_photo_has_unapproved_photo_gaps")
        if color is None: raise EngineError("few_photo_actual_visible_theme_missing")
        if any(metric["actual_visible_theme_fraction"]+1e-10 < manifest["options"]["availability_min_theme_fraction"] for metric in metrics):
            raise EngineError("few_photo_final_theme_fraction_below_threshold")
    hex_color = "#"+"".join(f"{int(c):02X}" for c in color) if color is not None else None
    if pantone_reference and (pantone_reference.get("input_hex") != hex_color or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 .-]{0,55} C", pantone_reference.get("match_code", ""))):
        raise EngineError("photo_pms_not_bound_to_actual_hex")
    _draw_static_card(image, manifest, color, hex_color, pantone_reference)
    path = output/"composition.png"; image.convert("RGB").save(path, format="PNG")
    result = {"composition_path": str(path), "path": path.name, "sha256": core._sha(path.read_bytes()), "consumed": consumed,
              "coverage_excluding_card": coverage, "per_slot_final_metrics": metrics, "representative_hex": hex_color,
              "representative_algorithm": "equal_original_grouped_final_visible_RGB_theme_pixel",
              "pantone_reference": pantone_reference, "pantone_status": "not_applicable_no_photos" if color is None else "external_reference_matched" if pantone_reference else "pending_lookup"}
    report_path = output/"run-report.json"
    if report_path.exists():
        report = json.loads(report_path.read_text()); report.update(composition=result, composition_path=str(path), representative_hex=hex_color)
        core._write(report_path, report)
    return result


def _finish(output, report):
    try:
        result = compose_current_run(output)
    except EngineError as error:
        if error.category not in {"few_photo_actual_visible_theme_missing", "few_photo_final_theme_fraction_below_threshold"}: raise
        report.update(status="incomplete", reason=error.category, representative_hex=None)
        (output/"selection.json").unlink(missing_ok=True)
        return
    report.update(composition=result, composition_path=result["composition_path"], representative_hex=result["representative_hex"],
                  coverage_excluding_card=result["coverage_excluding_card"])


def run_few(photo_records, layout_doc, output_dir, theme="blue", options=None, prepared=None):
    """Use the complete known input pool; never pass a failed-match shortlist."""
    start = time.monotonic(); records = list(photo_records); cfg = _config(options)
    if theme not in ("blue", "yellow", "auto"): raise EngineError("unsupported_photo_theme")
    theme = "blue" if theme == "auto" else theme; cfg["theme_color"] = theme
    canvas, slots, card = core._layout(layout_doc)
    canonical = {**copy.deepcopy(layout_doc), "canvas": canvas, "slots": slots, "card": card}
    count = _source_count(records); run_id = cfg.get("run_id") or uuid.uuid4().hex
    output = Path(output_dir).resolve(); output.mkdir(parents=True, exist_ok=True)
    if any(output.iterdir()): raise EngineError("photo_output_directory_must_be_fresh")
    known, pending, excluded, duplicates = prepared if prepared is not None else core._prepare(records, {key: cfg[key] for key in core.DEFAULTS})
    quality_excluded_all = (bool(records) and not known and not pending and bool(excluded)
        and all(row.get("reason") == "unrecoverable_face_highlights" for row in excluded)
        and {row.get("image_id") for row in records} ==
            {row.get("image_id") for row in excluded+duplicates})
    original_by_id = {record.get("image_id"): record for record in records}
    photos, assessments, theme_excluded = [], [], []
    for source in known:
        record = original_by_id.get(source["image_id"])
        if (record is None or source["original_sha256"] != record.get("original_sha256", record.get("source_sha256"))
                or source["render_sha256"] != record.get("render_sha256")):
            raise EngineError("few_photo_prepared_pool_identity_mismatch")
        fraction = float(core._theme_mask(source["analysis"], theme, cfg).mean())
        item = {"image_id": source["image_id"], "actual_analysis_theme_fraction": fraction,
                "minimum_theme_fraction": cfg["availability_min_theme_fraction"], "theme_color": theme}
        assessments.append(item)
        if fraction+1e-10 < cfg["availability_min_theme_fraction"]:
            theme_excluded.append({**item, "reason": "below_few_photo_theme_fraction"})
        else: photos.append({**source, "source_analysis_theme_fraction": fraction})
    report = {"version": VERSION, "run_id": run_id, "status": "incomplete", "theme_color": theme,
              "input_count": len(records), "complete_source_pool_count": count, "eligible_resource_count": len(known),
              "admitted_original_count": len({r.get("original_sha256", r.get("source_sha256")) for r in records
                                               if core._state(r.get("admission", r.get("model_admission"))) in ("pass", "passed")
                                               and core._state(r.get("local_privacy")) in ("pass", "passed")}),
              "theme_qualified_resource_count": len(photos), "theme_assessments": assessments, "theme_excluded": theme_excluded,
              "pending": pending, "excluded": list(excluded)+theme_excluded, "duplicates": duplicates,
              "selection": [], "selected": [], "processed": [], "processing_manifest": [],
              "external_model_api_calls": 0, "paid_model_calls": 0, "network_calls_in_engine": 0,
              "foreground_segmentation_enabled": False, "foreground_model_calls": 0,
              "options": cfg, "all_candidate_ids": [photo["image_id"] for photo in known],
              "theme_qualified_candidate_ids": [photo["image_id"] for photo in photos], "no_candidate_truncation": True,
              "attention_policy": "soft_preference_no_95percent_gate", "reflow_performed": False,
              "layout_kind": "independent_experimental_dense_mosaic", "photo_processing": "current_RGB_quality_gate_exposure_smartcrop_saturation"}
    if pending or cfg["input_has_pending"]:
        report["reason"] = "source_availability_unknown_or_pending"
    elif len(photos) >= 10:
        report["reason"] = "few_photo_fallback_requires_known_theme_pool_below_ten"
    elif records and not known and not quality_excluded_all:
        report["reason"] = "no_eligible_known_resources_not_a_zero_photo_pool"
    else:
        import photo_engine as photo
        assets = photo._stage_assets(canonical, output)
        if not photos:
            doc = {**canonical, "slots": []}; selected = []
            report.update(status="no_photos", reason="confirmed_empty_source_pool" if not records else "confirmed_no_exposure_eligible_photos" if quality_excluded_all else "confirmed_no_theme_qualified_photos",
                          layout_kind="confirmed_empty_static_poster", empty_state="暂无可用照片")
        else:
            chosen = None
            reuse = {"attempted": False, "reason": "max_two_occurrences_cannot_supply_ten_slots"}
            if len(photos) >= 5: chosen, reuse = _local_reuse(photos, canonical, theme, cfg)
            report["same_source_reuse"] = reuse
            if chosen:
                doc = canonical; report["layout_kind"] = "figma_ten_slot_bounded_local_reuse"
            else:
                doc, order = _dense_layout(photos, canonical)
                _, visible = core.make_visibility(doc["canvas"], doc["slots"], doc["card"])
                chosen = []
                for si, (slot, pi, region) in enumerate(zip(doc["slots"], order, visible)):
                    candidates = _candidates(photos[pi], pi, slot, si, region, theme, cfg, cfg["availability_min_theme_fraction"])
                    if not candidates: break
                    chosen.append(candidates[0])
                report["reflow_performed"] = True
                if len(chosen) != len(doc["slots"]):
                    report["reason"] = "no_theme_preserving_dense_crop"
                    report["elapsed_seconds"] = round(time.monotonic()-start, 3)
                    core._write(output/"run-report.json", report); return report
            selected = _process(photos, chosen, doc, output, cfg, run_id)
            processed = [{key: row[key] for key in ("slot", "image_id", "run_id", "source_sha256", "original_sha256", "processed_path", "processed_sha256", "processed_size", "processed_mode", "pixel_mode")} for row in selected]
            report.update(status="rendered", selected=selected, selection=selected, processed=processed, processing_manifest=processed,
                          distinct_original_count=len({row["original_sha256"] for row in selected}), selected_slot_count=len(selected))
        manifest = {"version": VERSION, "run_id": run_id, "status": report["status"], "theme_color": theme,
                    "layout": {key: value for key, value in doc.items() if key != "asset_root"}, "layout_kind": report["layout_kind"],
                    "options": cfg, "assets": assets, "selected": selected}
        report["layout"] = manifest["layout"]
        core._write(output/"selection.json", manifest); core._write(output/"run-report.json", report)
        _finish(output, report)
    report["elapsed_seconds"] = round(time.monotonic()-start, 3)
    core._write(output/"run-report.json", report)
    return report
