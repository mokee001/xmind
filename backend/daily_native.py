"""iPhone Vision and native composition for album templates.

The delivered Python selectors are pure functions. Neither desktop launcher nor
desktop executable runs here. Every material is bound to the authorized job.
"""
import base64
import hashlib
import importlib.util
import json
import math
from functools import lru_cache
from io import BytesIO
from pathlib import Path

from fastapi import HTTPException
from PIL import Image

from . import daily_model, petshare, christmas

ROOT = Path(__file__).resolve().parents[1] / "assets/templates"
STICKER = "sticker_model_1"
CAPTCHA = "colorwalk_model_2"
IDS = (STICKER, CAPTCHA, petshare.ID, christmas.ID)
PASS = dict(theme_coherent=True, crop_problem=False, background_cluttered=False, header_legible=True)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def require(ok):
    if not ok:
        raise HTTPException(422, "照片分析结果无法核对，请重试")


@lru_cache(maxsize=len(IDS))
def package(template):
    if template not in IDS:
        raise ValueError("invalid_template")
    root = ROOT / template / "package"
    if template == christmas.ID:
        return root, christmas.package(root), christmas
    if template == petshare.ID:
        cfg, hashes, entry = petshare.package(root)
    else:
        cfg = json.loads((root / "config.json").read_text())
    desc = json.loads((root.parent / "template.json").read_text())
    if cfg["version"] != desc["packageVersion"] or desc["id"] != template:
        raise ValueError("version_mismatch")
    if template == STICKER:
        hashes = json.loads((root / "assets.sha256.json").read_text())
        entry = "run.py"
    elif template == CAPTCHA:
        if cfg["version"] != "0.4.0":
            raise ValueError("unsupported_colorwalk_version")
        manifest = json.loads((root / "package-manifest.json").read_text())
        hashes = {row["path"]: row["sha256"] for row in manifest["files"]}
        entry = "runtime/run.py"
    for path, digest in hashes.items():
        if not (root / path).resolve().is_relative_to(root) or sha((root / path).read_bytes()) != digest:
            raise ValueError("package_damaged")
    spec = importlib.util.spec_from_file_location("daily_" + template, root / entry)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    if template == petshare.ID:
        module.validate_config(cfg)
    return root, cfg, module


def ready(template):
    try:
        package(template)
        return True
    except Exception:
        return False


def number(value):
    return type(value) in (int, float) and math.isfinite(value)


def vector(data, size):
    return isinstance(data, list) and len(data) == size and all(number(value) for value in data)


def array(data, limit=250):
    return isinstance(data, list) and len(data) <= limit


def blob(value, limit):
    require(isinstance(value, str) and 0 < len(value) <= limit * 2)
    try:
        data = base64.b64decode(value, validate=True)
    except ValueError:
        require(False)
    require(len(data) <= limit)
    return data


def next_evidence(job):
    index = job["index"]
    if index < len(job["photos"]):
        job["next"] = dict(id=str(index), photo_id=job["photos"][index]["id"],
                           action={STICKER: "sticker-evidence", CAPTCHA: "captcha-evidence",
                                   petshare.ID: "petshare-evidence", christmas.ID: "christmas-evidence"}[job["template"]])


def sticker_fact(photo_id, data):
    require(number(data.get("brightness")) and number(data.get("edge")))
    faces, classes, poses = data.get("faces"), data.get("classes"), data.get("poses")
    require(array(faces) and array(classes, 30) and array(poses) and array(data.get("full_bodies")))
    for f in faces:
        require(isinstance(f, dict) and vector(f.get("box"), 4)
                and all(number(f.get(k)) for k in ("roll", "yaw", "quality")))
    for item in classes:
        require(isinstance(item, dict) and isinstance(item.get("label"), str) and number(item.get("confidence")))
    for pose in poses:
        require(isinstance(pose, dict) and all(vector(v, 3) for v in pose.values()))
    return dict(id=photo_id, faces=faces, poses=poses, classes=classes, full_bodies=data["full_bodies"],
                brightness=data["brightness"], edge=data["edge"])


