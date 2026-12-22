"""Add four native templates to a selection service with the two original templates.

pack and verify run offline. install and rollback use only the local health and
catalog GET endpoints, and restart photowall-selection. No generation or model
requests are made. Verify the archive SHA-256 before running the bundled script.
"""

import argparse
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
BASELINE = "a562e7ec5a21ba450c3548a8d3da30bae400289ccc06c551e725240cf31f8267"
ROUTES = "backend/daily_template_routes.py"
NATIVE = "backend/daily_native.py"
SCRIPT = "install_daily_extension.py"
INDEX = "daily-extension-files.json"
CONTRACT = "daily-template-v1"
CATALOG = "/api/selection/daily-template/catalog"
STICKER = "sticker_model_1"
GRID = "colorwalk_model_2"
OLD = {"colorwalk_model_1": ("color", "cloud-png"), "cool_model_1": ("abstract", "ios-svg")}
NEW = {STICKER: ("abstract", "ios-sticker"), GRID: ("color", "ios-color-grid")}
# Keep OLD + NEW as the exact four-template baseline used by install_petshare.py.
PET = "petshare_model_1"
CHRISTMAS = "christmas_model_1"
EXTENSIONS = {**NEW, PET: ("pets", "ios-pet-stare"), CHRISTMAS: ("christmas", "ios-christmas")}
PET_MODULE = "backend/petshare.py"
CHRISTMAS_MODULE = "backend/christmas.py"
MODULES = (NATIVE, ROUTES, PET_MODULE, CHRISTMAS_MODULE)
HELPERS = (SCRIPT, "install_petshare.py", "install_christmas.py")
# Freeze the designer-supplied inventory as well as the enclosing ZIP identity.
# Nothing discovered in an unlisted folder gets added to the upload.
ORIGINAL = {
    STICKER: ("0.2.5", "交付校验.json",
              "f64d7b8f718b3852e4ad1f2d5c1d4557e59ead0f200c774a19698132506fc5cd",
              "1e2c8e06a4aac9485744a03d4e0ced9862853def2206424a007c87257b63f9ce"),
    GRID: ("0.4.0", "package-manifest.json",
           "4cd250540a67c16d5ef2b5be1f36cf2605e8ab9533696d5b5bf2f07b576bb47f",
           "9aa70dd22d63dd53442c5c98af0a86f9c01e14c424ffed7f9591d532291d0cc6"),
}
SHA = re.compile(r"[a-f0-9]{64}")
PRIVATE = re.compile(rb"/Users/|/private/var/|https?://ws-[a-z0-9]{10,}|"
                     rb"\b(?:sk-|gh[pso]_|LTAI)[a-zA-Z0-9_-]{16,}|-----BEGIN [A-Z ]*PRIVATE KEY-----")
LIMIT = 16 * 1024 * 1024
MAX_FILES = 62 + len(HELPERS) + 1  # service files, helpers, checksums
# This combined tree includes Colorwalk 0.4.0. The standalone Christmas
# delta is deliberately limited to its own Colorwalk 0.3.3 baseline.
COMBINED_NATIVE = "1928faf41f06839ff105e8e94e29c2f19b773af837aa23af2e91f915d0845fb0"
COMBINED_ROUTE = "89ac678c01e235136574ad6d80d10558ed9002c54113e43ffcf5606f3278e428"
DAILY_ALBUM_ROUTE = "2e04331a70e0fa3968f4d46d4b3391e5b399afffc414f3d4653ef291348a18be"


def require(value, reason):
    if not value:
        raise ValueError(reason)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def base(template):
    return "assets/templates/" + template


def safe(root, name):
    p = Path(name)
    require(p.parts and not p.is_absolute() and ".." not in p.parts and p.as_posix() == name, "invalid_path")
    candidate = root / p
    require(candidate.resolve() == candidate, "symlink_in_path")
    return candidate


def christmas_release():
    # install_petshare.py also ships this helper in four-to-five releases.
    # Those bundles still work without the Christmas installer beside it.
    if __package__:
        from . import install_christmas
    else:
        import install_christmas
    return install_christmas


