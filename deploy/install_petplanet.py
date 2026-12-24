"""Upgrade the existing Pet Planet 1.1.1 registration to 1.2.0 on the scheduled host.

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
ID = "petplanet_model_1"
BASE = f"assets/templates/{ID}/"
ALBUM = "backend/daily_album.py"
DESCRIPTOR, MANIFEST = BASE + "template.json", BASE + "package/manifest.json"
OLD_PINS = {
    DESCRIPTOR: "7de09727b499d3819c25b8f6943b52bf75018f1703e1a8606cabecb6862d6d18",
    MANIFEST: "5da5bdbafa6f10d3bb72c09d24b07c1c2b3ecadc8800ac154c5df22ee0bf34a6",
    ALBUM: "b9955bc63877440a25ae7133c29ab1b276aae1978b3e322807d2817da25f9ea8",
}
PINS = {
    DESCRIPTOR: "cdad924f368a3ee625975c18d7801e8cda66cdc5396c3aa62487693a3ebfe365",
    MANIFEST: "96bacc29879edb3d8c4486c82c03805741be013e04afa7202b3628b435d8b05c",
    ALBUM: "8ec6fc3a7f6cfffaa71e8c6998a9c68224f7eeec03335d3b253eb9a67e5fc24e",
}
SCHEDULED_ROUTE = "d414681801989322c8f07f913c7341ce0c1d22cf325092badb30d1f9bfdff2c7"
BASELINE = {
    service.NATIVE: "1928faf41f06839ff105e8e94e29c2f19b773af837aa23af2e91f915d0845fb0",
    service.ROUTES: "2e04331a70e0fa3968f4d46d4b3391e5b399afffc414f3d4653ef291348a18be",
}
PREVIOUS = {
    "go_model_1": "a276e31d0f8063408bacf0ebf205e126cc01d2b8f7062fc95966c2a1b2b36372",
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
# Activate the new descriptor last. A mixed release fails readiness checks.
FILES = (ALBUM, MANIFEST, DESCRIPTOR)
HELPERS = ("install_petplanet.py", service.SCRIPT)
INDEX = "petplanet-120-release.json"
PREFIX = "petplanet-120-"


def validate(files):
    require(set(files) == set(PINS), "unexpected_release_files")
    for name, data in files.items():
        require(digest(data) == PINS[name], "unexpected_release_content:" + name)
    compile(files[ALBUM], ALBUM, "exec")
    info = json.loads(files[DESCRIPTOR])
    require(info["id"] == ID and info["title"] == "宠物星球" and info["category"] == "pets"
            and info["packageVersion"] == "1.2.0" and info["renderer"] == "ios-pet-planet"
            and info["assetManifestSHA256"] == PINS[MANIFEST] and set(json.loads(files[MANIFEST])) == {"layout.json"},
            "planet_descriptor_mismatch")
    return info


def baseline_catalog(app):
    for name, sha in BASELINE.items():
        # Both reviewed route versions support the album protocol. Neither is replaced.
        allowed = {sha, SCHEDULED_ROUTE} if name == service.ROUTES else {sha}
        require(digest(safe(app, name).read_bytes()) in allowed, "service_baseline_mismatch:" + name)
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


def check_idle(app):
    service.check_idle(app)
    for lock in (app.parent / "state/cloud-daily").glob("*.lock"):
        if lock.name == "worker.lock":  # Held throughout the scheduler's lifetime.
            continue
        with lock.open("rb") as stream:
            try:
                fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise ValueError("cloud_daily_busy") from None


def target_catalog(app):
    # Package assembly can use the archived route. This host has the scheduler.
    require(digest(safe(app, service.ROUTES).read_bytes()) == SCHEDULED_ROUTE, "wrong_live_route")
    return baseline_catalog(app)


def preflight(bundle, app=APP):
    app = Path(app).resolve()
    files, added = read_bundle(bundle)
    base = target_catalog(app)
    expected = {**base, ID: added}
    current = {name: safe(app, name).read_bytes() for name in FILES}
    if current == files:
        service.check_service(expected)
        print("PETPLANET_ALREADY_INSTALLED", added["packageVersion"])
        return None
    require({n: digest(raw) for n, raw in current.items()} == OLD_PINS, "wrong_planet_baseline")
    previous = {**base, ID: json.loads(current[DESCRIPTOR])}
    service.check_service(previous)
    check_idle(app)
    print("PETPLANET_PREFLIGHT_OK", len(previous), previous[ID]["packageVersion"], added["packageVersion"])
    return files, previous, expected


def snapshot(app, previous):
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    backup = safe(app.parent, "releases/" + PREFIX + stamp)
    backup.mkdir(mode=0o700, parents=True)
    metadata = {}
    for name in FILES:
        path = safe(app, name)
        data = path.read_bytes()
        require(digest(data) == OLD_PINS[name], "planet_file_changed:" + name)
        meta = path.stat()
        metadata[name] = dict(uid=meta.st_uid, gid=meta.st_gid, mode=stat.S_IMODE(meta.st_mode))
        saved = safe(backup, name)
        saved.parent.mkdir(parents=True, exist_ok=True)
        saved.write_bytes(data)
        require(digest(saved.read_bytes()) == OLD_PINS[name], "damaged_backup")
    record = dict(kind=INDEX, catalog=previous, installed=PINS, old=metadata)
    (backup / "restore.json").write_text(json.dumps(record))
    return backup, record


def restore(app, backup, record, applied):
    require(record["kind"] == INDEX and record["installed"] == PINS, "wrong_restore_manifest")
    original = {name: safe(backup, name).read_bytes() for name in FILES}
    require({n: digest(v) for n, v in original.items()} == OLD_PINS, "damaged_backup")
    for name in applied:
        require(digest(safe(app, name).read_bytes()) == PINS[name], "changed_since_release")
    for name in reversed(applied):
        service.replace(safe(app, name), original[name], record["old"][name])
    if applied:
        require(all(safe(app, n).read_bytes() == original[n] for n in FILES), "failed_rollback")
        service.restart(record["catalog"])
    print("PETPLANET_ROLLED_BACK", backup)


def install(bundle, app=APP):
    app = Path(app).resolve()
    pending = preflight(bundle, app)
    if not pending:
        return None
    files, previous, expected = pending
    backup, record = snapshot(app, previous)
    print("PETPLANET_BACKUP", backup, flush=True)
    applied = []
    try:
        require(target_catalog(app) == {k: v for k, v in previous.items() if k != ID}, "catalog_changed")
        check_idle(app)
        for name in FILES:
            path = safe(app, name)
            require(digest(path.read_bytes()) == OLD_PINS[name], "planet_file_changed:" + name)
            service.replace(path, files[name], record["old"][name])
            applied.append(name)
        require(all(safe(app, n).read_bytes() == data for n, data in files.items()), "post_write_mismatch")
        service.restart(expected)
    except BaseException:
        restore(app, backup, record, applied)
        raise
    print("PETPLANET_CATALOG_READY", expected[ID]["packageVersion"], " ".join(sorted(expected)))
    print("DISPLAY_ACCEPTANCE_PENDING")
    return backup


def rollback(backup, app=APP):
    app, backup = Path(app).resolve(), Path(backup).resolve()
    require(backup.parent == app.parent / "releases" and backup.name.startswith(PREFIX),
            "invalid_backup_directory")
    record = json.loads(safe(backup, "restore.json").read_bytes())
    require({**target_catalog(app), ID: json.loads(safe(backup, DESCRIPTOR).read_bytes())}
            == record["catalog"], "catalog_changed")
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
        files, added = read_bundle(args.bundle)
        print("PETPLANET_VERIFIED", added["id"], added["packageVersion"], len(files), digest(files[ALBUM]))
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
