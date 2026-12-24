"""Verify the original daily-template pair or one named post-release display offline."""

import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import re
import sys
from urllib.parse import unquote, urlsplit

from PIL import Image


EXPECTED = {
    "colorwalk_model_1": ("color", "色彩漫步"),
    "cool_model_1": ("abstract", "6767"),
}
DAILY = {
    "petplanet_model_1": ("petplanet_model_1", "宠物星球"),
    "go_model_1": ("go_model_1", "超赞"),
    "traveljournal_model_1": ("traveljournal_model_1", "旅行日记"),
    "calendar_model_1": ("calendar_model_1", "那年今日老黄历"),
    "dailylife_model_1": ("dailylife_model_1", "我的日常"),
}
TEMPLATES = {
    **DAILY,
    **EXPECTED,
    "christmas_model_1": ("christmas_model_1", "圣诞限定"),
    "petshare_model_1": ("petshare_model_1", "宠物盯"),
    "sticker_model_1": ("sticker_model_1", "镭射贴纸"),
    "colorwalk_model_2": ("colorwalk_model_2", "颜色验证码"),
}
STAGES = ("invoked", "artwork_preparation", "preview_download", "publish_started",
          "publish_accepted", "display_ack_observed")


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def timestamp(value):
    if isinstance(value, str) and re.fullmatch(r"[0-9]{13}", value):
        return int(value)
    require(isinstance(value, str), "expected a timestamp")
    date = datetime.fromisoformat(value.replace("Z", "+00:00"))
    require(date.tzinfo is not None, "timestamp must include a timezone")
    return round(date.timestamp() * 1000)


def load(directory, name):
    file = directory / name
    require(file.is_file() and not file.is_symlink(), "missing or unsafe " + name)
    return json.loads(file.read_text(encoding="utf-8"))


def check_abstract_edges(pixels):
    # 6767 has a full-canvas white base. Check opacity, not the artwork's RGB:
    # black, white, and partially covered antialiased pixels are legitimate.
    width, height = pixels.size
    edges = {
        "top": (0, 0, width, 1),
        "bottom": (0, height - 1, width, height),
        "left": (0, 0, 1, height),
        "right": (width - 1, 0, width, height),
    }
    for side, box in edges.items():
        alpha = pixels.crop(box).getchannel("A")
        # A stray pixel should not hide an otherwise transparent border.
        clear = sum(alpha.histogram()[:9])
        require(clear * 100 < 99 * alpha.width * alpha.height,
                "transparent " + side + " edge in 6767 preview")


def preview(directory, uri, prepared, downloaded, template):
    # iOS container UUIDs change on update. Never follow an absolute phone path,
    # a network URL or a symlink supplied by the exported JSON.
    url = urlsplit(uri)
    path = Path(unquote(url.path))
    require(url.scheme == "file" and not url.netloc and not url.query and not url.fragment
            and path.is_absolute() and ".." not in path.parts
            and path.parent.name.startswith("echo-display-"), "unexpected cached image URI")
    if directory.name.startswith("echo-display-"):
        require(directory.name == path.parent.name, "image from another ledger")
    match = re.fullmatch(r"([0-9]{13})-[a-z0-9]+\.png", path.name)
    require(match and prepared <= int(match[1]) <= downloaded, "stale or unrelated cached image")
    file = directory / path.name
    require(file.is_file() and not file.is_symlink(), "missing or unsafe cached image")
    with Image.open(file) as image:
        require(image.format == "PNG" and image.size == (1800, 2400)
                and not image.is_animated, "expected an 1800×2400 PNG")
        image.verify()
    with Image.open(file) as image:
        image.load()
        pixels = image.convert("RGBA")
        require(pixels.getbbox() and any(lo != hi for lo, hi in pixels.getextrema()[:3]),
                "empty or solid-color preview")
        if template == "cool_model_1":
            check_abstract_edges(pixels)
        elif template in ("colorwalk_model_2", "petshare_model_1", "christmas_model_1", *DAILY):
            require(pixels.getextrema()[3] == (255, 255), "expected fully opaque native preview")
        elif template == "sticker_model_1":
            # Allow transparent edges when checking sticker artwork.
            # RGB noise hidden in transparent pixels must not make a blank PNG pass.
            visible = pixels.getchannel("A").point(lambda alpha: 255 if alpha > 8 else 0)
            require(visible.getbbox() and any(
                sum(n > 0 for n in pixels.getchannel(channel).histogram(mask=visible)) > 1
                for channel in "RGB"), "empty or solid-color sticker preview")
        return path.parent.name, hashlib.sha256(pixels.tobytes()).hexdigest()


