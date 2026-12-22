"""Offline pack/verify and guarded addition of Pet Stare to the four-template host.

Compare the SHA-256 printed by pack before unpacking in a new private directory.
Run install_petshare.py verify . and then install_petshare.py install . there.
Only the selection worker is restarted. No model calls or test Drops are made.
"""

import argparse
import fcntl
import gzip
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import time

if __package__:
    from . import install_daily_extension as service
else:
    import install_daily_extension as service


require, digest, safe = service.require, service.digest, service.safe
NATIVE, ROUTES = service.NATIVE, service.ROUTES
BASELINE = "fd2e87fd11d3953a6f603552f7cbca5c0ddd7e0c301f147df731e55a7c055f2b"
# This standalone bundle has no Christmas module. Only the verified five-template
# registration may be packed, even if a newer service also imports petshare.
FIVE_NATIVE = "f96603bf913797c8e70a92cff2f887504320c0c814f3e0de743bb10d216930cd"
# Exact digest of the shipped 0.3.0 manifest, including both historical helpers.
LEGACY_INDEX = "d4dea708513af07f935cc33e4c24fef27996d522b9c3d8f71cafb24d8bd6caaf"
ROUTE_HASH = "e285b4ecd156800235af874981a7dfa8143d4aa423d78565ae4ff0f9a19d35d9"
# The four-to-five delta never replaces either installed package. Its
# reviewed baseline must not track the current combined installer's ORIGINAL.
PREVIOUS_NATIVE = {
    service.STICKER: ("0.2.5", "1e2c8e06a4aac9485744a03d4e0ced9862853def2206424a007c87257b63f9ce"),
    service.GRID: ("0.3.3", "ec26e392e977130faa6b2c5aa7748254c6a5bda2c9ebfcb3b0195c3953994b9d"),
}
SOURCE_HASH = "3c54e6dcf9cc90b53cf8764be6a81c2c040900abd7684f8ed0952d7d2cc99782"
MANIFEST_HASH = "ff82a5e8f3cc58b6fd410950e7b3c7508c0fcf714fde1cf0c47705336badd468"
TEMPLATE = "petshare_model_1"
MODULE = "backend/petshare.py"
PREFIX = service.base(TEMPLATE) + "/"
DESCRIPTOR = PREFIX + "template.json"
PACKAGE = PREFIX + "package/"
MANIFEST = PACKAGE + "manifest.json"
INDEX = "petshare-release.json"
SCRIPT = "install_petshare.py"
HELPERS = (SCRIPT, service.SCRIPT)
DATA = Path("/opt/photowall-data")


def inventory(manifest):
    require(digest(manifest) == MANIFEST_HASH, "wrong_petshare_manifest")
    return {PACKAGE + name: sha for name, sha in json.loads(manifest)["files"].items()}


def validate(files):
    expected = inventory(files[MANIFEST])
    require(set(files) == {NATIVE, MODULE, DESCRIPTOR, MANIFEST, *expected}, "unexpected_release_files")
    for name, sha in expected.items():
        require(digest(files[name]) == sha, "petshare_file_mismatch:" + name)
    info = json.loads(files[DESCRIPTOR])
    require(info.get("id") == TEMPLATE and info.get("packageVersion") == "0.3.0"
            and info.get("sha256") == SOURCE_HASH and info.get("contract") == service.CONTRACT
            and info.get("category") == info.get("theme") == "pets"
            and info.get("renderer") == "ios-pet-stare" and info.get("canvas") == [1800, 2400],
            "wrong_petshare_descriptor")
    require(digest(files[NATIVE]) != BASELINE and b"petshare" in files[NATIVE]
            and TEMPLATE.encode() in files[MODULE] + files[NATIVE], "missing_petshare_registration")
    for name in (NATIVE, MODULE, DESCRIPTOR):
        require(files[name].strip() and not service.PRIVATE.search(files[name]), "invalid_service_file")
    for name, data in files.items():
        if name.endswith(".py"):
            compile(data, name, "exec")
    return info


def collect(root):
    manifest = safe(root, MANIFEST).read_bytes()
    names = [DESCRIPTOR, NATIVE, MODULE, *inventory(manifest)]
    return {MANIFEST: manifest, **{name: safe(root, name).read_bytes() for name in names}}


def pack(root, output):
    root = Path(root).resolve()
    require(digest(safe(root, ROUTES).read_bytes()) == ROUTE_HASH, "unexpected_local_route")
    files = collect(root)
    require(digest(files[NATIVE]) == FIVE_NATIVE, "expected_five_template_native")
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
    if path.is_dir():
        files = collect(path)
        files.update({name: safe(path, name).read_bytes() for name in (*HELPERS, INDEX)})
    else:
        files = {}
        total = 0
        with tarfile.open(path, "r:gz") as archive:
            for item in archive:
                total += item.size
                require(item.isfile() and item.name not in files and len(files) < 32
                        and total < service.LIMIT, "invalid_archive")
                files[item.name] = archive.extractfile(item).read()
    index = files.pop(INDEX)
    require(json.loads(index) == {k: digest(v) for k, v in files.items()}, "bundle_hash_mismatch")
    for name in HELPERS:
        helper = files.pop(name)
        require(digest(index) == LEGACY_INDEX or helper == Path(__file__).with_name(name).read_bytes(),
                "installer_mismatch")
    require(digest(files[NATIVE]) == FIVE_NATIVE, "expected_five_template_native")
    return files, validate(files)