def color_evidence(job, directory, step, data, image_path):
    photo_id = step["photo_id"]
    require(data.get("local_gate") in ("clear", "held"))
    if data["local_gate"] == "held":
        require("preview_jpeg" not in data)
        job["audit"].append(dict(stage="local_risk_held", photo_id=photo_id))
        return
    require(data.get("risk_categories") == [])
    require(all(type(data.get(k)) is int and 0 < data[k] <= 4096 for k in ("width", "height")))
    with Image.open(image_path) as original:
        if max(original.size) <= 4096:
            require(original.size == (data["width"], data["height"]))
    for k in ("faces", "text_bounds"):
        require(array(data.get(k), 1000) and all(vector(b, 4) and 0 <= b[0] <= b[2] <= 1
                and 0 <= b[1] <= b[3] <= 1 for b in data[k]))
    require(len(blob(data.get("pixels_rgba64"), 16384)) == 16384)
    preview = blob(data.get("preview_jpeg"), 1024 * 1024)
    with Image.open(BytesIO(preview)) as image:
        require(image.format == "JPEG" and max(image.size) <= 512 and not image.getexif())
        image.load()
    (directory / (photo_id + ".preview")).write_bytes(preview)
    native = {k: data[k] for k in ("faces", "text_bounds", "width", "height", "pixels_rgba64")}
    (directory / (photo_id + ".vision")).write_text(json.dumps(native, allow_nan=False))
    job["records"].append(dict(id=photo_id, preview_sha256=sha(preview)))


def accept(job, directory, step, data, source):
    require(isinstance(data, dict))
    photo_id = step["photo_id"]
    image_path = source(job, directory, photo_id)
    digest = sha(image_path.read_bytes())
    require(data.get("sha256") == digest)
    job.setdefault("source_hashes", {})[photo_id] = digest
    if job["template"] == christmas.ID:
        christmas.accept(job, step, data)
        return
    if step["action"] == "sticker-process":
        process_result(job, directory, step, data)
        return
    if step["action"] == "sticker-evidence":
        job["records"].append(sticker_fact(photo_id, data))
    elif step["action"] == "petshare-evidence":
        with Image.open(image_path) as image:
            job["records"].append(petshare.fact(photo_id, data, image.size))
    elif step["action"] == "captcha-evidence":
        color_evidence(job, directory, step, data, image_path)
    else:
        require(False)
    job["index"] += 1


def process_result(job, directory, step, data):
    slot, pid, spec = step["slot"], step["photo_id"], step["spec"]
    meta = data.get("meta")
    require(isinstance(meta, dict) and vector(meta.get("size"), 2))
    raw = blob(data.get("png"), 12 * 1024 * 1024)
    with Image.open(BytesIO(raw)) as im:
        require(im.format == "PNG" and max(im.size) <= 3600 and list(im.size) == meta["size"])
        if spec["mode"] != "photo":
            require("A" in im.getbands() and im.getchannel("A").getextrema()[1] > 0)
        im.load()
    reason = None
    if spec["mode"] != "photo":
        edges, center, faces = meta.get("touches_crop_edges"), meta.get("alpha_centroid"), meta.get("faces")
        require(array(edges, 4) and len(edges) == 4 and all(type(x) is bool for x in edges)
                and vector(center, 2) and array(faces) and all(vector(box, 4) for box in faces))
        if len(faces) < step["expected"]:
            reason = "face_count"
        if slot in ("photo4", "photo5"):
            if edges[1]:
                reason = "top_clipped"
            if abs(center[0] - .5) > .18:
                reason = "off_center"
    if reason:
        job.setdefault("banned", []).append([pid, slot])
        job["audit"].append(dict(photo_id=pid, slot=slot, reason=reason))
    else:
        key = slot + "-" + pid
        (directory / (key + ".png")).write_bytes(raw)
        job["processed"][key] = {"sha256": sha(raw), "faces": meta.get("faces", [])}