def collect(root, *, packaged=False):
    """Do not ship the Christmas desktop launcher, binary, source or test inputs."""
    files = {}
    for template in EXTENSIONS:
        if template == CHRISTMAS and not packaged:
            christmas = christmas_release()
            for name in (christmas.DESCRIPTOR, *christmas.ASSETS):
                files[name] = safe(root, name).read_bytes()
            continue
        folder = safe(root, base(template))
        require(folder.is_dir(), "missing_template_folder")
        for path in folder.rglob("*"):
            if path.name == ".DS_Store" or "__pycache__" in path.parts:
                continue
            require(not path.is_symlink(), "symlink_in_package")
            if not path.is_dir():
                require(path.is_file() and path.stat().st_size < LIMIT, "invalid_package_file")
                files[path.relative_to(root).as_posix()] = path.read_bytes()
    for name in MODULES:
        files[name] = safe(root, name).read_bytes()
    return files


def descriptor(template, raw):
    info = json.loads(raw)
    category, renderer = (EXTENSIONS if template in EXTENSIONS else OLD)[template]
    theme = "pets" if template == PET else "daily"
    require(info.get("id") == template and info.get("category") == category
            and info.get("theme") == theme and info.get("renderer") == renderer
            and info.get("canvas") == [1800, 2400] and info.get("contract") == CONTRACT
            and info.get("packageVersion") and SHA.fullmatch(info.get("sha256", "")), "invalid_descriptor")
    return info


def validate_christmas(files):
    # Share the immutable snapshot and archive identities with the independent
    # installer. Pin the complete combined native module separately below.
    christmas = christmas_release()
    require(set(files) == set(christmas.FILES), "unexpected_release_files")
    for name, sha in christmas.ASSETS.items():
        require(digest(files[name]) == sha, "asset_changed:" + name)
    raw = files[christmas.DESCRIPTOR]
    info = descriptor(CHRISTMAS, raw)
    require(info.get("title") == "圣诞限定" and info["packageVersion"] == "1.0.0"
            and info["sha256"] == christmas.SOURCE_HASH, "wrong_christmas_descriptor")
    require(not PRIVATE.search(raw), "private_descriptor")
    require(CHRISTMAS.encode() in files[CHRISTMAS_MODULE] and b"christmas" in files[NATIVE],
            "missing_christmas_registration")
    return info


def validate(files, *, include_daily_album=False):
    # The standalone four-to-five installer imports our service helpers. Import
    # its pinned Pet Stare verifier only when checking a combined release.
    if __package__:
        from . import install_petshare as pet
    else:
        import install_petshare as pet
    pet_files = {k: v for k, v in files.items() if k in (NATIVE, PET_MODULE) or k.startswith(pet.PREFIX)}
    christmas = christmas_release()
    christmas_files = {k: v for k, v in files.items() if k in christmas.FILES}
    expected = {PET: pet.validate(pet_files), CHRISTMAS: validate_christmas(christmas_files)}
    # The standalone six-template bundle must never ship a route importing
    # daily_album. Only the full installer validates its additional modules.
    route_hash = DAILY_ALBUM_ROUTE if include_daily_album else COMBINED_ROUTE
    require(digest(files[NATIVE]) == COMBINED_NATIVE and digest(files[ROUTES]) == route_hash,
            "unexpected_combined_service")
    names = {ROUTES, *pet_files, *christmas_files}
    for template, (version, manifest_name, fingerprint, archive_hash) in ORIGINAL.items():
        prefix = base(template) + "/package/"
        info_name = base(template) + "/template.json"
        info = descriptor(template, files[info_name])
        require(info["packageVersion"] == version and info["sha256"] == archive_hash, "wrong_source_zip")
        require(not PRIVATE.search(files[info_name]), "private_descriptor")
        manifest = files[prefix + manifest_name]
        require(digest(manifest) == fingerprint, "wrong_handoff_manifest")
        names.update((info_name, prefix + manifest_name))
        declared = json.loads(manifest)
        for row in declared["files"]:
            name = prefix + row["path"]
            require(name in files and digest(files[name]) == row["sha256"], "handoff_file_mismatch")
            names.add(name)
        if template == STICKER:
            inventory = prefix + "交付清单.json"
            require(digest(files[inventory]) == declared["inventorySha256"], "wrong_sticker_inventory")
            names.add(inventory)
        expected[template] = info
    require(names == set(files), "unexpected_release_files")
    require(b"daily_native" in files[ROUTES] and digest(files[ROUTES]) != BASELINE, "unmodified_route")
    for name, data in files.items():
        if name in MODULES:
            require(data.strip() and not PRIVATE.search(data), "invalid_service_code")
        if name.endswith(".py"):
            compile(data, name, "exec")
    return expected


