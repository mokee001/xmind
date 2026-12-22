"""Independent delta for the verified five-template service at 2f41951.

Run pack --root from the isolated release tree. Compare the archive SHA-256
before extracting into a new directory. From there run verify ., preflight .
and install . with the target service's Python. No model calls or Drops.
"""

import argparse
import ast
from datetime import datetime, timezone
import fcntl
import gzip
import hashlib
import http.client
import io
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import tarfile
import tempfile
import time


APP = Path("/opt/photowall/app")
DATA = Path("/opt/photowall-data")
CONTRACT = "daily-template-v1"
CATALOG = "/api/selection/daily-template/catalog"
NATIVE = "backend/daily_native.py"
ROUTES = "backend/daily_template_routes.py"
MODULE = "backend/christmas.py"
BASELINE = "f96603bf913797c8e70a92cff2f887504320c0c814f3e0de743bb10d216930cd"
ROUTE_HASH = "e285b4ecd156800235af874981a7dfa8143d4aa423d78565ae4ff0f9a19d35d9"
# The working App can already contain a parallel, unverified color CAPTCHA change.
COLOR_FUNCTIONS = ("model_json", "classify", "color_evidence", "color_plan")
COLOR_HASH = "42de69df8745e40e6abdb2e4560fc546d9927a4b46b046c0e660fe20e55b2664"
PREVIOUS = {
    "colorwalk_model_1": ("0.8.3-no-cutout", "cd578266d224c101bb0a9be92ee82bb4b79b3ee27dac5fbd023efeabdb0a6bfc"),
    "cool_model_1": ("1.0.0-ios.1", "462bbc9e99b51b86f519d7c17cb3e8163a1abe8e5f0c0f00878d19a6c952e096"),
    "colorwalk_model_2": ("0.3.3", "ec26e392e977130faa6b2c5aa7748254c6a5bda2c9ebfcb3b0195c3953994b9d"),
    "petshare_model_1": ("0.3.0", "3c54e6dcf9cc90b53cf8764be6a81c2c040900abd7684f8ed0952d7d2cc99782"),
    "sticker_model_1": ("0.2.5", "1e2c8e06a4aac9485744a03d4e0ced9862853def2206424a007c87257b63f9ce"),
}
TEMPLATE = "christmas_model_1"
SOURCE_HASH = "e2d70cd05766f0468ecf586ab29d7c6f7083308686e869f94accbc948405cd8a"
PREFIX = "assets/templates/" + TEMPLATE + "/"
DESCRIPTOR = PREFIX + "template.json"
DESIGN = PREFIX + "package/运行材料/设计快照/"
ASSETS = {
    DESIGN + "calendar-1259-4821.png": "9937d7071bb23789b7768a7015a98acdf1ccf4bc859fc8c2e4f7c20a4a921399",
    DESIGN + "foreground-sticker.png": "dd573dad563f2ebff2b1ae2e949ed8d85cf4da7780a14d0f8b7082168f4afc97",
    DESIGN + "layout.json": "d61767d1741e3e68388b5c608dde6c5f8e17486a3f40ab5c61d1ec9b592ab3c0",
    DESIGN + "year-2026.png": "f0ad4845ea460cb1200fc28f5dd99147cfc35a194f34a9b0fee4dc6207712964",
}
# Last write enables the new module only when the other files exist.
FILES = (*ASSETS, DESCRIPTOR, MODULE, NATIVE)
SCRIPT = "install_christmas.py"
INDEX = "christmas-release.json"
LIMIT = 5 * 1024 * 1024
PRIVATE = re.compile(rb"/Users/|/private/var/|https?://ws-[a-z0-9]{10,}|"
                     rb"\b(?:sk-|gh[pso]_|LTAI)[a-zA-Z0-9_-]{16,}|-----BEGIN [A-Z ]*PRIVATE KEY-----")


def require(value, reason):
    if not value:
        raise ValueError(reason)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def safe(root, name):
    path = root / name
    require(not Path(name).is_absolute() and ".." not in Path(name).parts and path.resolve() == path,
            "unsafe_release_path")
    return path