def material(job, directory, item, source):
    if item["kind"] == "source":
        path = source(job, directory, item["key"])
    elif item["kind"] == "asset" and job["template"] == christmas.ID:
        require(item["key"] in christmas.ASSETS)
        path = ROOT / christmas.ID / "package" / christmas.SNAPSHOT / item["key"]
    elif item["kind"] == "asset":
        path = ROOT / STICKER / "package" / item["key"]
    else:
        path = directory / (item["key"] + "-" + job["plan"]["slots"][item["key"]]["candidate_id"] + ".png")
    data = path.read_bytes()
    require(sha(data) == item["sha256"])
    return data


def add_file(job, kind, key, digest):
    files = job["files"]
    files.append(dict(id=str(len(files)), kind=kind, key=key, sha256=digest))


def sticker_plan(job, root, config, engine):
    slots = list(config["slots"])
    banned = {tuple(item) for item in job.get("banned", [])}
    assigned = engine.select(job["records"], slots, "sticker", config, banned)
    for slot, row in assigned.items():
        pid = row["id"]
        if slot + "-" + pid in job["processed"]:
            continue
        spec = engine.specification(row, slot, "sticker", "")
        del spec["source"]
        job["attempt"] += 1
        job["next"] = dict(id="1-" + str(job["attempt"]), action="sticker-process", slot=slot,
                           photo_id=pid, spec=spec, expected=len(row["faces"]) if slot == "photo3" else 1)
        return
    job["files"] = []
    assets = ["config.json", "assets/background.png", "assets/silver-glitter.png"]
    plan = {"slots": {}}
    for slot in slots:
        if slot in assigned:
            pid = assigned[slot]["id"]
            item = job["processed"][slot + "-" + pid]
            add_file(job, "processed", slot, item["sha256"])
            plan["slots"][slot] = dict(status="generated", candidate_id=pid, meta={"faces": item["faces"]})
        else:
            assets.append("assets/fallback/" + slot + ".png")
            plan["slots"][slot] = dict(status="fallback")
    for key in assets:
        add_file(job, "asset", key, sha((root / key).read_bytes()))
    job.update(state="render", plan=plan, selected=[row["id"] for row in assigned.values()])


def model_json(prompt, jpeg, *, review=False):
    """One request per approved preview, using only the server-side account."""
    payload = {"model": "qwen3.8-flash", "temperature": 0, "enable_thinking": False,
               "max_completion_tokens": 400 if review else 1800,
               "response_format": {"type": "json_object"}, "messages": [{"role": "user", "content": [
                   {"type": "text", "text": prompt}, {"type": "image_url", "image_url": {
                       "url": "data:image/jpeg;base64," + base64.b64encode(jpeg).decode()}}]}]}
    try:
        response = daily_model.provider()._post(payload, timeout=120, total_timeout=160)
    except ValueError as exc:
        # A transport or envelope error is not an isolated photo schema error.
        raise RuntimeError("qwen_invalid_response") from exc
    if not (isinstance(response, dict) and response.get("model") == payload["model"]
            and isinstance(response.get("choices"), list) and len(response["choices"]) == 1
            and isinstance(response["choices"][0], dict)
            and isinstance(response["choices"][0].get("message"), dict)):
        raise RuntimeError("invalid_model_response")
    choice = response["choices"][0]
    if choice["message"].get("refusal"):
        raise ValueError("model_refusal")
    if choice.get("finish_reason") != "stop":
        raise ValueError("incomplete_response")
    return package(CAPTCHA)[2].decode_model_json(choice["message"].get("content"))


def classify(job, directory, root, engine, persist):
    index = job.get("model_index", 0)
    row = job["records"][index]
    preview = (directory / (row["id"] + ".preview")).read_bytes()
    require(sha(preview) == row["preview_sha256"])
    job["in_flight"] = "color_analysis"
    receipt = dict(photo_id=row["id"], stage="color_analysis", status="submitted_unknown")
    job["audit"].append(receipt)
    persist(directory / "job.json", job)
    try:
        answer = model_json((root / "runtime/photo-prompt.txt").read_text(), preview)
        normalized, changes = engine.normalize_fact(answer)
        row["fact"] = engine.validate_fact(normalized)
        receipt["normalizations"] = changes
        receipt["status"] = "succeeded"
    except ValueError as exc:
        receipt.update(status="unknown_response_invalid", issue=engine.protocol_issue(exc))
        if index < 4 or receipt["issue"] == "unexpected_response_structure":
            raise ValueError("invalid_model_response") from exc
        # Only an isolated schema error after four successful requests is skippable.
    job.pop("in_flight")
    job["model_index"] = index + 1


