"""Pet Stare 0.3.0. Reuse the delivered selector, without the macOS launcher."""
from collections import Counter
from hashlib import sha256
import json
import math
import random

ID = "petshare_model_1"
VERSION = "0.3.0"
MANIFEST = "ff82a5e8f3cc58b6fd410950e7b3c7508c0fcf714fde1cf0c47705336badd468"
JOINTS = {"nose", "leftEye", "rightEye", "leftEarTop", "rightEarTop", "neck"}


def check(condition):
    if not condition:
        raise ValueError("invalid_petshare_evidence")


def package(root):
    raw = (root / "manifest.json").read_bytes()
    check(sha256(raw).hexdigest() == MANIFEST)
    manifest = json.loads(raw)
    cfg = json.loads((root / "config/template.json").read_bytes())
    check(cfg["templateId"] == manifest["templateId"] == "pet-stare")
    check(cfg["version"] == manifest["version"] == VERSION)
    return cfg, manifest["files"], "src/pipeline.py"


def scalar(x, low=0, high=1):
    return type(x) in (float, int) and math.isfinite(x) and low <= x <= high


def fact(photo_id, data, size):
    # Only persist the measurements used by the reference selector. No OCR text,
    # paths, EXIF, account identifiers or unrelated classification labels.
    check(data.get("status") == "decoded")
    w, h = data["width"], data["height"]
    check(all(type(n) is int and 1 <= n <= 1600 for n in (w, h)))
    scale = min(1.0, 1600 / max(size))
    check(all(abs(x - y * scale) <= 1 for x, y in zip((w, h), size)))
    faces, area = data["humanFaceCount"], data["textArea"]
    check(type(faces) is int and 0 <= faces <= 10000 and scalar(area, 0, 10000))
    animals, labels, poses = data["animals"], data["classification"], data["poses"]
    check(all(isinstance(v, list) and len(v) <= limit and all(isinstance(x, dict) for x in v)
              for v, limit in ((animals, 250), (labels, 3), (poses, 250))))
    for animal in animals:
        box = animal["box"]
        check(set(animal) == {"species", "confidence", "box"} and animal["species"] in ("cat", "dog")
              and scalar(animal["confidence"]) and isinstance(box, dict)
              and set(box) == {"x", "y", "width", "height"}
              # Vision may return a valid rectangle extending beyond the image edge.
              and all(scalar(v, -1, 2) for v in box.values())
              and all(box[axis] < 1 and box[length] > 0 and box[axis] + box[length] > 0
                      for axis, length in (("x", "width"), ("y", "height"))))
    for label in labels:
        check(set(label) == {"label", "confidence"} and label["label"] in ("cat", "dog", "people")
              and scalar(label["confidence"]))
    check(len({x["label"] for x in labels}) == len(labels))
    for pose in poses:
        check(set(pose) <= JOINTS)
        for point in pose.values():
            check(isinstance(point, dict) and set(point) == {"x", "y", "confidence"}
                  and scalar(point["confidence"]) and all(scalar(point[k], -1, 2) for k in ("x", "y")))
    return dict(id=photo_id, relativePath=photo_id, status="decoded", width=w, height=h,
                animals=animals, humanFaceCount=faces, textArea=area, classification=labels, poses=poses)


def compose(job, cfg, engine):
    check(len(job["records"]) == len(job["photos"]) == job["index"])
    pool, rejected = engine.candidates({"records": job["records"]}, cfg, "auto")
    policy = engine.fallback_policy(cfg, len(pool))
    by_id = {slot["id"]: slot for slot in cfg["photoSlots"]}
    slots = [by_id[key] for key in policy["activeSlots"]]
    # The app produces the first of the delivery's two variants per Drop.
    seed = 42
    selected = engine.assign(pool, slots, seed)
    species = {row["animal"]["species"] for _, row in selected}
    theme = next(iter(species)) if len(species) == 1 else "mixed"
    words = cfg["themes"][theme]
    colors, _ = engine.palette(cfg["colorRules"]["ovals"])
    papers, _ = engine.palette(cfg["colorRules"]["paper"])
    rng = random.Random(seed)
    rng.shuffle(colors)
    captions = words["captions"].copy()
    rng.shuffle(captions)
    files, assignments = [], []
    for j, (index, row) in enumerate(selected):
        pid = row["id"]
        files.append(dict(id=str(j), kind="source", key=pid, sha256=job["source_hashes"][pid]))
        assignments.append(dict(slotID=slots[index]["id"], sourceID=pid, box=row["animal"]["box"],
                                crop=row["head"]["crop"], caption=captions[j % len(captions)],
                                color=colors[j % len(colors)]))
    ids = [f["key"] for f in files]
    check(len(set(ids)) == len(slots))
    design = {key: cfg[key] for key in ("version", "canvas", "photoSlots", "photoBorder", "ink",
                                        "motifs", "photoProcessing")}
    design["rules"] = {"fallbackOrder": cfg["rules"]["fallbackOrder"]}
    plan = dict(version=VERSION, config=design, seed=seed, paper=papers[seed % len(papers)],
                title=words["title"], badge=words["badge"], theme=theme, assignments=assignments,
                omittedSlots=policy["omittedSlots"], mode=policy["mode"], fallback=policy)
    job.update(state="render", plan=plan, files=files, selected=ids,
               rejection_counts=dict(Counter(r["reason"] for r in rejected)))
