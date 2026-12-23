"""v0.3 selector: slot preference, quality, diversity, then same-pet preference.

Input facts are evidence supplied by the caller, not an offline pet recognizer.
Candidate pools are deliberately bounded to small samples; broad-library
clustering and production-scale optimization remain integration work.
"""

import itertools
import math
import random
import secrets
from functools import cache

SLOTS = {"photo_1", "photo_2", "photo_3", "photo_4", "photo_5"}
METRICS = {
    "slot_preference_hits",
    "quality_complete_count",
    "quality_coverage_sum",
    "quality_known_sum",
    "pose_diversity",
    "same_pet_group_size",
}
EDGES = ("top", "right", "bottom", "left")


def matrix(p, t):
    x, y = p
    return (
        t["m00"] * x + t["m01"] * y + t["m02"],
        t["m10"] * x + t["m11"] * y + t["m12"],
    )


def line_inside(a, b, W, H):
    x, y = a
    dx = b[0] - x
    dy = b[1] - y
    lo, hi = 0.0, 1.0
    for p, q in [
        (-dx, x - 0.01),
        (dx, W - 0.01 - x),
        (-dy, y - 0.01),
        (dy, H - 0.01 - y),
    ]:
        if abs(p) < 1e-10:
            if q < 0:
                return False
        else:
            r = q / p
            if p < 0:
                lo = max(lo, r)
            else:
                hi = min(hi, r)
    return lo <= hi


def valid_box(box):
    if not isinstance(box, (list, tuple)) or len(box) != 4:
        return False
    if not all(type(v) in (float, int) and 0 <= v <= 1 for v in box):
        return False
    x, y, width, height = box
    return width > 0 and height > 0 and x + width <= 1 and y + height <= 1


def known_hard(p):
    return (
        p.get("admission") in ("pass", "exclude")
        and isinstance(p.get("face_complete"), bool)
        and isinstance(p.get("cut_edges"), dict)
        and all(isinstance(p["cut_edges"].get(e), bool) for e in EDGES)
        and valid_box(p.get("face_bbox"))
        and valid_box(p.get("target_bbox"))
    )


def placement(p, s, canvas):
    w, h = p["preview_size"]
    x, y, bw, bh = p["target_bbox"]
    x *= w
    y *= h
    bw *= w
    bh *= h
    media = p.get("media")
    if media:
        w, h = media["source_size"]
        x, y, x2, y2 = media["alpha_bbox"]
        bw, bh = x2 - x, y2 - y
    if min(w, h, bw, bh) <= 0:
        raise ValueError("invalid_photo_geometry")
    rr = s["subject_target_local_rect"]
    scale = min(rr[2] / bw, rr[3] / bh)
    tw, th = bw * scale, bh * scale
    lx, ly = rr[0] + (rr[2] - tw) / 2, rr[1] + (rr[3] - th) / 2
    t = s["transform"]
    W, H = canvas
    corners = [
        matrix(v, t)
        for v in [(lx, ly), (lx + tw, ly), (lx + tw, ly + th), (lx, ly + th)]
    ]
    for edge, (a, b) in zip(EDGES, [(0, 1), (1, 2), (2, 3), (3, 0)]):
        if p["cut_edges"][edge] and line_inside(corners[a], corners[b], W, H):
            return False
    fx, fy, fw, fh = p["face_bbox"]
    for px, py in [
        (fx * w, fy * h),
        ((fx + fw) * w, fy * h),
        ((fx + fw) * w, (fy + fh) * h),
        (fx * w, (fy + fh) * h),
    ]:
        gx, gy = matrix((lx + (px - x) * scale, ly + (py - y) * scale), t)
        if not (0 <= gx <= W and 0 <= gy <= H):
            return False
    return True


def quality(p, weights):
    values = {
        k: float(v) for k, v in (p.get("scores") or {}).items() if k in weights and v is not None
    }
    if any(not math.isfinite(v) or not 0 <= v <= 5 for v in values.values()):
        raise ValueError("invalid_score")
    coverage = sum(weights[k] for k in values)
    score = (
        100 * sum(weights[k] * v / 5 for k, v in values.items()) / coverage
        if coverage
        else None
    )
    return len(values) == len(weights), coverage, score


