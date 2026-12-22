"""Switch just colorwalk_model_2 from 0.3.3 to the 0.4.0 candidate.

Build from the reviewed nine-template tree. Check the printed SHA-256 before
extracting to an empty private directory. With the selection service's Python:
verify . / preflight . / install . / rollback <printed backup>. The sole
restart is photowall-selection. No album reads, model calls, or test Drops.
"""

import argparse
import ctypes
from datetime import datetime, timezone
import fcntl
import gzip
import io
import json
import os
from pathlib import Path
import stat
import sys
import tarfile

if __package__:
    from . import install_daily_three as daily
else:
    import install_daily_three as daily

service = daily.service
require, digest, safe = service.require, service.digest, service.safe
APP = service.APP
GRID = "colorwalk_model_2"
TREE = f"assets/templates/{GRID}"
DESCRIPTOR = TREE + "/template.json"
PACKAGE = TREE + "/package/"
MANIFEST = PACKAGE + "package-manifest.json"
OLD, NEW = "0.3.3", "0.4.0"
MODULES = (service.NATIVE, service.ROUTES)
PINS = {
    OLD: {
        MANIFEST: "cf4f4b1f432c846b1a2cd6d1154f1c01bf46d2606f2161b43e264aafbc078833",
        service.NATIVE: daily.NATIVE_HASH,
        service.ROUTES: "40d3e7bee882c892e929959c62f954175d45e372532febf65c1e629071c4b62e",
    },
    NEW: {
        MANIFEST: "4cd250540a67c16d5ef2b5be1f36cf2605e8ab9533696d5b5bf2f07b576bb47f",
        service.NATIVE: "1928faf41f06839ff105e8e94e29c2f19b773af837aa23af2e91f915d0845fb0",
        service.ROUTES: "2e04331a70e0fa3968f4d46d4b3391e5b399afffc414f3d4653ef291348a18be",
    },
}
ZIP = {OLD: daily.PREVIOUS[GRID][1], NEW: "9aa70dd22d63dd53442c5c98af0a86f9c01e14c424ffed7f9591d532291d0cc6"}
OTHERS = {**daily.PREVIOUS, **{k: (v[1], v[5]) for k, v in daily.RELEASES.items()}}
del OTHERS[GRID]
INDEX = "colorgrid-040-release.json"
PREFIX = "colorgrid-040-"
HELPERS = ("install_colorgrid_040.py", "install_daily_three.py", service.SCRIPT)


def package_files(data, version):
    require(digest(data) == PINS[version][MANIFEST], "wrong_package_manifest")
    inventory = json.loads(data)
    require(inventory["template"] == dict(id=GRID, theme="daily", version=version),
            "wrong_manifest_identity")
    items = {PACKAGE + f["path"]: f for f in inventory["files"]}
    require(len(items) == (12 if version == NEW else 10), "incomplete_package")
    return items


def validate(files, version):
    require(MANIFEST in files, "missing_package_manifest")
    items = package_files(files[MANIFEST], version)
    require(set(files) == {DESCRIPTOR, MANIFEST, *MODULES, *items}, "unexpected_release_files")
    info = json.loads(files[DESCRIPTOR])
    expected = dict(id=GRID, title="颜色验证码", packageVersion=version,
                    theme="daily", category="color", contract=service.CONTRACT,
                    renderer="ios-color-grid", canvas=[1800, 2400], sha256=ZIP[version])
    require(all(info.get(k) == v for k, v in expected.items()), "wrong_descriptor")
    for name, raw in files.items():
        require(raw.strip() and not service.PRIVATE.search(raw), "invalid_release_file:" + name)
        if name in items:
            row = items[name]
            require(len(raw) == row["size"] and digest(raw) == row["sha256"], "changed_package_file:" + name)
        if name in MODULES:
            require(digest(raw) == PINS[version][name], "unexpected_module:" + name)
            compile(raw, name, "exec")
    return info


def read_tree(root):
    """Read only constant or pinned file names. Do not ship caches or untracked files."""
    path = safe(root, TREE)
    require(path.is_dir(), "missing_template")
    files = {}
    size = 0
    for target in path.rglob("*"):
        require(not target.is_symlink(), "template_symlink")
        if target.is_dir():
            continue
        if target.parent.name == "__pycache__" and target.suffix == ".pyc":
            continue
        require(target.is_file(), "not_regular_file")
        size += target.stat().st_size
        require(size < service.LIMIT, "oversized_release")
        files[target.relative_to(root).as_posix()] = target.read_bytes()
    return files


def read_files(root):
    return {**read_tree(root), **{n: safe(root, n).read_bytes() for n in MODULES}}


def hashes(files):
    return {k: digest(v) for k, v in files.items()}


def pack(root, output):
    files = read_files(Path(root).resolve())
    validate(files, NEW)
    files.update({n: Path(__file__).with_name(n).read_bytes() for n in HELPERS})
    files[INDEX] = json.dumps(hashes(files), sort_keys=True).encode()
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
        files = read_files(path)
        for name in (*HELPERS, INDEX):
            files[name] = safe(path, name).read_bytes()
    else:
        files = {}
        total = 0
        with tarfile.open(path, "r:gz") as archive:
            for item in archive:
                total += item.size
                require(item.isfile() and item.name not in files and len(files) < 20
                        and 0 <= item.size and total < service.LIMIT, "invalid_archive")
                files[item.name] = archive.extractfile(item).read()
    require(INDEX in files and json.loads(files.pop(INDEX)) == hashes(files), "bundle_hash_mismatch")
    for name in HELPERS:
        require(files.pop(name, None) == Path(__file__).with_name(name).read_bytes(), "installer_mismatch")
    return files, validate(files, NEW)


