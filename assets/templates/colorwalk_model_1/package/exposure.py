"""Conservative, source-wide exposure plans for ordinary RGB photographs.

This is deterministic tone processing, not detail reconstruction.  A plan is
estimated once from a source preview and known face boxes.  Every crop of that
source must use the same plan.  White scenery without face evidence is left
alone; neither clipping nor a bright plateau is treated as recoverable detail.
"""
from __future__ import annotations

import copy
import math

import numpy as np
from PIL import Image


VERSION = "colorwalk-face-highlight-exposure-v2"
DEFAULT_OPTIONS = {
    "enabled": True,
    "max_reduction_ev": 0.6,
    "analysis_max_edge": 512,
    "minimum_face_pixels": 256,
    "minimum_face_side": 12,
    "minimum_face_median_luma": 0.82,
    "minimum_face_p90_luma": 0.94,
    "minimum_face_bright_fraction": 0.55,
    "minimum_face_nearwhite_fraction": 0.20,
    "maximum_face_median_saturation": 0.18,
}
DEFAULTS = copy.deepcopy(DEFAULT_OPTIONS)

# Pointwise exposure reduction is strongest below the brightest plateau and
# tapers slightly at the white end.  That increases separation that is already
# present in highlights; it cannot add missing texture.  Shadows remain exact.
LUMA_KNOTS = [0.0, 0.18, 0.45, 0.70, 0.82, 0.94, 1.0]
EV_FRACTIONS = [0.0, 0.0, 0.20, 0.80, 1.0, 0.83, 0.42]

# Selection quality is independent of whether the user enables tone adjustment.
# Brightness alone is insufficient: all conditions below require the existing
# washout evidence plus a large, low-chroma, low-gradient highlight plateau.
QUALITY_GATE = {
    "minimum_face_normalized_area": 0.02,
    "minimum_highlight_level": 0.72,
    "highlight_band_halfwidth": 0.01,
    "maximum_plateau_saturation": 0.18,
    "maximum_neighbor_luma_difference": 0.015,
    "minimum_residual_plateau_fraction": 0.40,
    "maximum_upper_half_luma_span": 0.025,
    "minimum_severe_hard_clip_fraction": 0.15,
}


def resolve_options(options=None):
    """Validate supported controls without modifying caller or defaults."""
    cfg = copy.deepcopy(DEFAULT_OPTIONS)
    if options is not None:
        if not isinstance(options, dict):
            raise ValueError("invalid_exposure_options")
        unknown = set(options)-set(cfg)
        if unknown:
            raise ValueError("unknown_exposure_option: "+sorted(unknown)[0])
        cfg.update(options)
    if type(cfg["enabled"]) is not bool:
        raise ValueError("invalid_exposure_enabled")
    value = cfg["max_reduction_ev"]
    if type(value) not in (int, float) or not math.isfinite(value) or not 0 <= value <= 0.6:
        raise ValueError("exposure_reduction_exceeds_conservative_limit")
    for key in ("analysis_max_edge", "minimum_face_pixels", "minimum_face_side"):
        if type(cfg[key]) is not int or cfg[key] <= 0:
            raise ValueError("invalid_exposure_integer_option")
    for key in ("minimum_face_median_luma", "minimum_face_p90_luma",
                "minimum_face_bright_fraction", "minimum_face_nearwhite_fraction",
                "maximum_face_median_saturation"):
        value = cfg[key]
        if type(value) not in (int, float) or not math.isfinite(value) or not 0 <= value <= 1:
            raise ValueError("invalid_exposure_fraction_option")
    return cfg


def _rgb(image):
    if not isinstance(image, Image.Image) or image.mode != "RGB":
        raise ValueError("exposure_requires_rgb")
    return np.asarray(image, dtype=np.uint8)


