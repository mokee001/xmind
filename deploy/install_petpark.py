"""Five-pet Vision selection with post-cutout edge checks on the Vision-batches baseline. Check the SHA-256
from pack before unpacking to a fresh private directory. Only changed
selection and readiness modules are replaced. No model calls, Drops or album access.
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
    from . import install_go_102 as go
else:
    import install_go_102 as go


service, require, digest, safe, APP = go.service, go.require, go.digest, go.safe, go.APP
READINESS = "backend/automatic_templates.py"
PREVIOUS = {
    "backend/five_pet_selector.py": "30155c373552d33b41e241f63e3bdcb23621017928f01de9f00582062d599d0f",
    "backend/five_pet_job.py": "6798c0ca392e8111fcfd7f94295ae63c17eb5677d720ad1f8520a3b9de348853",
    "backend/pet_candidate_pool.py": "35a84bfec86c1ee13a066b1f0bdcc53d6f3c3bff75c8268f49b367e62568aad0",
    READINESS: "524814a6dca0fbb36171722788f858fdda7ab93a4cde369c48a9b1d3ca8403d2",
    "backend/five_pet_routes.py": "d6419d07954558dc8876d4e3aebdc4f5335a6e2be262f86de25abbf7f53641bb",
}
FILES = tuple(PREVIOUS)
# The readiness module lives in deploy in the repository and backend on the server.
SOURCES = {n: "deploy/automatic_templates.py" if n == READINESS else n for n in FILES}
HELPERS = ("install_petpark.py", *go.HELPERS)
INDEX = "petpark-release.json"
PREFIX = "petpark-"


def catalog(app):
    expected = go.baseline_catalog(app)
    expected[go.ID] = go.validate({n: safe(app, n).read_bytes() for n in go.FILES})
    require(len(expected) == 10, "unexpected_catalog")
    return expected


def validate(files):
    require(set(files) == set(PREVIOUS), "unexpected_modules")
    for name, data in files.items():
        compile(data, name, "exec")
    changed = [n for n in FILES if digest(files[n]) != PREVIOUS[n]]
    require(changed, "empty_patch")
    return changed


def pack(root, output):
    root = Path(root).resolve()
    catalog(root)
    files = {name: safe(root, source).read_bytes() for name, source in SOURCES.items()}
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


def hashes(app):
    return {n: digest(safe(app, n).read_bytes()) for n in FILES}


def preflight(bundle, app=APP):
    app = Path(app).resolve()
    files, changed = read_bundle(bundle)
    expected = catalog(app)
    current = hashes(app)
    service.check_service(expected)
    if current == {n: digest(data) for n, data in files.items()}:
        print("PETPARK_ALREADY_INSTALLED")
        return None
    require(current == PREVIOUS, "pet_baseline_mismatch")
    # Shared job locks, unfinished jobs, publications and 15-minute five-pet sessions.
    service.check_idle(app)
    print("PETPARK_PREFLIGHT_OK", len(expected), *changed)
    return files, changed, expected


def snapshot(app, files, changed):
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    backup = safe(app.parent, "releases/" + PREFIX + stamp)
    backup.mkdir(mode=0o700, parents=True)
    meta = {}
    for name in changed:
        path = safe(app, name)
        data, info = path.read_bytes(), path.stat()
        require(digest(data) == PREVIOUS[name], "pet_source_changed")
        (backup / path.name).write_bytes(data)
        meta[name] = dict(uid=info.st_uid, gid=info.st_gid, mode=stat.S_IMODE(info.st_mode))
    record = dict(kind=INDEX, installed={k: digest(v) for k, v in files.items()}, old=meta)
    (backup / "restore.json").write_text(json.dumps(record))
    return backup, record


def restore(app, backup, record, applied):
    require(record["kind"] == INDEX and set(record["installed"]) == set(FILES)
            and set(applied) <= set(record["old"]) <= set(FILES), "invalid_restore_record")
    expected = catalog(app)
    originals = {n: safe(backup, Path(n).name).read_bytes() for n in applied}
    require(all(digest(data) == PREVIOUS[n] for n, data in originals.items()), "damaged_backup")
    before = {n: record["installed"][n] if n in applied else PREVIOUS[n] for n in FILES}
    require(hashes(app) == before, "changed_since_release")
    for n in reversed(applied):
        service.replace(safe(app, n), originals[n], record["old"][n])
    require(hashes(app) == PREVIOUS, "restore_mismatch")
    service.restart(expected)
    print("PETPARK_ROLLED_BACK", backup)


def install(bundle, app=APP):
    app = Path(app).resolve()
    pending = preflight(bundle, app)
    if not pending:
        return None
    files, changed, expected = pending
    backup, record = snapshot(app, files, changed)
    print("PETPARK_BACKUP", backup, flush=True)
    require(catalog(app) == expected and hashes(app) == PREVIOUS, "baseline_changed")
    service.check_idle(app)
    applied = []
    try:
        for n in changed:
            service.replace(safe(app, n), files[n], record["old"][n])
            applied.append(n)
        require(hashes(app) == record["installed"], "post_write_mismatch")
        service.restart(expected)
    except BaseException:
        if applied:
            restore(app, backup, record, applied)
        raise
    print("PETPARK_CATALOG_READY", " ".join(sorted(expected)))
    print("DISPLAY_ACCEPTANCE_PENDING")
    return backup


def rollback(backup, app=APP):
    app, backup = Path(app).resolve(), Path(backup).resolve()
    require(backup.parent == app.parent / "releases" and backup.name.startswith(PREFIX),
            "invalid_backup_directory")
    record = json.loads(safe(backup, "restore.json").read_bytes())
    service.check_idle(app)
    restore(app, backup, record, list(record["old"]))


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
        files, changed = read_bundle(args.bundle)
        print("PETPARK_VERIFIED", {n: digest(files[n]) for n in changed})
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