def pack(root, output):
    files = collect(Path(root).resolve())
    validate(files)
    files.update({name: Path(__file__).with_name(name).read_bytes() for name in HELPERS})
    index = {name: digest(data) for name, data in sorted(files.items())}
    files[INDEX] = (json.dumps(index, ensure_ascii=False, indent=2) + "\n").encode()
    require(len(files) <= MAX_FILES and sum(map(len, files.values())) < LIMIT, "oversized_release")
    # Write no host timestamps, absolute names, UID/GID, extended attributes or owner names.
    with Path(output).open("xb") as raw, gzip.GzipFile(filename="", fileobj=raw, mode="wb", mtime=0) as gz:
        with tarfile.open(mode="w", fileobj=gz) as archive:
            for name, data in sorted(files.items()):
                item = tarfile.TarInfo(name)
                item.size = len(data)
                item.mode = 0o644
                archive.addfile(item, io.BytesIO(data))
    return digest(Path(output).read_bytes())


def read_bundle(bundle):
    path = Path(bundle).resolve()
    if path.is_dir():
        files = collect(path, packaged=True)
        for name in (*HELPERS, INDEX):
            files[name] = safe(path, name).read_bytes()
    else:
        files = {}
        total = 0
        with tarfile.open(path, "r:gz") as archive:
            for item in archive:
                total += item.size
                require(item.isfile() and item.name not in files and len(files) < MAX_FILES
                        and total < LIMIT, "invalid_archive")
                # The verifier never extracts a member to the filesystem.
                files[item.name] = archive.extractfile(item).read()
    index = json.loads(files.pop(INDEX))
    require(index == {name: digest(data) for name, data in files.items()}, "bundle_hash_mismatch")
    for name in HELPERS:
        require(files.pop(name) == Path(__file__).with_name(name).read_bytes(), "installer_mismatch")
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
        require((template != CHRISTMAS or row.get("title") == expected[template]["title"])
                and all(row.get(k) == expected[template][k] for k in
                    ("theme", "category", "contract", "packageVersion", "renderer", "sha256", "canvas"))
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


def previous_catalog(app, *, include_petshare=False, include_christmas=False):
    expected = {}
    for template in {**OLD, **EXTENSIONS}:
        if (template == PET and not include_petshare) or (template == CHRISTMAS and not include_christmas):
            continue
        path = safe(app, base(template) + "/template.json")
        if template in OLD or path.exists():
            expected[template] = descriptor(template, path.read_bytes())
    return expected


def snapshot(app, changes, previous, *, kind=None):
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    backup = safe(app.parent, "releases/daily-extension-" + stamp)
    backup.mkdir(mode=0o700, parents=True)
    entries = {}
    for name, content in changes.items():
        path = safe(app, name)
        entry = {"installed": digest(content), "old": None}
        if path.exists():
            old = path.stat()
            data = path.read_bytes()
            saved = backup / name
            saved.parent.mkdir(parents=True, exist_ok=True)
            saved.write_bytes(data)
            entry["old"] = {"digest": digest(data), "uid": old.st_uid, "gid": old.st_gid,
                            "mode": stat.S_IMODE(old.st_mode)}
        entries[name] = entry
    record = {"catalog": previous, "changes": entries}
    if kind:
        record["kind"] = kind
    (backup / "restore.json").write_text(json.dumps(record))
    return backup, entries


def restore(app, backup, changes, previous):
    actions = []
    for name, entry in reversed(list(changes.items())):
        require(name in MODULES or any(name.startswith(base(t) + "/") for t in EXTENSIONS),
                "invalid_restore_path")
        path = safe(app, name)
        require(path.is_file() and digest(path.read_bytes()) == entry["installed"], "changed_since_release")
        old = entry["old"]
        data = safe(backup, name).read_bytes() if old else None
        if old:
            require(digest(data) == old["digest"], "damaged_backup")
        actions.append((path, data, old))
    for path, data, old in actions:
        if old:
            replace(path, data, old)
        else:
            path.unlink()
    if actions:
        restart(previous)
    print("DAILY_EXTENSION_ROLLED_BACK", backup)


def rollback(backup, app=APP):
    app = Path(app).resolve()
    backup = Path(backup).resolve()
    require(backup.parent == app.parent / "releases" and backup.name.startswith("daily-extension-"),
            "invalid_backup_directory")
    record = json.loads(safe(backup, "restore.json").read_bytes())
    # Older extensions had no kind. The standalone Pet Stare delta shares the
    # backup location but must use its own stricter baseline and idle checks.
    if any(n in (PET_MODULE, CHRISTMAS_MODULE) or n.startswith((base(PET) + "/", base(CHRISTMAS) + "/"))
           for n in record["changes"]):
        require(record.get("kind") == INDEX, "not_daily_extension_backup")
    restore(app, backup, record["changes"], record["catalog"])


def install(bundle, app=APP, baseline=BASELINE):
    app = Path(app).resolve()
    files, added = read_bundle(bundle)
    require(SHA.fullmatch(baseline), "invalid_baseline")
    require(all(safe(app, name).is_file() for name in (ROUTES, "backend/selection_gateway.py")),
            "existing_selection_required")
    original = digest(safe(app, ROUTES).read_bytes())
    previous = previous_catalog(app, include_petshare=True, include_christmas=True)
    expected = {**previous, **added}
    # Write the route last, after all modules and template data on which it depends.
    changes = {}
    for name in sorted(files, key=lambda n: (n == ROUTES, n == NATIVE, n)):
        path = safe(app, name)
        if not path.exists() or path.read_bytes() != files[name]:
            changes[name] = files[name]
    if not changes:
        check_service(expected)
        print("DAILY_EXTENSION_ALREADY_INSTALLED")
        return None
    require(original == baseline, "route_baseline_mismatch")
    check_service(previous)
    backup, entries = snapshot(app, changes, previous, kind=INDEX)
    applied = {}
    print("DAILY_EXTENSION_BACKUP", backup, flush=True)
    try:
        require(digest(safe(app, ROUTES).read_bytes()) == baseline, "route_changed")
        for name, content in changes.items():
            replace(safe(app, name), content, entries[name]["old"])
            applied[name] = entries[name]
        for name, content in files.items():
            require(safe(app, name).read_bytes() == content, "post_write_mismatch")
        restart(expected)
    except BaseException:
        print("DAILY_EXTENSION_ROLLBACK", backup, flush=True)
        restore(app, backup, applied, previous)
        raise
    print("DAILY_EXTENSION_CATALOG_READY", " ".join(sorted(expected)))
    print("DISPLAY_ACCEPTANCE_PENDING")
    return backup


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    build = commands.add_parser("pack", help="Write a new .tar.gz without overwriting an existing file.")
    build.add_argument("output", type=Path)
    build.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    commands.add_parser("verify").add_argument("bundle", type=Path)
    deploy = commands.add_parser("install")
    deploy.add_argument("bundle", type=Path)
    deploy.add_argument("--baseline", default=BASELINE, help="Exact SHA-256 of the verified live route before install.")
    commands.add_parser("rollback").add_argument("backup", type=Path)
    args = parser.parse_args()
    if args.action == "pack":
        print("ARCHIVE_SHA256", pack(args.root, args.output))
    elif args.action == "verify":
        files, expected = read_bundle(args.bundle)
        print("VERIFIED", len(files), "files", " ".join(sorted(expected)))
        print("ROUTE_SHA256", digest(files[ROUTES]))
    else:
        fd = os.open(APP, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if args.action == "install":
                install(args.bundle, baseline=args.baseline)
            else:
                rollback(args.backup)
        finally:
            os.close(fd)


if __name__ == "__main__":
    main()