def receipt(directory, device, since, record, events):
    template = record["templateId"]
    task = record["taskId"]
    revision = record["revision"]
    require(type(revision) is str and revision.strip() and record["id"] == device + ":" + revision,
            "device or exact revision mismatch")
    require(record["title"] == TEMPLATES[template][1], "unexpected template title")
    match = re.fullmatch(r"echo-([a-z0-9]+)-[a-z0-9]+", task)
    require(match and int(match[1], 36) >= since, "task created before this release")
    relevant = [row for row in events if row.get("id") == task]
    require(all(row.get("templateId", template) == template for row in relevant),
            "different template in timings")
    # Only an uninterrupted successful attempt counts. Old failures cannot
    # supply a missing preparation or publish event for a subsequent retry.
    starts = [i for i, row in enumerate(relevant) if row.get("event") == "invoked"]
    require(starts, "missing invocation")
    attempt = relevant[starts[-1]:]
    require(not any(row.get("event") == "attempt_failed" for row in attempt), "failed attempt")
    rows = [row for row in attempt if row.get("event") in STAGES]
    require(tuple(row["event"] for row in rows) == STAGES, "missing, repeated or out-of-order stages")
    if template not in EXPECTED:
        # Only the generic preview-download timer lacks a template ID.
        require(all(row.get("templateId") == template for row in rows if row["event"] != "preview_download"),
                "missing template ID in timings")
    times = [row["atMs"] for row in rows]
    require(all(type(t) is int for t in times) and int(match[1], 36) <= times[0]
            and times == sorted(times), "invalid stage timestamps")
    require(rows[2].get("outcome") == "ok", "preview download not confirmed")
    require(rows[-2].get("revision") == rows[-1].get("revision") == revision,
            "publish, hardware ACK and history revisions disagree")
    # confirmDisplay captures the history date immediately before logging the ACK.
    require(times[-2] <= timestamp(record["date"]) <= times[-1], "history outside receipt window")
    parent, digest = preview(directory, record["image"]["uri"], times[1], times[2], template)
    return {"task": task, "revision": revision, "ledger": parent, "pixels_sha256": digest,
            "ack_ms": times[-1]}


def check_sticker_header(directory, record, version):
    """Compare the fixed, unobscured header in the verified cached PNG."""
    require(version == "0.2.5", "unsupported sticker header version")
    root = Path(__file__).resolve().parents[1] / "assets/templates/sticker_model_1"
    require(load(root, "template.json")["packageVersion"] == version, "wrong sticker package")
    background = root / "package/assets/background.png"
    require(hashlib.sha256(background.read_bytes()).hexdigest() ==
            "9f42c77fdff2646519dc5ee1aa1bf858c24559491663122fdb12e35dd07c50c1", "wrong sticker design")
    name = Path(unquote(urlsplit(record["image"]["uri"]).path)).name
    with Image.open(background) as design, Image.open(directory / name) as image:
        header = (0, 0, 1800, 342)
        require(image.crop(header).convert("RGBA").tobytes() == design.crop(header).convert("RGBA").tobytes(),
                "sticker header differs from the approved red cover")


def verify(directory, device, since, template_id=None, *, sticker_version=None):
    require(sticker_version is None or template_id == "sticker_model_1", "sticker version requires sticker template")
    require(template_id is None or template_id in TEMPLATES, "unknown template ID")
    expected = {template_id} if template_id else set(EXPECTED)
    history = load(directory, "history.json")
    events = load(directory, "display-timings.json")
    require(isinstance(history, dict) and isinstance(history.get("records"), list)
            and isinstance(events, list) and all(isinstance(row, dict) for row in events),
            "invalid history or timing journal")
    records = history["records"]
    selected = {}
    for record in records:
        template = record.get("templateId")
        if template not in expected or timestamp(record["date"]) < since:
            continue
        if template not in selected or timestamp(record["date"]) >= timestamp(selected[template]["date"]):
            selected[template] = record
    missing = expected - selected.keys()
    require(not missing, "missing post-release display: " + ", ".join(sorted(missing)))
    result = {}
    for template, record in selected.items():
        try:
            proof = receipt(directory, device, since, record, events)
            if sticker_version is not None:
                check_sticker_header(directory, record, sticker_version)
                proof["sticker_version"] = sticker_version
            require(sum(row.get("taskId") == proof["task"] or row.get("id") == record["id"]
                        for row in records) == 1, "task or revision reused")
            require((history.get("pending") or {}).get("timingId") != proof["task"],
                    "task still pending")
            if template_id:
                pending = history.get("pending") or {}
                require(pending.get("templateId") != template, "another display of this template is pending")
                require(not any(row.get("templateId") == template and row.get("event") == "invoked"
                                and row.get("id") != proof["task"] and row["atMs"] >= proof["ack_ms"]
                                for row in events), "newer task has no matching display record")
            result[template] = proof
        except (KeyError, ValueError, TypeError, OSError) as error:
            raise ValueError(f"{template}: {error}") from error
    if not template_id:
        first, second = result.values()
        require(first["ledger"] == second["ledger"], "different source ledgers")
        require(first["pixels_sha256"] != second["pixels_sha256"], "identical previews")
    if (directory / "automation.json").exists():
        task = load(directory, "automation.json").get("task")
        if task:
            for template, record in selected.items():
                if task.get("id") == record["taskId"]:
                    require(task["mode"] == TEMPLATES[template][0] and task["state"] == "succeeded"
                            and task.get("templateId", template) == template
                            and task.get("previewUri", record["image"]["uri"]) == record["image"]["uri"]
                            and not task.get("generationFailed") and not task.get("publicationFailed"),
                            "automation contradicts the recorded receipt")
                elif (task.get("mode") == TEMPLATES[template][0] or task.get("templateId") == template) and task["startedAt"] >= result[template]["ack_ms"]:
                    raise ValueError(template + ": newer task has no matching display record")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="one exported echo-display-* directory")
    parser.add_argument("--device-id", required=True)
    parser.add_argument("--template-id", choices=sorted(TEMPLATES), help="require just this template (default: original pair)")
    parser.add_argument("--sticker-version", choices=["0.2.5"], help="also require the approved sticker header pixels")
    parser.add_argument("--since", type=timestamp, required=True, help="ISO time with offset or epoch ms")
    args = parser.parse_args()
    try:
        result = verify(args.directory, args.device_id, args.since, args.template_id, sticker_version=args.sticker_version)
    except (ValueError, OSError, TypeError, AttributeError, KeyError, OverflowError,
            SyntaxError, Image.DecompressionBombError) as error:
        print("FAIL", error, file=sys.stderr)
        return 1
    print("PASS", json.dumps(result, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
