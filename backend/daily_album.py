"""Reviewed camera-roll inputs for native photo templates."""
from datetime import datetime
import hashlib
import json
from pathlib import Path
import re

from fastapi import HTTPException
from . import dailylife

TRAVEL, CALENDAR, LIFE, GO, PETPLANET = IDS = (
    "traveljournal_model_1", "calendar_model_1", "dailylife_model_1", "go_model_1", "petplanet_model_1")
ASSET_COUNTS = {TRAVEL: 5, CALENDAR: 7, LIFE: 25, GO: 8, PETPLANET: 1}
ROOT = Path(__file__).resolve().parents[1] / "assets/templates"
HASH = re.compile("[a-f0-9]{64}")
HIDE = [9, 10, 7, 6, 3, 5, 4, 8, 1, 2]


def require(condition):
    if not condition:
        raise ValueError("invalid_album_evidence")


def manifest(template):
    root = ROOT / template
    info = json.loads((root / "template.json").read_text())
    data = (root / "package/manifest.json").read_bytes()
    files = json.loads(data)
    require(info["id"] == template and hashlib.sha256(data).hexdigest() == info["assetManifestSHA256"])
    require(len(files) == ASSET_COUNTS[template] and
            all(key == Path(key).name and HASH.fullmatch(value) for key, value in files.items()))
    if template == PETPLANET:
        require(info["packageVersion"] == "1.2.0" and info["renderer"] == "ios-pet-planet")
        require(files == {"layout.json": "e3702ee1b747862fa10f927ae5e824c6e1aa3155342fd7569620207212318c71"})
    if template == LIFE:
        dailylife._visibility()
    return files


def ready(template):
    try:
        return bool(manifest(template))
    except (KeyError, TypeError, ValueError, AttributeError, OSError):
        return False


def millis(value):
    return type(value) in (float, int) and 0 <= value < 2**53


def begin(job, selection, scope, client):
    sources = {p["id"]: {"id": p["id"], "keys": []} for p in job["photos"]}
    library = selection.read(selection.directory(scope) / "library.json", {}) if hasattr(selection, "directory") else {}
    if library.get("scope") == scope:
        for key, ref in library.get("source_refs", {}).get(client, {}).items():
            if (HASH.fullmatch(key) and isinstance(ref, dict) and ref.get("sha256") in sources
                    and millis(ref.get("version"))):
                sources[ref["sha256"]]["keys"].append({"key": key, "version": ref["version"]})
        for sha, row in sources.items():
            taken = library.get("photos", {}).get(sha, {}).get("creationTime")
            # A picker sentinel is not proof of an anniversary.
            if millis(taken) and taken > 1:
                row["taken"] = taken
    job.update(state="album", album={"date": datetime.fromisoformat(job["created_at"]).timestamp(),
               "seed": int(job["id"][:12], 16), "sources": list(sources.values()),
               "assets": manifest(job["template"])})


def photo(job, photo_id):
    if job["template"] not in IDS or job["state"] not in ("album", "render"):
        raise HTTPException(409, "照片处理任务已更新，请重试")
    row = next((p for p in job["photos"] if p["id"] == photo_id), None)
    if not row:
        raise HTTPException(404, "照片不在当前任务中")
    data = Path(row["path"]).read_bytes()
    if hashlib.sha256(data).hexdigest() != photo_id:
        raise HTTPException(422, "照片分析结果无法核对，请重试")
    return data


def go_report(report, count, selected):
    # An unprocessed source must never silently turn into decoration-only art.
    numeric = ("candidateCount", "qualifiedPhotos", "qualifiedFaces", "attempts",
               "rejected", "pending", "selectedCount")
    require(all(type(report[k]) is int and 0 <= report[k] <= 10**9 for k in numeric))
    require(report["candidateCount"] == count and report["selectedCount"] == selected <= 1)
    photos, faces, attempts = report["qualifiedPhotos"], report["qualifiedFaces"], report["attempts"]
    require(photos <= count and photos <= faces and bool(photos) == bool(faces))
    require(report["pending"] == 0 and report["rejected"] + selected == attempts <= faces)
    require(selected or attempts == faces)
    require(report["slots"] == ([1] if selected else []) and all(type(i) is int for i in report["slots"]))
    expected = ("standard" if attempts == 1 else "replacement") if selected else "decoration_only"
    require(report["status"] == expected)
    return {k: report[k] for k in (*numeric, "status", "slots")}


def petplanet_report(report, count, selected):
    # Count distinct originals in the displayed poster only. C01 needs a pet,
    # a support and scenery, with optional inset, nine details and one accessory.
    limits = {"C01": (3, 14), "C02": (2, 2), "C03": (2, 2), "C04": (1, 1), "C05": (0, 0)}
    status = report["status"]
    require(status in limits)
    lower, upper = limits[status]
    require(lower <= selected <= upper and selected <= count)
    numeric = ("candidateCount", "selectedCount", "pending")
    require(all(type(report[k]) is int for k in numeric))
    require(report["candidateCount"] == count and report["selectedCount"] == selected and report["pending"] == 0)
    require(report["slots"] == list(range(1, selected + 1)) and all(type(i) is int for i in report["slots"]))
    return {k: report[k] for k in (*numeric, "status", "slots")}