def _statistics(values):
    rgb = np.asarray(values, dtype=np.float32).reshape(-1, 3)/255.0
    y = rgb @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
    low, high = rgb.min(axis=1), rgb.max(axis=1)
    saturation = (high-low)/np.maximum(high, 1e-6)
    quantiles = np.quantile(y, [0.1, 0.5, 0.75, 0.9, 0.99])
    return {
        "pixel_count": len(rgb),
        "luma_q10": float(quantiles[0]), "luma_q50": float(quantiles[1]),
        "luma_q75": float(quantiles[2]), "luma_q90": float(quantiles[3]),
        "luma_q99": float(quantiles[4]),
        "bright_fraction": float(np.mean(y >= 0.90)),
        "nearwhite_fraction": float(np.mean(low >= 0.94)),
        "median_saturation": float(np.median(saturation)),
        "two_channel_hard_clip_fraction": float(np.mean((rgb >= 254/255).sum(axis=1) >= 2)),
        "all_channel_hard_clip_fraction": float(np.mean(low >= 254/255)),
        "bright_low_variation_plateau": bool(quantiles[1] >= 0.92 and quantiles[3]-quantiles[1] <= 0.015
                                                and np.mean(low >= 0.94) >= 0.35),
    }


def _remaining_highlight_detail(values):
    """Measure retained highlight variation; this is not a skin/face model.

    The upper-quartile luminance defines a narrow candidate highlight band.
    Only pixels that also have little chroma and little local variation count
    toward the residual plateau.  A smooth but broad gradient is not a large
    constant band, while merely lowering a clipped surface to grey cannot make
    it pass this test.
    """
    rgb = np.asarray(values, dtype=np.float32)/255.0
    y = rgb @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
    low, high = rgb.min(axis=2), rgb.max(axis=2)
    saturation = (high-low)/np.maximum(high, 1e-6)
    q50, q75, q90 = np.quantile(y, [.50, .75, .90])
    gradient = np.zeros_like(y)
    dx, dy = np.abs(np.diff(y, axis=1)), np.abs(np.diff(y, axis=0))
    gradient[:, :-1] = np.maximum(gradient[:, :-1], dx)
    gradient[:, 1:] = np.maximum(gradient[:, 1:], dx)
    gradient[:-1, :] = np.maximum(gradient[:-1, :], dy)
    gradient[1:, :] = np.maximum(gradient[1:, :], dy)
    band = ((np.abs(y-q75) <= QUALITY_GATE["highlight_band_halfwidth"])
            & (y >= QUALITY_GATE["minimum_highlight_level"]))
    low_chroma = saturation <= QUALITY_GATE["maximum_plateau_saturation"]
    low_gradient = gradient <= QUALITY_GATE["maximum_neighbor_luma_difference"]
    plateau = band & low_chroma & low_gradient
    fraction = float(plateau.mean())
    span = float(q90-q50)
    return {
        "highlight_reference_luma_q75": float(q75),
        "highlight_band_fraction": float(band.mean()),
        "highlight_band_median_saturation": float(np.median(saturation[band])) if np.any(band) else None,
        "highlight_band_low_gradient_fraction": float(low_gradient[band].mean()) if np.any(band) else 0.0,
        "residual_low_detail_highlight_plateau_fraction": fraction,
        "upper_half_luma_span_q90_minus_q50": span,
        "large_low_detail_highlight_plateau": bool(
            q75 >= QUALITY_GATE["minimum_highlight_level"]
            and fraction >= QUALITY_GATE["minimum_residual_plateau_fraction"]
            and span <= QUALITY_GATE["maximum_upper_half_luma_span"]),
    }


