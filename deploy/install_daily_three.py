"""Add three Daily templates to the verified six-template service at d4f986b.

Build from an isolated tree. Compare the printed SHA-256 before unpacking
into a fresh private directory. Only photowall-selection is restarted.
No model calls, album reads or Drops. The iPhone carries the artwork.
"""

import argparse
from datetime import datetime, timezone
import fcntl
import gzip
import io
import json
import os
from pathlib import Path
import stat
import tarfile

if __package__:
    from . import install_christmas as service
else:
    import install_christmas as service


require, digest, safe = service.require, service.digest, service.safe
APP, NATIVE, ROUTES = service.APP, service.NATIVE, service.ROUTES
NATIVE_HASH = "a6cb17534ca20901336b5eaa81f83bd98887a74c27cc9c60d8658a404eff5819"
ROUTE_HASH = service.ROUTE_HASH
PREVIOUS = {**service.PREVIOUS, service.TEMPLATE: ("1.0.0", service.SOURCE_HASH)}
ALBUM = "backend/daily_album.py"
VISIBILITY = "backend/dailylife/slot-visibility.json"
VISIBILITY_HASH = "62f9eb4a5f7e9ea4d14ff05f908619c2e2427262140aadf57a1f5e6c84e945f0"
LIFE = tuple("backend/dailylife/" + name + ".py"
             for name in ("history", "near_duplicates", "normalize", "solver", "__init__"))
MODULES = (*LIFE, VISIBILITY, ALBUM, ROUTES)
# Approved handoff hashes and the exact inventories of the mobile resources.
RELEASES = {
    "traveljournal_model_1": ("旅行日记", "1.0.0", "ios-travel-journal", "18.0", 10,
        "357b65a3fdf0d0fb76a043ca01101d0f6432a94155bb6f68d70a9973112cae38",
        "17168cd5df1a08b8f5c3b930b62966cb7fd33c579c88ec3ad0cf4134192010f0"),
    "calendar_model_1": ("那年今日老黄历", "1.0.0", "ios-almanac", "17.0", 6,
        "5ff9e4c6d2ff483451a07966a40c496030be58f07e5f1fc658cc78260530c5cf",
        "16c5e2e3b349df30ab9b03aed236e828746b461f0d0ec5b18f40b34970106d26"),
    "dailylife_model_1": ("我的日常", "0.5.15", "ios-daily-life", "17.0", 4,
        "9bee500b95dfaee83c42030a18eeceb9e204305538776fae5274bbce4021a55f",
        "323b6371dd239bc898c0ede644f64dfae3b1c5c44ed4bd41ddb6ae7a63d62074"),
}
TEMPLATES = {key: ("daily", row[2]) for key, row in RELEASES.items()}
MATERIALS = tuple(f"assets/templates/{key}/{suffix}" for key in RELEASES
                  for suffix in ("template.json", "package/manifest.json"))
# The route is the only overwritten file. Enable it after all dependencies.
FILES = (*MATERIALS, *MODULES)
HELPERS = ("install_daily_three.py", service.SCRIPT)
INDEX = "daily-three-release.json"
PREFIX = "daily-three-"


def validate(files):
    require(set(files) == set(FILES), "unexpected_release_files")
    for name, raw in files.items():
        require(raw.strip() and not service.PRIVATE.search(raw), "invalid_service_file:" + name)
        if name.endswith(".py"):
            compile(raw, name, "exec")
    require(digest(files[VISIBILITY]) == VISIBILITY_HASH, "wrong_daily_visibility")
    require(digest(files[ROUTES]) != ROUTE_HASH and b"daily_album" in files[ROUTES]
            and b"daily_native" in files[ROUTES], "missing_daily_registration")
    result = {}
    for template, (title, version, renderer, ios, count, sha, inventory) in RELEASES.items():
        base = f"assets/templates/{template}/"
        descriptor = json.loads(files[base + "template.json"])
        expected = dict(id=template, title=title, packageVersion=version, renderer=renderer,
                        minimumIOS=ios, photoCount=count, sha256=sha, assetManifestSHA256=inventory,
                        contract=service.CONTRACT, theme="daily", category="daily", categoryLabel="日常",
                        themeLabel="日常", canvas=[1800, 2400])
        require(isinstance(descriptor, dict) and all(descriptor.get(k) == v for k, v in expected.items()),
                "wrong_daily_descriptor:" + template)
        require(digest(files[base + "package/manifest.json"]) == inventory, "wrong_daily_inventory:" + template)
        require(template.encode() in files[ALBUM] + files[LIFE[-1]], "missing_daily_template:" + template)
        result[template] = descriptor
    return result


def pack(root, output):
    root = Path(root).resolve()
    require(digest(safe(root, NATIVE).read_bytes()) == NATIVE_HASH, "unexpected_local_native")
    files = {name: safe(root, name).read_bytes() for name in FILES}
    validate(files)
    files.update({name: Path(__file__).with_name(name).read_bytes() for name in HELPERS})
    files[INDEX] = json.dumps({k: digest(v) for k, v in files.items()}, sort_keys=True).encode()
    require(sum(map(len, files.values())) < service.LIMIT, "oversized_release")
    with Path(output).open("xb") as raw, gzip.GzipFile(filename="", fileobj=raw, mode="wb", mtime=0) as gz:
        with tarfile.open(mode="w", fileobj=gz) as archive:
            for name, data in sorted(files.items()):
                item = tarfile.TarInfo(name)
                item.size = len(data)
                archive.addfile(item, io.BytesIO(data))
    return digest(Path(output).read_bytes())


