"""Christmas 1.0.0. Joint, non-repeating assignment from iPhone Vision evidence."""
import hashlib
import json
import re
from datetime import datetime, timedelta, timezone

ID = "christmas_model_1"
VERSION = "1.0.0"
SNAPSHOT = "运行材料/设计快照"
ASSETS = {
    "layout.json": "d61767d1741e3e68388b5c608dde6c5f8e17486a3f40ab5c61d1ec9b592ab3c0",
    "foreground-sticker.png": "dd573dad563f2ebff2b1ae2e949ed8d85cf4da7780a14d0f8b7082168f4afc97",
    "year-2026.png": "f0ad4845ea460cb1200fc28f5dd99147cfc35a194f34a9b0fee4dc6207712964",
    "calendar-1259-4821.png": "9937d7071bb23789b7768a7015a98acdf1ccf4bc859fc8c2e4f7c20a4a921399",
}
SLOTS = ("image_bg", *(f"image_{i:02}" for i in range(1, 9)))
PRIORITY = dict(zip(SLOTS[1:], (3, 7, 9, 2, 8, 5, 4, 6)))
ROLES = dict(zip(SLOTS, ("background", "free", "food", "single", "free", "single", "group", "group", "free")))
REASONS = {"extreme_overexposure", "extreme_underexposure", "extreme_blur", "insufficient_resolution"}


def check(ok):
    if not ok:
        raise ValueError("invalid_christmas_evidence")


def package(root):
    for key, expected in ASSETS.items():
        path = root / SNAPSHOT / key
        check(path.resolve().is_relative_to(root) and hashlib.sha256(path.read_bytes()).hexdigest() == expected)
    cfg = json.loads((root / SNAPSHOT / "layout.json").read_bytes())
    info = json.loads((root.parent / "template.json").read_bytes())
    check(cfg["templateID"] == info["id"] == ID and cfg["version"] == info["packageVersion"] == VERSION)
    check([s["name"] for s in cfg["slots"]] == list(SLOTS) and cfg["policy"]["roles"] == ROLES)
    return cfg


def digest(value):
    check(isinstance(value, str) and re.fullmatch("[a-f0-9]{64}", value))
    return value


def scores(raw):
    check(isinstance(raw, dict) and set(raw) == set(SLOTS))
    result = {}
    for slot, role in ROLES.items():
        allowed = ("clear_scene", "relaxed_scene") if role == "background" else (
            ("free",) if role == "free" else (role, "daily_substitute"))
        item = raw[slot]
        check(isinstance(item, dict) and item.get("match") in allowed)
        score = item["score"]
        check(type(score) is int and -5000 <= score <= (1005000 if role == "background" else 25000))
        result[slot] = dict(score=score, match=item["match"])
    return result


def assign(pool):
    """Port of Selection.swift. One diversity bonus per family, with stable ties."""
    if not pool:
        return {}
    complete = len(pool) >= 9
    slots = SLOTS if complete else SLOTS[1:]
    count = 1 << len(slots)
    dp = [None] * count
    dp[0] = (0, (None,) * len(slots))
    for family in sorted({p["family"] for p in pool}):
        used = [None] * count
        for row in sorted((p for p in pool if p["family"] == family), key=lambda p: p["id"]):
            edges = [row["fits"][slot]["score"] + (0 if complete else 50000 * PRIORITY[slot]) for slot in slots]
            for mask in reversed(range(count)):
                prior, same = dp[mask], used[mask]
                if prior and (not same or prior[0] + 155 > same[0]):
                    base, ids = prior[0] + 155, prior[1]
                elif same:
                    base, ids = same
                else:
                    continue
                for j, value in enumerate(edges):
                    bit = 1 << j
                    if mask & bit:
                        continue
                    dst = mask | bit
                    score = base + value
                    if not used[dst] or score > used[dst][0]:
                        used[dst] = (score, ids[:j] + (row["id"],) + ids[j+1:])
        for m, item in enumerate(used):
            if item and (not dp[m] or item[0] > dp[m][0]):
                dp[m] = item
    best = max((p for m, p in enumerate(dp) if p and m.bit_count() == min(9, len(pool))), key=lambda p: p[0])
    return {slot: pid for slot, pid in zip(slots, best[1]) if pid is not None}


def accept(job, step, data):
    pid, status = step["photo_id"], data["status"]
    if step["action"] == "christmas-evidence":
        check(job["photos"][job["index"]]["id"] == pid)
        check(status in REASONS or status in ("eligible", "risk_or_text"))
        record = dict(id=pid, status=status)
        if status not in REASONS:
            signature = record["signature"] = digest(data["signature"])
            if any(p.get("signature") == signature for p in job["records"]):
                record["status"] = "duplicate_pixels"
            elif status == "eligible":
                check(data["family"] in ("people", "food", "nature", "animal", "object"))
                check(type(data["hasSubject"]) is bool)
                record.update(family=data["family"], hasSubject=data["hasSubject"], fits=scores(data["fits"]))
        job["records"].append(record)
        job["index"] += 1
        return
    slot = step["slot"]
    check(step["action"] == "christmas-process" and job["assignment"][slot] == pid)
    row = next(p for p in job["records"] if p["id"] == pid)
    check(row["status"] == "eligible" and "png" not in data)
    if status == "processed":
        before = data["before"]
        check(type(before) in (int, float) and 0 <= before <= 1)
        job["processed"][slot] = dict(candidate_id=pid, before=before,
                                      processedSHA256=digest(data["processedSHA256"]))
        return
    if status == "reassign":
        check(slot == "image_bg" and not row["hasSubject"])
        updated = scores(data["fits"])
        check(updated[slot]["match"] == "relaxed_scene")
        row.update(hasSubject=True, fits=updated)
    else:
        check(status == "processing_review_failed")
        row["status"] = status
    job["audit"].append(dict(status=status, slot=slot, candidate_id=pid))
    del job["assignment"]


def advance(job):
    pool = {p["id"]: p for p in job["records"] if p["status"] == "eligible"}
    if "assignment" not in job:
        job["assignment"] = assign(list(pool.values()))
    selected = {}
    for slot in SLOTS:
        if slot not in job["assignment"]:
            continue
        pid = job["assignment"][slot]
        row = pool[pid]
        layer = job["processed"].get(slot, {})
        if layer.get("candidate_id") != pid:
            job["attempt"] += 1
            job["next"] = dict(id=f'2-{job["attempt"]}', photo_id=pid, slot=slot, action="christmas-process",
                               spec=dict(slot=slot, hasSubject=row["hasSubject"]))
            return
        selected[slot] = dict(layer, hasSubject=row["hasSubject"], match=row["fits"][slot]["match"])
    ids = list(job["assignment"].values())
    files = [dict(kind="asset", key=k, sha256=v) for k, v in ASSETS.items()]
    files.extend(dict(kind="source", key=pid, sha256=job["source_hashes"][pid]) for pid in ids)
    for i, entry in enumerate(files):
        entry["id"] = str(i)
    year = datetime.fromisoformat(job["created_at"]).astimezone(timezone(timedelta(hours=8))).year
    status = "standard" if len(ids) == 9 else "partial" if ids else "empty"
    job.update(state="render", selected=ids, files=files,
               plan=dict(version=VERSION, status=status, year=year, slots=selected))