def color_plan(job, directory, root, config, engine):
    rows = [dict(row, native=json.loads((directory / (row["id"] + ".vision")).read_text()))
            for row in job["records"] if "fact" in row]
    plan, counts = engine.allocate(rows, engine.build_candidates(rows, config), config)
    job["same_color_counts"] = counts
    tiles = plan["photos"] if plan else []
    if (len(tiles) < 9 and engine.has_unresolved(job["records"])) or (not tiles and job.get("color_scan_complete") is False):
        raise ValueError("analysis_incomplete")
    style = engine.fallback_style(plan, config)
    selected, photos, decorated = [], [], False
    choices = [(slot["name"], choice) for slot, choice in zip(config["slots"][:len(tiles)], tiles, strict=True)]
    if plan and plan["background"]:
        choices.insert(0, ("photo_bg", plan["background"]))
    for slot, choice in choices:
        pid = choice["source_id"]
        bg = slot == "photo_bg"
        decorate = bool(not bg and not decorated and choice.get("decorate"))
        decorated |= decorate
        photos.append(dict(slot=slot, id=pid, box=choice["box"], size=[1800, 2400] if bg else [940, 940],
                           decorate=decorate, text_bounds=engine.relative_text_bounds(choice["row"], choice["box"])))
        if pid not in selected:
            selected.append(pid)
    job["files"] = []
    for pid in selected:
        add_file(job, "source", pid, job["source_hashes"][pid])
    job.update(state="render", selected=selected, plan=dict(**style, version=config["version"], photos=photos,
               design=json.loads((root / "assets/fixed-design.json").read_text())))


def advance(job, directory, persist):
    root, cfg, engine = package(job["template"])
    if job["version"] != cfg["version"]:
        raise ValueError("template_version_mismatch")
    if job["index"] < len(job["photos"]):
        next_evidence(job)
    elif job["template"] == STICKER:
        sticker_plan(job, root, cfg, engine)
    elif job["template"] == petshare.ID:
        petshare.compose(job, cfg, engine)
    elif job["template"] == christmas.ID:
        christmas.advance(job)
    elif job.get("model_index", 0) < len(job["records"]):
        classify(job, directory, root, engine, persist)
    else:
        color_plan(job, directory, root, cfg, engine)


def review(job, directory, raw, persist):
    with Image.open(BytesIO(raw)) as image:
        require(image.format == "PNG" and image.size == (1800, 2400))
        image.load()
        require(any(hi - lo > 5 for lo, hi in image.convert("RGB").getextrema()))
        if job["template"] == STICKER:
            return
        require("A" not in image.getbands() or image.getchannel("A").getextrema() == (255, 255))
        if job["template"] in (petshare.ID, christmas.ID):
            return
        _, config, engine = package(CAPTCHA)
        plan = job["plan"]
        require(job["version"] == plan.get("version") == config["version"])
        if plan["mode"] == "empty":
            require(not job["selected"] and not job["files"] and not plan["photos"]
                    and not engine.has_unresolved(job["records"]))
            job["reviewed_png"] = sha(raw)
            job["audit"].append(dict(stage="composition_review", status="not_required_empty"))
            return
        tile_count = sum(photo["slot"] != "photo_bg" for photo in plan["photos"])
        require(1 <= tile_count <= 9)
        preview = BytesIO()
        image.convert("RGB").resize((750, 1000), Image.Resampling.LANCZOS).save(preview, "JPEG", quality=90)
    if job.get("reviewed_png") == sha(raw):
        return
    job["in_flight"] = "composition_review"
    persist(directory / "job.json", job)
    result = engine.validate_review(model_json(engine.review_prompt(tile_count), preview.getvalue(), review=True))
    job["composition_review"] = result
    if result != PASS:
        raise ValueError("review_unknown")
    job.pop("in_flight")
    job["reviewed_png"] = sha(raw)
    persist(directory / "job.json", job)