def validate_report(template, report, count, selected):
    if template == GO:
        return go_report(report, count, selected)
    if template == PETPLANET:
        return petplanet_report(report, count, selected)
    travel = template == TRAVEL
    capacity = 10 if travel else 6
    numeric = ["candidateCount", "selectedCount"]
    numeric += (["eligibleCount", "excludedCount", "processingFailures", "visionRequests"] if travel
                else ["knownDateCount", "unknownDateCount", "sameDayPastYearCount", "admittedCount", "visionRequestCount"])
    require(all(type(report[k]) is int and 0 <= report[k] <= 10**9 for k in numeric))
    require(report["candidateCount"] == count and report["selectedCount"] == selected <= capacity)
    slots = report["slots"]
    require(type(slots) is list and len(slots) == len(set(slots)) == selected
            and all(type(i) is int and 1 <= i <= capacity for i in slots))
    if travel:
        status = "standard" if selected == 10 else "fallback" if selected else "background"
        hidden = HIDE[:10-selected]
        require(report["hiddenSlots"] == hidden and not set(slots).intersection(hidden))
        require(report["titleTier"] in ("verified_city", "location_characteristic", "generic_fallback"))
        require(selected <= report["eligibleCount"] <= count and report["excludedCount"] <= count)
        require(selected or not report["processingFailures"])
        extra = ["hiddenSlots", "titleTier"]
    else:
        status = "standard" if selected == 6 else "partial" if selected else "empty"
        require(report["knownDateCount"] + report["unknownDateCount"] == count)
        require(selected <= report["admittedCount"] <= report["sameDayPastYearCount"] <= report["knownDateCount"])
        require(report["visionRequestCount"] == report["sameDayPastYearCount"] * 5)
        extra = []
    require(report["status"] == status)
    return {k: report[k] for k in numeric + extra + ["status", "slots"]}


def history_root(directory, job):
    return directory.parent.parent / "daily-life-usage" / hashlib.sha256(job["account"].encode()).hexdigest()


def history(directory, job):
    # The job's atomic completed marker commits the proposed rotation. A crash
    # before that marker leaves the previous generation authoritative.
    path = history_root(directory, job) / "history.json"
    if not path.is_file():
        return "", {}
    record = json.loads(path.read_text())
    key = record["proposed_by"]
    require(HASH.fullmatch(key))
    proposed = directory.parent / key / "job.json"
    if not proposed.is_file() or json.loads(proposed.read_text())["state"] == "completed":
        return key, record["next"]
    return record["previous_id"], record["previous"]


def accept(job, directory, body):
    if job["template"] not in IDS or job["state"] not in ("album", "render"):
        raise HTTPException(409, "照片处理任务已更新，请重试")
    payload = json.loads(body)
    mapping = payload["mapping"]
    require(type(mapping) is dict and set(mapping) == {p["id"] for p in job["photos"]})
    require(all(type(v) is str and HASH.fullmatch(v) for v in mapping.values()))
    originals = payload["originals"]
    require(type(originals) is int and 0 <= originals <= len(mapping))
    reverse = {mapping[p["id"]]: p["id"] for p in reversed(job["photos"])}
    token = hashlib.sha256(json.dumps(mapping, sort_keys=True).encode()).hexdigest()
    if job["state"] == "render":
        if token != job["mapped"] or (job["template"] != LIFE and payload["ids"] != job["chosen"]):
            raise HTTPException(409, "照片处理结果与已提交内容不一致")
        if job["template"] == PETPLANET:
            report = petplanet_report(payload["report"], len(reverse), len(job["chosen"]))
            if report["status"] != job["album_report"]["status"]:
                raise HTTPException(409, "照片处理结果与已提交内容不一致")
        return job["plan"]
    if job["template"] == LIFE:
        key, previous = history(directory, job)
        plan, selected, proposed, report = dailylife.select(
            payload["analysis"], list(reversed(reverse)), job["album"]["seed"], previous)
        require(report["decision_ready"] is True)
        job.update(history_parent=key, proposed_history=proposed)
    else:
        selected = payload["ids"]
        require(type(selected) is list and len(selected) == len(set(selected)))
        report = validate_report(job["template"], payload["report"], len(reverse), len(selected))
        plan = {"version": job["version"], "slots": report["slots"]}
    require(all(i in reverse for i in selected))
    job.update(mapped=token, chosen=selected, selected=[reverse[i] for i in selected],
               album_report={**report, "localOriginals": originals, "cloudExports": len(mapping) - originals},
               plan=plan, state="render", index=len(mapping))
    return plan


def finish(job, directory, locked, write_json, save):
    if job["template"] != LIFE or not job["selected"]:
        save()
        return
    root = history_root(directory, job)
    with locked(root):
        key, previous = history(directory, job)
        if key != job["history_parent"]:
            raise HTTPException(409, "照片处理任务已更新，请重试")
        write_json(root / "history.json", {"proposed_by": job["id"], "next": job.pop("proposed_history"),
                                           "previous_id": key, "previous": previous})
        save()