def check_idle(app):
    """Fail closed for live locks and recent unfinished work without logging private data."""
    jobs = DATA / "daily-template-jobs"
    require(jobs.is_dir(), "missing_daily_jobs_directory")
    publications = app.parent / "state/publish-tasks"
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
            require(receipt["state"] in {"accepted", "rejected", "cancelled"}, "pending_publication")
    # The five-pet worker also stores 15-minute sessions in memory only.
    logs = subprocess.run(["journalctl", "-q", "-u", "photowall-selection", "--since", "15 min ago",
                           "--no-pager", "-o", "cat"], check=True, timeout=15, stdout=subprocess.PIPE)
    require(b"/api/selection/five-pet" not in logs.stdout, "recent_five_pet_request")


def baseline_catalog(app):
    require(digest(safe(app, ROUTES).read_bytes()) == ROUTE_HASH, "route_baseline_mismatch")
    previous = service.previous_catalog(app)
    require(set(previous) == {*service.OLD, *service.NEW}, "missing_previous_templates")
    for template, (version, sha) in PREVIOUS_NATIVE.items():
        require(previous[template]["packageVersion"] == version and previous[template]["sha256"] == sha,
                "existing_native_version_mismatch")
    return previous


def restore(app, backup, changes, previous):
    actions = []
    for name, entry in reversed(list(changes.items())):
        path = safe(app, name)
        require(path.is_file() and digest(path.read_bytes()) == entry["installed"], "changed_since_release")
        old = entry["old"]
        if name == NATIVE:
            original = safe(backup, name).read_bytes()
            require(old and digest(original) == old["digest"] == BASELINE, "damaged_backup")
            actions.append((path, original, old))
        else:
            require(old is None and (name == MODULE or name.startswith(PREFIX)), "invalid_new_path")
            actions.append((path, None, None))
    for path, data, meta in actions:
        if meta:
            service.replace(path, data, meta)
        else:
            path.unlink()
    if NATIVE in changes:
        service.restart(previous)
    print("PETSHARE_ROLLED_BACK", backup)


def install(bundle, app=service.APP):
    app = Path(app).resolve()
    files, info = read_bundle(bundle)
    previous = baseline_catalog(app)
    expected = {**previous, TEMPLATE: info}
    if all(safe(app, n).is_file() and safe(app, n).read_bytes() == data for n, data in files.items()):
        service.check_service(expected)
        print("PETSHARE_ALREADY_INSTALLED")
        return None
    require(digest(safe(app, NATIVE).read_bytes()) == BASELINE, "native_baseline_mismatch")
    require(all(not safe(app, n).exists() for n in files if n != NATIVE), "petshare_file_exists")
    service.check_service(previous)
    check_idle(app)
    ordered = {name: files[name] for name in sorted(files, key=lambda n: (n == NATIVE, n))}
    backup, entries = service.snapshot(app, ordered, previous)
    print("PETSHARE_BACKUP", backup, flush=True)
    applied = {}
    try:
        for name, data in ordered.items():
            path = safe(app, name)
            if name == NATIVE:
                require(digest(path.read_bytes()) == BASELINE == entries[name]["old"]["digest"], "native_changed")
                require(baseline_catalog(app) == previous, "catalog_changed")
                check_idle(app)
            else:
                require(not path.exists(), "petshare_file_exists")
            service.replace(path, data, entries[name]["old"])
            applied[name] = entries[name]
        require(all(safe(app, n).read_bytes() == data for n, data in files.items()), "post_write_mismatch")
        service.restart(expected)
    except BaseException:
        restore(app, backup, applied, previous)
        raise
    print("PETSHARE_CATALOG_READY", " ".join(sorted(expected)))
    print("DISPLAY_ACCEPTANCE_PENDING")
    return backup


def rollback(backup, app=service.APP):
    app, backup = Path(app).resolve(), Path(backup).resolve()
    require(backup.parent == app.parent / "releases" and backup.name.startswith("daily-extension-"),
            "invalid_backup_directory")
    record = json.loads(safe(backup, "restore.json").read_bytes())
    changes = record["changes"]
    require({MANIFEST, NATIVE, MODULE, DESCRIPTOR} <= set(changes), "not_petshare_backup")
    require(set(changes) == {MANIFEST, NATIVE, MODULE, DESCRIPTOR, *inventory(safe(app, MANIFEST).read_bytes())},
            "invalid_restore_paths")
    previous = baseline_catalog(app)
    require(previous == record["catalog"], "catalog_changed")
    check_idle(app)
    restore(app, backup, changes, previous)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    build = commands.add_parser("pack")
    build.add_argument("output", type=Path)
    build.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    for action in ("verify", "install"):
        commands.add_parser(action).add_argument("bundle", type=Path)
    commands.add_parser("rollback").add_argument("backup", type=Path)
    args = parser.parse_args()
    if args.action == "pack":
        print("ARCHIVE_SHA256", pack(args.root, args.output))
    elif args.action == "verify":
        files, info = read_bundle(args.bundle)
        print("PETSHARE_VERIFIED", info["packageVersion"], len(files), digest(files[NATIVE]))
    else:
        lock = os.open(service.APP, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if args.action == "install":
                install(args.bundle)
            else:
                rollback(args.backup)
        finally:
            os.close(lock)


if __name__ == "__main__":
    main()