def validate(files):
    require(set(files) == set(FILES), "unexpected_release_files")
    for name, sha in ASSETS.items():
        require(digest(files[name]) == sha, "asset_changed:" + name)
    info = json.loads(files[DESCRIPTOR])
    expected = dict(id=TEMPLATE, packageVersion="1.0.0", title="圣诞限定", theme="daily", category="christmas",
                    renderer="ios-christmas", contract=CONTRACT, canvas=[1800, 2400], sha256=SOURCE_HASH)
    require(all(info.get(k) == v for k, v in expected.items()), "wrong_christmas_descriptor")
    for name in (MODULE, NATIVE, DESCRIPTOR):
        require(files[name].strip() and not PRIVATE.search(files[name]), "invalid_service_file")
    for name in (MODULE, NATIVE):
        compile(files[name], name, "exec")
    source = files[NATIVE].decode()
    funcs = {n.name: ast.get_source_segment(source, n) for n in ast.parse(source).body
             if isinstance(n, ast.FunctionDef) and n.name in COLOR_FUNCTIONS}
    require(digest("\n".join(funcs.get(k, "") for k in COLOR_FUNCTIONS).encode()) == COLOR_HASH
            and "0.4.0" not in source, "unexpected_color_change")
    require("christmas" in source and TEMPLATE.encode() in files[MODULE] + files[NATIVE],
            "missing_christmas_registration")
    return info


def pack(root, output):
    root = Path(root).resolve()
    require(digest(safe(root, ROUTES).read_bytes()) == ROUTE_HASH, "unexpected_local_route")
    files = {name: safe(root, name).read_bytes() for name in FILES}
    validate(files)
    files[SCRIPT] = Path(__file__).read_bytes()
    files[INDEX] = json.dumps({k: digest(v) for k, v in files.items()}, sort_keys=True).encode()
    require(sum(map(len, files.values())) < LIMIT, "oversized_release")
    with Path(output).open("xb") as raw, gzip.GzipFile(filename="", fileobj=raw, mode="wb", mtime=0) as gz:
        with tarfile.open(mode="w", fileobj=gz) as archive:
            for name, data in sorted(files.items()):
                item = tarfile.TarInfo(name)
                item.size = len(data)
                archive.addfile(item, io.BytesIO(data))
    return digest(Path(output).read_bytes())


def read_bundle(bundle):
    path = Path(bundle).resolve()
    allowed = {*FILES, SCRIPT, INDEX}
    if path.is_dir():
        files = {name: safe(path, name).read_bytes() for name in allowed}
    else:
        files = {}
        total = 0
        with tarfile.open(path, "r:gz") as archive:
            for item in archive:
                total += item.size
                require(item.isfile() and item.name in allowed and item.name not in files and total < LIMIT,
                        "invalid_archive")
                files[item.name] = archive.extractfile(item).read()
    require(set(files) == allowed and sum(map(len, files.values())) < LIMIT, "incomplete_archive")
    require(json.loads(files.pop(INDEX)) == {k: digest(v) for k, v in files.items()}, "bundle_hash_mismatch")
    require(files.pop(SCRIPT) == Path(__file__).read_bytes(), "installer_mismatch")
    return files, validate(files)


def get(path):
    connection = http.client.HTTPConnection("127.0.0.1", 8001, timeout=5)
    try:
        connection.request("GET", path)
        response = connection.getresponse()
        require(response.status == 200, "selection_status")
        return json.loads(response.read())
    finally:
        connection.close()


def check_catalog(payload, expected):
    require(isinstance(payload, dict) and payload.get("contract") == CONTRACT, "wrong_catalog")
    rows = payload.get("templates")
    require(isinstance(rows, list) and len(rows) == len(expected), "wrong_template_count")
    seen = set()
    for row in rows:
        template = row.get("id") if isinstance(row, dict) else None
        require(isinstance(template, str) and template in expected and template not in seen, "wrong_template_id")
        seen.add(template)
        require(row.get("qualified") is True and row.get("available") is True
                and row.get("readiness") == "ready", "template_not_ready:" + template)
        require(all(row.get(k) == expected[template][k] for k in
                    ("title", "theme", "category", "contract", "packageVersion", "renderer", "sha256", "canvas"))
                and [row.get("width"), row.get("height")] == [1800, 2400], "wrong_template_version:" + template)