def estimate_exposure(imageRGB, faces_xyxy=(), labels=None, options=None):
    """Return a JSON-safe source plan. Face coordinates are normalized xyxy.

    ``labels`` is retained in the interface for callers' evidence protocols but
    no semantic category can force a correction.  No reliable face means no
    automatic darkening, which protects ordinary clouds, snow and white walls.
    """
    cfg = resolve_options(options)
    _rgb(imageRGB)
    preview = imageRGB.copy()
    preview.thumbnail((cfg["analysis_max_edge"], cfg["analysis_max_edge"]), Image.Resampling.LANCZOS)
    pixels = np.asarray(preview, dtype=np.uint8)
    global_stats = _statistics(pixels)
    assessments = []
    for box in faces_xyxy or ():
        if not isinstance(box, (list, tuple)) or len(box) != 4:
            raise ValueError("invalid_exposure_face_box")
        if any(type(v) not in (int, float) or not math.isfinite(v) for v in box):
            raise ValueError("invalid_exposure_face_box")
        l, t, r, b = map(float, box)
        if not (0 <= l < r <= 1 and 0 <= t < b <= 1):
            raise ValueError("invalid_exposure_face_box")
        # An inset reduces bright background and dark hair in the box, without
        # inventing a skin mask or using a segmentation model.
        dx, dy = (r-l)*0.08, (b-t)*0.08
        x0, y0 = int((l+dx)*preview.width), int((t+dy)*preview.height)
        x1, y1 = math.ceil((r-dx)*preview.width), math.ceil((b-dy)*preview.height)
        if (min(x1-x0, y1-y0) < cfg["minimum_face_side"]
                or (x1-x0)*(y1-y0) < cfg["minimum_face_pixels"]):
            assessments.append({"box_xyxy": list(box), "status": "too_small_for_reliable_exposure"})
            continue
        stats = _statistics(pixels[y0:y1, x0:x1])
        triggered = (stats["luma_q50"] >= cfg["minimum_face_median_luma"]
                     and stats["luma_q90"] >= cfg["minimum_face_p90_luma"]
                     and stats["bright_fraction"] >= cfg["minimum_face_bright_fraction"]
                     and stats["nearwhite_fraction"] >= cfg["minimum_face_nearwhite_fraction"]
                     and stats["median_saturation"] <= cfg["maximum_face_median_saturation"])
        assessments.append({"box_xyxy": list(box), "analysis_box_pixels": [x0, y0, x1, y1],
                            "face_normalized_area": (r-l)*(b-t),
                            "status": "assessed", "washout_triggered": bool(triggered), **stats})
    triggered = [a for a in assessments if a.get("washout_triggered")]
    severity = max((min(1.0, max(0.0, (a["luma_q50"]-0.82)/0.15,
                                  (a["bright_fraction"]-0.55)/0.40,
                                  (a["nearwhite_fraction"]-0.20)/0.50)) for a in triggered), default=0.0)
    peak = min(float(cfg["max_reduction_ev"]), 0.20+0.40*severity) if triggered and cfg["enabled"] else 0.0
    detail_risk = any(a.get("bright_low_variation_plateau")
                      or a.get("two_channel_hard_clip_fraction", 0) >= 0.03 for a in triggered)
    reason = ("face_highlight_washout" if peak else "disabled" if not cfg["enabled"]
              else "exposure_reduction_limit_zero" if triggered and cfg["max_reduction_ev"] == 0
              else "no_reliable_face_evidence" if not any(a.get("status") == "assessed" for a in assessments)
              else "no_face_washout_trigger")
    plan = {
        "algorithm": VERSION, "status": "corrected" if peak else "unchanged", "applied": bool(peak), "reason": reason,
        "options": cfg,
        "analysis_size": list(preview.size), "statistics_scope": "source_RGB_preview_before_saturation",
        "peak_reduction_ev": peak, "maximum_allowed_reduction_ev": float(cfg["max_reduction_ev"]),
        "luma_knots": list(LUMA_KNOTS), "ev_fractions": list(EV_FRACTIONS),
        "global_before": global_stats, "face_assessments": assessments,
        "possible_existing_highlight_detail_loss": bool(detail_risk),
        "clipped_highlight_detail_restored": False,
        "residual_detail_risk": "bright_plateau_or_clipped_samples" if detail_risk else "not_detected_by_preview",
        "quality_penalty": float(0.12*severity) if peak and detail_risk else 0.0,
        "scene_content_preserved": True, "foreground_model_calls": 0,
    }
    corrected = apply_exposure(preview, plan)
    plan["global_after"] = _statistics(np.asarray(corrected))
    plan["metrics_before"] = copy.deepcopy(global_stats)
    plan["metrics_after"] = copy.deepcopy(plan["global_after"])
    for assessment in assessments:
        if assessment.get("status") == "assessed":
            x0, y0, x1, y1 = assessment["analysis_box_pixels"]
            face_pixels = np.asarray(corrected)[y0:y1, x0:x1]
            assessment["after"] = _statistics(face_pixels)
            detail = _remaining_highlight_detail(face_pixels)
            significant_face = assessment["face_normalized_area"] >= QUALITY_GATE["minimum_face_normalized_area"]
            prior_loss = bool(assessment["washout_triggered"] and (
                assessment["bright_low_variation_plateau"]
                or assessment["two_channel_hard_clip_fraction"] >= QUALITY_GATE["minimum_severe_hard_clip_fraction"]))
            assessment["highlight_detail_review"] = {
                "preexisting_highlight_loss_evidence": prior_loss,
                "significant_face_for_selection_gate": bool(significant_face),
                "selection_excluded": bool(significant_face and prior_loss and detail["large_low_detail_highlight_plateau"]),
                **detail,
            }
    failed = [i for i, assessment in enumerate(assessments)
              if assessment.get("highlight_detail_review", {}).get("selection_excluded")]
    plan["selection_eligible"] = not bool(failed)
    plan["exclusion_reason"] = "unrecoverable_face_highlights" if failed else None
    plan["selection_quality_review"] = {
        "policy": "existing_face_highlight_loss_and_remaining_low_detail_plateau_v1",
        "enabled": True, "independent_of_tone_enabled": True,
        "failed_face_indices": failed, "thresholds": copy.deepcopy(QUALITY_GATE),
        "evaluated_pixels": "same_source_preview_after_requested_tone_adjustment_before_saturation",
    }
    return plan