def unchanged_catalog(app):
    catalog = {}
    for key, (version, sha) in OTHERS.items():
        item = json.loads(safe(app, f"assets/templates/{key}/template.json").read_bytes())
        require(item["id"] == key and item["packageVersion"] == version and item["sha256"] == sha
                and item["contract"] == service.CONTRACT and item["canvas"] == [1800, 2400],
                "other_template_changed:" + key)
        catalog[key] = item
    return catalog


def preflight(bundle, app=APP):
    app = Path(app).resolve()
    files, new = read_bundle(bundle)
    others = unchanged_catalog(app)
    current = read_files(app)
    expected = {**others, GRID: new}
    if current == files:
        service.check_service(expected)
        print("COLORGRID_ALREADY_INSTALLED", NEW)
        return None
    previous = {**others, GRID: validate(current, OLD)}
    service.check_service(previous)
    service.check_idle(app)
    print("COLORGRID_PREFLIGHT_OK", OLD, NEW, len(others))
    return current, files, previous, expected


def metadata(path):
    meta = path.stat()
    return dict(uid=meta.st_uid, gid=meta.st_gid, mode=stat.S_IMODE(meta.st_mode))


def exchange(first, second):
    """Atomically exchange the two complete trees. Never leave the live directory absent."""
    require(first.stat().st_dev == second.stat().st_dev, "different_filesystems")
    libc = ctypes.CDLL(None, use_errno=True)
    a, b = os.fsencode(first), os.fsencode(second)
    if sys.platform == "darwin":
        status = libc.renamex_np(a, b, 2)  # RENAME_SWAP
    else:
        status = libc.renameat2(-100, a, -100, b, 2)  # AT_FDCWD, RENAME_EXCHANGE
    if status:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def stage(app, current, files, previous):
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    backup = safe(app.parent, "releases/" + PREFIX + stamp)
    backup.mkdir(mode=0o700, parents=True)
    record = dict(kind=INDEX, before=hashes(current), after=hashes(files), catalog=previous,
                  meta={name: metadata(safe(app, name)) for name in MODULES})
    for name in MODULES:
        service.replace(safe(backup, name), current[name], None)
    # Exchange leaves the genuine previous directory, including file modes and
    # generated bytecode, in the private backup instead of removing old files.
    for name, data in files.items():
        if name not in MODULES:
            service.replace(safe(backup, name), data, None)
    tree = safe(backup, TREE)
    for folder in (tree, *tree.rglob("*")):
        if folder.is_dir():
            original = safe(app, folder.relative_to(backup))
            folder.chmod(stat.S_IMODE(original.stat().st_mode) if original.is_dir() else 0o755)
            if original.is_dir():
                os.chown(folder, original.stat().st_uid, original.stat().st_gid)
    service.replace(backup / "restore.json", json.dumps(record).encode(), None)
    require(read_tree(backup) == {k: v for k, v in files.items() if k not in MODULES}, "incomplete_stage")
    return backup, record


def restore(app, backup, record, applied):
    require(record["kind"] == INDEX and set(applied) <= {TREE, *MODULES}, "wrong_backup")
    originals = read_files(backup)
    require(hashes(originals) == record["before"], "damaged_backup")
    old = validate(originals, OLD)
    require({**unchanged_catalog(app), GRID: old} == record["catalog"], "catalog_changed")
    active = read_files(app)
    expected = dict(record["before"])
    if TREE in applied:
        expected = {**record["after"], **{n: record["before"][n] for n in MODULES if n not in applied}}
    require(hashes(active) == expected, "changed_since_release")
    for name in reversed(applied):
        if name == TREE:
            exchange(safe(app, TREE), safe(backup, TREE))
        else:
            service.replace(safe(app, name), originals[name], record["meta"][name])
    require(read_files(app) == originals, "restore_failed")
    service.restart(record["catalog"])
    print("COLORGRID_ROLLED_BACK", OLD, backup)


def install(bundle, app=APP):
    app = Path(app).resolve()
    pending = preflight(bundle, app)
    if pending is None:
        return None
    current, files, previous, expected = pending
    backup, record = stage(app, current, files, previous)
    print("COLORGRID_BACKUP", backup, flush=True)
    require(read_files(app) == current and unchanged_catalog(app) == {k: previous[k] for k in OTHERS},
            "baseline_changed")
    service.check_idle(app)
    applied = []
    try:
        exchange(safe(app, TREE), safe(backup, TREE))
        applied.append(TREE)
        for name in MODULES:
            path = safe(app, name)
            require(path.read_bytes() == current[name], "module_changed")
            service.replace(path, files[name], record["meta"][name])
            applied.append(name)
        require(read_files(app) == files, "post_write_mismatch")
        service.restart(expected)
    except BaseException:
        if applied:
            restore(app, backup, record, applied)
        raise
    print("COLORGRID_CATALOG_READY", NEW, len(expected))
    print("DISPLAY_ACCEPTANCE_PENDING")
    return backup


def rollback(backup, app=APP):
    app, backup = Path(app).resolve(), Path(backup).resolve()
    require(backup.parent == app.parent / "releases" and backup.name.startswith(PREFIX),
            "invalid_backup_directory")
    record = json.loads(safe(backup, "restore.json").read_bytes())
    require(record["kind"] == INDEX and hashes(read_files(app)) == record["after"], "changed_since_release")
    service.check_idle(app)
    restore(app, backup, record, [TREE, *MODULES])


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
        print("COLORGRID_VERIFIED", GRID, info["packageVersion"], info["sha256"], len(files))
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