def solve(cfg, facts, seed=None):
    base = {
        "config_version": cfg["version"],
        "assignments": {},
        "needs_processing": False,
    }
    upstream = facts.get("upstream_state", "pending")
    if upstream != "ok":
        return dict(
            base,
            state="cancelled"
            if upstream == "cancelled"
            else "failed"
            if upstream == "failed"
            else "pending",
            reason="upstream_" + upstream,
        )
    photos = {p["image_id"]: p for p in facts["photos"]}
    if len(photos) != len(facts["photos"]):
        raise ValueError("duplicate_candidate_id")
    rules = cfg["selection"]
    if len(photos) > rules["max_candidates"]:
        raise ValueError("prototype_candidate_limit")
    subset = facts.get("allow_confirmed_subset") is True
    empty_state = "no_eligible" if subset else "background"
    if not photos:
        return dict(base, state=empty_state, reason="known_empty_input")
    slots = {s["name"]: s for s in cfg["layers"] if s["kind"] == "photo"}
    pref = rules["slot_preferences"]
    order = rules["comparison_order"]
    full_slots = set(rules["full_original_slots"])
    if (
        set(slots) != SLOTS
        or set(pref) != SLOTS
        or set(cfg["fallback_priority"]) != SLOTS
    ):
        raise ValueError("invalid_slot_config")
    if len(order) != len(METRICS) or set(order) != METRICS or not full_slots <= SLOTS:
        raise ValueError("invalid_comparison_config")
    if rules["same_pet"] != "preference" or rules["tie_policy"] != "equivalent":
        raise ValueError("unsupported_v03_selection_mode")
    seed = secrets.randbits(64) if seed is None else seed
    rng = random.Random(seed)
    weights = cfg["quality_weights"]
    priority = cfg["fallback_priority"]
    pending = []
    eligible = {}
    for i, p in photos.items():
        if (p.get("admission") == "exclude" or p.get("processing_status") == "failed"
                or p.get("face_complete") is False):
            for s in slots:
                eligible[i, s] = False
            continue
        hard = known_hard(p) and p.get("processing_status") != "pending"
        if not hard:
            pending.append(i)
        for s, slot in slots.items():
            eligible[i, s] = (
                hard
                and p["admission"] == "pass"
                and p["face_complete"]
                and not (s in full_slots and any(p["cut_edges"].values()))
                and placement(p, slot, cfg["canvas"])
            )
    pairs = {
        frozenset((p["a"], p["b"])): p["same_individual"]
        for p in facts.get("identity_pairs", [])
    }
    confirmation = facts.get("identity_confirmation", {})
    if confirmation.get("source") == "user_explicit_confirmation":
        for a, b in itertools.combinations(confirmation["same_individual_ids"], 2):
            pairs[frozenset((a, b))] = "same"
    active = [i for i in photos if any(eligible[i, s] for s in slots)]

    @cache
    def same_group(ids):
        # A confirmed pairwise clique, never transitive closure of weak similarity.
        members = tuple(ids)
        for size in range(len(members), 1, -1):
            for group in itertools.combinations(members, size):
                if all(
                    pairs.get(frozenset(pair), "unknown") == "same"
                    for pair in itertools.combinations(group, 2)
                ):
                    return size
        return 1 if members else 0

    def compare(ids, ss):
        q = [quality(photos[i], weights) for i in ids]
        metrics = {
            "slot_preference_hits": sum(
                photos[i].get(pref[s]) is True for i, s in zip(ids, ss)
            ),
            "quality_complete_count": sum(x[0] for x in q),
            "quality_coverage_sum": round(sum(x[1] for x in q), 9),
            "quality_known_sum": round(sum(x[2] for x in q if x[2] is not None), 8),
            "pose_diversity": len(
                {
                    photos[i]["pose"]
                    for i in ids
                    if photos[i].get("pose") not in ["unknown", None]
                }
            ),
            "same_pet_group_size": same_group(frozenset(ids)),
        }
        return tuple(metrics[key] for key in order)

    solution = None
    for k in range(5, 0, -1):
        subsets = sorted(
            itertools.combinations(sorted(slots), k),
            key=lambda ss: tuple(int(s in ss) for s in priority),
            reverse=True,
        )
        for ss in subsets:
            best = None
            ties = 0
            for ids in itertools.permutations(active, k):
                if len({photos[i]["source_asset_id"] for i in ids}) != k:
                    continue
                if not all(eligible[i, s] for i, s in zip(ids, ss)):
                    continue
                vector = compare(ids, ss)
                if best is None or vector > best[0]:
                    best = (vector, ids)
                    ties = 1
                elif vector == best[0]:
                    # Equal-ranked plans are equivalent. Sample uniformly; IDs do not rank them.
                    ties += 1
                    if rng.randrange(ties) == 0:
                        best = (vector, ids)
            if best:
                solution = (ss, best, ties)
                break
        if solution:
            break
    if solution is None:
        return dict(
            base,
            state="pending" if pending else empty_state,
            reason="unknown_hard_evidence" if pending else "no_eligible_photos",
            pending_ids=pending,
        )
    ss, (vector, ids), ties = solution
    # Opt in only at the service boundary. Uncertain photos never enter active.
    if len(ss) < 5 and pending and not subset:
        return dict(
            base,
            state="pending",
            reason="insufficient_confirmed_hard_evidence_for_definitive_fallback",
            pending_ids=pending,
        )
    assignments = {}
    for s, i in zip(ss, ids):
        assignments[s] = {
            "photo_id": i,
            "source_asset_id": photos[i]["source_asset_id"],
            "quality": quality(photos[i], weights),
            "preference": pref[s],
            "preference_hit": photos[i].get(pref[s]) is True,
        }
        if photos[i].get("media"):
            assignments[s].update(photos[i]["media"])
    state = "standard" if len(ss) == 5 else "fallback"
    return dict(
        base,
        state=state,
        pending_ids=pending,
        assignments=assignments,
        comparison_vector=vector,
        comparison_metrics=dict(zip(order, vector)),
        identity_used_as="preference_only",
        identity_evidence="user_confirmation" if confirmation else "model_pairs",
        equivalent_plan_count=ties,
        equivalent_sample_seed=seed,
        needs_processing=any("cutout" not in a for a in assignments.values()),
    )