def apply_exposure(imageRGB, plan=None):
    """Apply one previously estimated plan to any RGB crop of that source."""
    source = _rgb(imageRGB)
    if plan is None:
        return imageRGB.copy()
    if not isinstance(plan, dict) or plan.get("algorithm") != VERSION:
        raise ValueError("unsupported_exposure_plan")
    peak = plan.get("peak_reduction_ev")
    if type(peak) not in (int, float) or not math.isfinite(peak) or not 0 <= peak <= 0.6:
        raise ValueError("invalid_exposure_plan_reduction")
    if plan.get("luma_knots") != LUMA_KNOTS or plan.get("ev_fractions") != EV_FRACTIONS:
        raise ValueError("invalid_exposure_plan_curve")
    if not peak or plan.get("applied") is False or plan.get("status") == "unchanged":
        return imageRGB.copy()
    rgb = source.astype(np.float32)/255.0
    y = rgb @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
    reduction = np.interp(y, LUMA_KNOTS, EV_FRACTIONS).astype(np.float32)*float(peak)
    linear = np.where(rgb <= 0.04045, rgb/12.92, ((rgb+0.055)/1.055)**2.4)
    lower_linear = linear*np.exp2(-float(peak))
    lower_encoded = np.where(lower_linear <= 0.0031308, lower_linear*12.92,
                             1.055*np.power(lower_linear, 1/2.4)-0.055)
    linear *= np.exp2(-reduction)[..., None]
    encoded = np.where(linear <= 0.0031308, linear*12.92, 1.055*np.power(linear, 1/2.4)-0.055)
    values = np.clip(np.rint(encoded*255), 0, 255).astype(np.uint8)
    # Rounding an 8-bit channel down can otherwise exceed the declared EV cap.
    minimum = np.clip(np.ceil(lower_encoded*255-1e-5), 0, 255).astype(np.uint8)
    values = np.maximum(values, minimum)
    values = np.minimum(values, source)
    return Image.fromarray(values)