def read_bundle(bundle):
    path = Path(bundle).resolve()
    allowed = {*FILES, *HELPERS, INDEX}
    files = {}
    total = 0
    if path.is_dir():
        for name in allowed:
            file = safe(path, name)
            total += file.stat().st_size
            require(file.is_file() and total < service.LIMIT, "invalid_release_file")
            files[name] = file.read_bytes()
    else:
        with tarfile.open(path, "r:gz") as archive:
            for item in archive:
                total += item.size
                require(item.isfile() and item.name in allowed and item.name not in files
                        and total < service.LIMIT, "invalid_archive")
                files[item.name] = archive.extractfile(item).read()
    require(set(files) == allowed, "incomplete_archive")
    require(json.loads(files.pop(INDEX)) == {k: digest(v) for k, v in files.items()}, "bundle_hash_mismatch")
    for name in HELPERS:
        require(files.pop(name) == Path(__file__).with_name(name).read_bytes(), "installer_mismatch")
    return files, validate(files)


def baseline_catalog(app):
    require(digest(safe(app, NATIVE).read_bytes()) == NATIVE_HASH, "native_baseline_mismatch")
    previous = {}
    for key, (version, sha) in PREVIOUS.items():
        info = json.loads(safe(app, f"assets/templates/{key}/template.json").read_bytes())
        require(info["id"] == key and info["packageVersion"] == version and info["sha256"] == sha
                and info["contract"] == service.CONTRACT and info["canvas"] == [1800, 2400],
                "previous_template_changed:" + key)
        previous[key] = info
    return previous


def preflight(bundle, app=APP):
    app = Path(app).resolve()
    files, added = read_bundle(bundle)
    previous = baseline_catalog(app)
    expected = {**previous, **added}
    if all(safe(app, n).is_file() and safe(app, n).read_bytes() == data for n, data in files.items()):
        service.check_service(expected)
        print("DAILY_THREE_ALREADY_INSTALLED")
        return None
    require(digest(safe(app, ROUTES).read_bytes()) == ROUTE_HASH, "route_baseline_mismatch")
    require(all(not safe(app, n).exists() for n in FILES if n != ROUTES), "daily_three_file_exists")
    service.check_service(previous)
    service.check_idle(app)
    print("DAILY_THREE_PREFLIGHT_OK", len(previous))
    return files, previous, expected


def snapshot(app, files, previous):
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    backup = safe(app.parent, "releases/" + PREFIX + stamp)
    origin = safe(app, ROUTES)
    meta = origin.stat()
    data = origin.read_bytes()
    require(digest(data) == ROUTE_HASH, "route_changed")
    backup.mkdir(mode=0o700, parents=True)
    (backup / Path(ROUTES).name).write_bytes(data)
    record = dict(kind=INDEX, catalog=previous, installed={k: digest(v) for k, v in files.items()},
                  old=dict(uid=meta.st_uid, gid=meta.st_gid, mode=stat.S_IMODE(meta.st_mode)))
    (backup / "restore.json").write_text(json.dumps(record))
    return backup, record


def restore(app, backup, record, applied):
    require(record["kind"] == INDEX and set(record["installed"]) == set(FILES), "wrong_restore_manifest")
    original = safe(backup, Path(ROUTES).name).read_bytes()
    require(digest(original) == ROUTE_HASH, "damaged_backup")
    paths = {name: safe(app, name) for name in reversed(applied)}
    for name, path in paths.items():
        require(path.is_file() and digest(path.read_bytes()) == record["installed"][name], "changed_since_release")
    for name, path in paths.items():
        if name == ROUTES:
            service.replace(path, original, record["old"])
        else:
            path.unlink()
    if ROUTES in paths:
        service.restart(record["catalog"])
    print("DAILY_THREE_ROLLED_BACK", backup)


def install(bundle, app=APP):
    app = Path(app).resolve()
    pending = preflight(bundle, app)
    if not pending:
        return None
    files, previous, expected = pending
    backup, record = snapshot(app, files, previous)
    print("DAILY_THREE_BACKUP", backup, flush=True)
    applied = []
    try:
        for name in FILES:
            path = safe(app, name)
            if name == ROUTES:
                require(baseline_catalog(app) == previous, "catalog_changed")
                service.check_idle(app)
                require(digest(path.read_bytes()) == ROUTE_HASH, "route_changed")
            else:
                require(not path.exists(), "daily_three_file_exists")
            service.replace(path, files[name], record["old"] if name == ROUTES else None)
            applied.append(name)
        require(all(safe(app, n).read_bytes() == data for n, data in files.items()), "post_write_mismatch")
        service.restart(expected)
    except BaseException:
        restore(app, backup, record, applied)
        raise
    print("DAILY_THREE_CATALOG_READY", " ".join(sorted(expected)))
    print("DISPLAY_ACCEPTANCE_PENDING")
    return backup


def rollback(backup, app=APP):
    app, backup = Path(app).resolve(), Path(backup).resolve()
    require(backup.parent == app.parent / "releases" and backup.name.startswith(PREFIX),
            "invalid_backup_directory")
    record = json.loads(safe(backup, "restore.json").read_bytes())
    require(baseline_catalog(app) == record["catalog"], "catalog_changed")
    service.check_idle(app)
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
        files, added = read_bundle(args.bundle)
        print("DAILY_THREE_VERIFIED", *sorted(added), len(files), digest(files[ROUTES]))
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
