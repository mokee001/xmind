"""Add gogo (go_model_1) 1.0.2 to the nine-template service at 1f2ec56.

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
APP = service.APP
ID = "go_model_1"
BASE = f"assets/templates/{ID}/"
ALBUM = "backend/daily_album.py"
PREVIOUS_ALBUM = "29a14372201637584ec88dd7ff5f4ab56c19f03646c310082dd48929afa7e9b0"
DESCRIPTOR, MANIFEST = BASE + "template.json", BASE + "package/manifest.json"
PINS = {
    DESCRIPTOR: "a276e31d0f8063408bacf0ebf205e126cc01d2b8f7062fc95966c2a1b2b36372",
    MANIFEST: "b241ac8362e58d4b7250dfc7146eaa2f6192ca4b2af142c2db07d61933433b4d",
    ALBUM: "8344db6902db00e7e904f19b10d35cbd4cf00b6021c8a951f2fa8f2a2efd35fd",
}
BASELINE = {
    service.NATIVE: "1928faf41f06839ff105e8e94e29c2f19b773af837aa23af2e91f915d0845fb0",
    service.ROUTES: "2e04331a70e0fa3968f4d46d4b3391e5b399afffc414f3d4653ef291348a18be",
}
PREVIOUS = {
    "calendar_model_1": "ad8c80b4bd57535d3761b478a270b95889740aab5db68f299d311d3aa2cb8850",
    "christmas_model_1": "ca0b43891f61778522046856630e9113736cdb5d9796f63506b9d7ebb6e89a4b",
    "colorwalk_model_1": "fa4c33eb7c7592bd59a675370bcb12b0954ebdb181286b9d7b55eaabf820a30f",
    "colorwalk_model_2": "16a8beff951948588814b7592e68ccd10b0e6c3da30b4e359b3194d9d86ab44d",
    "cool_model_1": "2b244df68ec06d1ee1e30108f8eb5ad9775ae364d5be33ca19ea1b2b699af1f6",
    "dailylife_model_1": "8c2bbf01682f7fcf04a741e2672884595b5ea924ec706f5daabe75de2a78876e",
    "petshare_model_1": "b18c4ceaea68b56f48d19bc2f6044f8bc0ac23d4d49d72dfd8182d768bc4295e",
    "sticker_model_1": "e00e82bcd5a4afd556046b69963c6f0454e322745e89f27e2be3881077c841a6",
    "traveljournal_model_1": "1b5a5bd2a07df49234fab62aaf90744b248704038cf9d21dee311564d7338d4a"
}
# Publish the new registration only after both descriptors are in place.
FILES = (DESCRIPTOR, MANIFEST, ALBUM)
HELPERS = ("install_go_102.py", service.SCRIPT)
INDEX = "go-102-release.json"
PREFIX = "go-102-"


def validate(files):
    require(set(files) == set(PINS), "unexpected_release_files")
    for name, data in files.items():
        require(digest(data) == PINS[name], "unexpected_release_content:" + name)
    compile(files[ALBUM], ALBUM, "exec")
    info = json.loads(files[DESCRIPTOR])
    require(info["id"] == ID and info["title"] == "gogo" and info["category"] == "abstract"
            and info["packageVersion"] == "1.0.2" and info["renderer"] == "ios-go"
            and info["assetManifestSHA256"] == PINS[MANIFEST] and len(json.loads(files[MANIFEST])) == 8,
            "go_descriptor_mismatch")
    return info


def baseline_catalog(app):
    for name, sha in BASELINE.items():
        require(digest(safe(app, name).read_bytes()) == sha, "service_baseline_mismatch:" + name)
    previous = {}
    for key, sha in PREVIOUS.items():
        raw = safe(app, f"assets/templates/{key}/template.json").read_bytes()
        require(digest(raw) == sha, "previous_template_changed:" + key)
        previous[key] = json.loads(raw)
    return previous


def pack(root, output):
    root = Path(root).resolve()
    baseline_catalog(root)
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


def preflight(bundle, app=APP):
    app = Path(app).resolve()
    files, added = read_bundle(bundle)
    previous = baseline_catalog(app)
    expected = {**previous, ID: added}
    if all(safe(app, n).is_file() and safe(app, n).read_bytes() == data for n, data in files.items()):
        service.check_service(expected)
        print("GO_102_ALREADY_INSTALLED")
        return None
    require(digest(safe(app, ALBUM).read_bytes()) == PREVIOUS_ALBUM, "album_baseline_mismatch")
    require(all(not safe(app, n).exists() for n in FILES if n != ALBUM), "go_file_exists")
    service.check_service(previous)
    service.check_idle(app)
    print("GO_102_PREFLIGHT_OK", len(previous))
    return files, previous, expected


def snapshot(app, files, previous):
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    backup = safe(app.parent, "releases/" + PREFIX + stamp)
    origin = safe(app, ALBUM)
    meta = origin.stat()
    data = origin.read_bytes()
    require(digest(data) == PREVIOUS_ALBUM, "album_changed")
    backup.mkdir(mode=0o700, parents=True)
    (backup / Path(ALBUM).name).write_bytes(data)
    record = dict(kind=INDEX, catalog=previous, installed={k: digest(v) for k, v in files.items()},
                  old=dict(uid=meta.st_uid, gid=meta.st_gid, mode=stat.S_IMODE(meta.st_mode)))
    (backup / "restore.json").write_text(json.dumps(record))
    return backup, record


def restore(app, backup, record, applied):
    require(record["kind"] == INDEX and set(record["installed"]) == set(FILES), "wrong_restore_manifest")
    original = safe(backup, Path(ALBUM).name).read_bytes()
    require(digest(original) == PREVIOUS_ALBUM, "damaged_backup")
    paths = {name: safe(app, name) for name in reversed(applied)}
    for name, path in paths.items():
        require(path.is_file() and digest(path.read_bytes()) == record["installed"][name], "changed_since_release")
    for name, path in paths.items():
        if name == ALBUM:
            service.replace(path, original, record["old"])
        else:
            path.unlink()
    if ALBUM in paths:
        service.restart(record["catalog"])
    print("GO_102_ROLLED_BACK", backup)


def install(bundle, app=APP):
    app = Path(app).resolve()
    pending = preflight(bundle, app)
    if not pending:
        return None
    files, previous, expected = pending
    backup, record = snapshot(app, files, previous)
    print("GO_102_BACKUP", backup, flush=True)
    applied = []
    try:
        for name in FILES:
            path = safe(app, name)
            if name == ALBUM:
                require(baseline_catalog(app) == previous, "catalog_changed")
                service.check_idle(app)
                require(digest(path.read_bytes()) == PREVIOUS_ALBUM, "album_changed")
            else:
                require(not path.exists(), "go_file_exists")
            service.replace(path, files[name], record["old"] if name == ALBUM else None)
            applied.append(name)
        require(all(safe(app, n).read_bytes() == data for n, data in files.items()), "post_write_mismatch")
        service.restart(expected)
    except BaseException:
        restore(app, backup, record, applied)
        raise
    print("GO_102_CATALOG_READY", " ".join(sorted(expected)))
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
        print("GO_102_VERIFIED", added["id"], added["packageVersion"], len(files), digest(files[ALBUM]))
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
