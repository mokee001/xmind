"""Daily Life 0.5.15 service adapter. Inputs are iPhone evidence, never paths to open.

Use select inside the caller's album lock. Only commit its returned history
after successful rendering. The report intentionally contains no fingerprints,
local paths, visual signatures, or subject geometry.
"""
from functools import lru_cache
from hashlib import sha256
import json
from pathlib import Path

from . import history as usage, near_duplicates as similarity, solver
from .normalize import need, normalize_native

ID = "dailylife_model_1"
VERSION = "0.5.15"
_VISIBILITY_HASH = "62f9eb4a5f7e9ea4d14ff05f908619c2e2427262140aadf57a1f5e6c84e945f0"


@lru_cache(maxsize=1)
def _visibility():
    # This snapshot includes the original design provenance and all 15 layouts.
    # The phone also verifies the 25 runtime assets against the same release.
    path = Path(__file__).with_name("slot-visibility.json")
    need(path.is_file() and not path.is_symlink(), "daily_visibility_unavailable")
    data = path.read_bytes()
    need(sha256(data).hexdigest() == _VISIBILITY_HASH, "daily_visibility_changed")
    return json.loads(data)


def _history(history):
    if history == {}:
        return usage.empty_snapshot(), {}
    need(type(history) is dict and set(history) == {"usage", "rotation"}, "daily_history_invalid")
    snapshot = usage.validate_snapshot(history["usage"])
    return snapshot, usage.validate_rotation_state(history["rotation"], snapshot)


def _next_history(snapshot, proposal, selected):
    base = usage.validate_rotation_state(proposal, snapshot)
    need(bool(base), "daily_rotation_proposal_missing")
    after = usage.validate_snapshot(snapshot)
    after["generation_count"] += 1
    after["revision"] += 1
    for photo_id in selected:
        after["counts"][photo_id] = after["counts"].get(photo_id, 0) + 1
    return {"usage": usage.validate_snapshot(after), "rotation": base}


def _sources(ids):
    need(type(ids) is list and all(isinstance(i, str) and usage.SHA.fullmatch(i) for i in ids)
         and len(ids) == len(set(ids)), "daily_source_ids_invalid")
    return [{"id": i, "path": i, "sha256": i} for i in ids]


def _evidence(analysis, sources):
    need(type(analysis) is dict, "daily_analysis_invalid")
    native, raw = analysis.get("native"), analysis.get("similarity")
    need(type(native) is dict and native.get("analyzer_version") == VERSION
         and type(native.get("photos")) is list and len(native["photos"]) == len(sources),
         "daily_native_version_or_count_invalid")
    rows = {}
    for row in native["photos"]:
        need(type(row) is dict and isinstance(row.get("id"), str)
             and row["id"] == row.get("path") == row.get("sha256")
             and row.get("source_sha256_verified") is True and row.get("source_unchanged") is True,
             "daily_native_source_binding_invalid")
        need(row.get("status") in ("analyzed", "partial", "pending_medium_risk", "rejected_nonlife_proxy"),
             "daily_native_analysis_error")
        rows[row["id"]] = row
    normalized = normalize_native(native, sources, profile=solver.DEFAULT_PROFILE)
    policy, _ = solver.policy_from(None)
    eligible, skipped = solver.prepare(normalized, policy, profile=solver.DEFAULT_PROFILE)
    need(not any(item["status"] == "error" for item in skipped), "daily_native_evidence_invalid")
    included = {item["sha256"] for item in eligible}
    need(type(raw) is dict and type(raw.get("photos")) is list, "daily_similarity_invalid")
    # iPhone signs admitted photos before the original solver applies its
    # technical/portrait rules. Never let an excluded image link two groups.
    signed = set()
    for item in raw["photos"]:
        need(type(item) is dict and isinstance(item.get("id"), str) and item["id"] in rows
             and item["id"] not in signed, "daily_signature_source_invalid")
        row = rows[item["id"]]
        admission = row.get("life_photo_admission")
        need(isinstance(admission, dict) and admission.get("decision") is True
             and admission.get("status") == "accepted_local_proxy"
             and row.get("main_subject_requests_complete") is True
             and row["status"] in ("analyzed", "partial"), "daily_signature_source_not_admitted")
        need(all(item.get(key) == row.get(key) for key in ("oriented_width", "oriented_height")),
             "daily_signature_dimensions_mismatch")
        signed.add(item["id"])
    need(included <= signed, "daily_eligible_signature_missing")
    subset = [source for source in sources if source["id"] in included]
    if signed != included:
        similarity.validate_signatures(raw, [source for source in sources if source["id"] in signed])
        raw = dict(raw, source_count=len(subset), photos=[p for p in raw["photos"] if p["id"] in included])
    normalized["visual_similarity"] = similarity.build_groups(raw, subset)
    return normalized


def select(analysis: dict, ids: list[str], seed: int, history: dict):
    """Return a signed-source crop plan, ordered IDs, deferred history and safe counts."""
    try:
        sources = _sources(ids)
        need(type(seed) is int and 0 <= seed < 2**128, "daily_seed_invalid")
        snapshot, rotation = _history(history)
        evidence = _evidence(analysis, sources)
        result = solver.solve(evidence, visibility=_visibility(), mode="balanced", seed=seed,
                              usage_counts=snapshot["counts"], profile=solver.DEFAULT_PROFILE,
                              rotation_state=rotation if sources else None,
                              history_generation=snapshot["generation_count"])
        summary, plan = result["evidence_summary"], result["plan"]
        need(summary["error_count"] == 0 and result["visual_similarity_check"]["checked"] is True
             and result["static_visibility_checked"] is True, "daily_selection_unverified")
        shown, assignments = plan["show_slots"], plan["assignments"]
        need(shown == [alias for alias in solver.SLOTS if alias in assignments]
             and set(shown) == set(assignments), "daily_selection_slots_invalid")
        selected, slots, groups = [], {}, set()
        for alias in shown:
            item = assignments[alias]
            photo_id, group = item["id"], item["visual_similarity_group"]
            need(photo_id in ids and photo_id == item["sha256"] == item["path"]
                 and photo_id not in selected and group and group not in groups, "daily_selection_reused")
            selected.append(photo_id)
            groups.add(group)
            slots[alias] = {"path": photo_id, "source_sha256": photo_id, "fit_mode": "cover",
                            "crop_center": item["crop_center"],
                            "crop_rect_source_pixels": item["crop_rect_source_pixels"]}
        ready = result["decision_ready"]
        status = ("ready" if selected else "empty") if ready else "provisional"
        render = {"schema": "echoo-daily-render-plan-v1", "input_status": status,
                  "show_slots": shown, "slots": slots}
        updated = _next_history(snapshot, result["rotation_state_proposal"], selected) if selected else history
        report = {key: summary[key] for key in ("input_count", "unique_complete_candidates",
                  "pending_count", "error_count", "rejected_count", "fully_incompatible_count")}
        report.update(status=result["status"], decision_ready=ready, selected_count=len(selected),
                      visual_group_count=len(evidence["visual_similarity"]["groups"]),
                      generation_count=updated.get("usage", snapshot)["generation_count"],
                      model_api_calls=0)
        return render, selected, updated, report
    except (solver.SolverError, usage.UsageHistoryError, similarity.SimilarityError) as error:
        raise ValueError(str(error)) from None
    except (AttributeError, KeyError, IndexError, TypeError, OverflowError) as error:
        raise ValueError("daily_analysis_or_history_malformed") from error