def check_service(expected):
    health = get("/healthz")
    require(isinstance(health, dict) and health.get("status") == "ok", "selection_unhealthy")
    check_catalog(get(CATALOG), expected)


def restart(expected):
    subprocess.run(["systemctl", "restart", "photowall-selection"], check=True, timeout=90)
    for attempt in range(20):
        try:
            check_service(expected)
            return
        except (OSError, ValueError, http.client.HTTPException):
            if attempt == 19:
                raise
            time.sleep(1)


def replace(path, data, meta):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        name = Path(temp.name)
        try:
            temp.write(data)
            temp.flush()
            if meta:
                os.fchown(temp.fileno(), meta["uid"], meta["gid"])
            os.fchmod(temp.fileno(), meta["mode"] if meta else 0o644)
            os.fsync(temp.fileno())
            name.replace(path)
        finally:
            name.unlink(missing_ok=True)


def check_idle(app):
    """Fail closed for live locks and recent unfinished work without logging private data."""
    jobs = DATA / "daily-template-jobs"
    require(jobs.is_dir(), "missing_daily_jobs_directory")
    publications = app.parent / "state/publish-tasks"
    require(publications.is_dir(), "missing_publication_directory")
    for folder, filename in ((jobs, "job.lock"), (publications, "publication.lock")):
        for lock in folder.glob("*/" + filename):
            with lock.open("rb") as stream:
                try:
                    fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    raise ValueError("selection_or_publication_locked") from None
    # A manual Drop has a 30-minute deadline. Allow an additional half hour
    # for interruptions without blocking future releases on abandoned jobs.
    recent = time.time() - 3600
    for folder in (jobs, DATA / "pet_collage_jobs", DATA / "pet-collage-jobs"):
        for path in folder.glob("*/job.json"):
            if path.stat().st_mtime >= recent:
                job = json.loads(path.read_bytes())
                require(job.get("state", job.get("status")) in {"completed", "failed", "cancelled"},
                        "pending_selection_job")
    for path in publications.glob("*/active.json"):
        if path.stat().st_mtime >= recent:
            active = json.loads(path.read_bytes())
            key = digest((active["binding_id"] + "|" + active["id"]).encode())
            receipt = json.loads(path.with_name(key + ".json").read_bytes())
            require(receipt.get("id") == active["id"] and receipt.get("binding_id") == active["binding_id"],
                    "publication_identity_mismatch")
            require(receipt["state"] in {"accepted", "rejected", "cancelled"}, "pending_publication")
    # The five-pet worker also stores 15-minute sessions in memory only.
    logs = subprocess.run(["journalctl", "-q", "-u", "photowall-selection", "--since", "15 min ago",
                           "--no-pager", "-o", "cat"], check=True, timeout=15, stdout=subprocess.PIPE)
    require(b"/api/selection/five-pet" not in logs.stdout, "recent_five_pet_request")


def baseline_catalog(app):
    require(digest(safe(app, ROUTES).read_bytes()) == ROUTE_HASH, "route_baseline_mismatch")
    previous = {}
    for template, (version, sha) in PREVIOUS.items():
        info = json.loads(safe(app, "assets/templates/" + template + "/template.json").read_bytes())
        require(info["id"] == template and info["packageVersion"] == version and info["sha256"] == sha
                and info["contract"] == CONTRACT and info["canvas"] == [1800, 2400],
                "previous_template_changed:" + template)
        previous[template] = info
    return previous


def preflight(bundle, app=APP):
    app = Path(app).resolve()
    files, info = read_bundle(bundle)
    previous = baseline_catalog(app)
    expected = {**previous, TEMPLATE: info}
    if all(safe(app, n).is_file() and safe(app, n).read_bytes() == data for n, data in files.items()):
        check_service(expected)
        print("CHRISTMAS_ALREADY_INSTALLED")
        return None
    require(digest(safe(app, NATIVE).read_bytes()) == BASELINE, "native_baseline_mismatch")
    require(all(not safe(app, n).exists() for n in FILES if n != NATIVE), "christmas_file_exists")
    check_service(previous)
    check_idle(app)
    print("CHRISTMAS_PREFLIGHT_OK", len(previous))
    return files, previous, expected


def snapshot(app, files, previous):
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    backup = safe(app.parent, "releases/christmas-" + stamp)
    origin = safe(app, NATIVE)
    meta = origin.stat()
    data = origin.read_bytes()
    require(digest(data) == BASELINE, "native_changed")
    backup.mkdir(mode=0o700, parents=True)
    (backup / "daily_native.py").write_bytes(data)
    record = dict(kind=INDEX, catalog=previous, installed={k: digest(v) for k, v in files.items()},
                  old=dict(uid=meta.st_uid, gid=meta.st_gid, mode=stat.S_IMODE(meta.st_mode)))
    (backup / "restore.json").write_text(json.dumps(record))
    return backup, record


def restore(app, backup, record, applied):
    require(record["kind"] == INDEX and set(record["installed"]) == set(FILES), "wrong_restore_manifest")
    original = safe(backup, "daily_native.py").read_bytes()
    require(digest(original) == BASELINE, "damaged_backup")
    paths = {name: safe(app, name) for name in reversed(applied)}
    for name, path in paths.items():
        require(path.is_file() and digest(path.read_bytes()) == record["installed"][name], "changed_since_release")
    for name, path in paths.items():
        if name == NATIVE:
            replace(path, original, record["old"])
        else:
            path.unlink()
    if NATIVE in paths:
        restart(record["catalog"])
    print("CHRISTMAS_ROLLED_BACK", backup)


def install(bundle, app=APP):
    app = Path(app).resolve()
    pending = preflight(bundle, app)
    if not pending:
        return None
    files, previous, expected = pending
    backup, record = snapshot(app, files, previous)
    print("CHRISTMAS_BACKUP", backup, flush=True)
    applied = []
    try:
        for name in FILES:
            path = safe(app, name)
            if name == NATIVE:
                require(digest(path.read_bytes()) == BASELINE, "native_changed")
                require(baseline_catalog(app) == previous, "catalog_changed")
                check_idle(app)
            else:
                require(not path.exists(), "christmas_file_exists")
            replace(path, files[name], record["old"] if name == NATIVE else None)
            applied.append(name)
        require(all(safe(app, n).read_bytes() == data for n, data in files.items()), "post_write_mismatch")
        restart(expected)
    except BaseException:
        restore(app, backup, record, applied)
        raise
    print("CHRISTMAS_CATALOG_READY", " ".join(sorted(expected)))
    print("DISPLAY_ACCEPTANCE_PENDING")
    return backup


def rollback(backup, app=APP):
    app, backup = Path(app).resolve(), Path(backup).resolve()
    require(backup.parent == app.parent / "releases" and backup.name.startswith("christmas-"),
            "invalid_backup_directory")
    record = json.loads(safe(backup, "restore.json").read_bytes())
    require(baseline_catalog(app) == record["catalog"], "catalog_changed")
    check_idle(app)
    restore(app, backup, record, FILES)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    build = commands.add_parser("pack")
    build.add_argument("output", type=Path)
    build.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    for action in ("verify", "install", "preflight"):
        commands.add_parser(action).add_argument("bundle", type=Path)
    commands.add_parser("rollback").add_argument("backup", type=Path)
    args = parser.parse_args()
    if args.action == "pack":
        print("ARCHIVE_SHA256", pack(args.root, args.output))
    elif args.action == "verify":
        files, info = read_bundle(args.bundle)
        print("CHRISTMAS_VERIFIED", info["packageVersion"], len(files), digest(files[NATIVE]))
    else:
        lock = os.open(APP, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if args.action == "rollback":
                rollback(args.backup)
            elif args.action == "preflight":
                preflight(args.bundle)
            else:
                install(args.bundle)
        finally:
            os.close(lock)


if __name__ == "__main__":
    main()
