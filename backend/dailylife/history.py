"""Locked SHA-only photo exposure history. No photo pixels, identity or network.

The lock inode is persistent. A transaction owns its flock until exit, including
selection/rendering by its caller. Only a nonempty successful commit writes JSON.
"""
import sys
import copy
import errno
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import stat

SCHEMA = "echoo-photo-usage-history-v1"
TEMPLATE_ID = "daily.life"
SUPPORTED_EXTENSIONS = frozenset({".jpg", ".jpeg", ".png", ".heic", ".heif", ".tif", ".tiff", ".webp"})
FIELDS = frozenset({"schema", "template_id", "revision", "generation_count", "counts"})
SHA = re.compile(r"^[0-9a-f]{64}$")
MAX_HISTORY_BYTES = 64 * 1024 * 1024
ROTATION_SCHEMA = "echoo-daily-rotation-cycle-v1"


def validate_rotation_state(document, snapshot):
    if document == {}:
        return {}
    need(type(document) is dict and set(document) ==
         {"schema", "template_id", "cycle_id", "base_history_generation", "base_counts"},
         "rotation_state_schema_invalid")
    need(document["schema"] == ROTATION_SCHEMA and document["template_id"] == TEMPLATE_ID,
         "rotation_state_template_mismatch")
    need(type(document["cycle_id"]) is int and document["cycle_id"] >= 1,
         "rotation_cycle_invalid")
    generation = document["base_history_generation"]
    need(type(generation) is int and 0 <= generation <= snapshot["generation_count"],
         "rotation_history_generation_conflict")
    counts = document["base_counts"]
    need(type(counts) is dict, "rotation_base_counts_invalid")
    for sha, count in counts.items():
        need(isinstance(sha, str) and SHA.fullmatch(sha) and type(count) is int
             and 0 <= count <= snapshot["counts"].get(sha, 0), "rotation_base_history_conflict")
    return copy.deepcopy(document)


class UsageHistoryError(Exception):
    pass


def need(condition, category):
    if not condition:
        raise UsageHistoryError(category)


def empty_snapshot():
    return {"schema": SCHEMA, "template_id": TEMPLATE_ID,
            "revision": 0, "generation_count": 0, "counts": {}}


def validate_snapshot(document):
    need(type(document) is dict and set(document) == FIELDS, "usage_history_schema_invalid")
    need(document.get("schema") == SCHEMA, "usage_history_schema_invalid")
    need(document.get("template_id") == TEMPLATE_ID, "usage_history_template_mismatch")
    for key in ("revision", "generation_count"):
        need(type(document.get(key)) is int and document[key] >= 0, "usage_history_counter_invalid")
    counts = document.get("counts")
    need(type(counts) is dict, "usage_history_counts_invalid")
    for sha, count in counts.items():
        need(isinstance(sha, str) and SHA.fullmatch(sha) is not None, "usage_history_sha_invalid")
        need(type(count) is int and count >= 0, "usage_history_count_invalid")
    generations = document["generation_count"]
    need(document["revision"] == generations and all(count <= generations for count in counts.values())
         and generations <= sum(counts.values()) <= 4 * generations, "usage_history_inconsistent_counters")
    return copy.deepcopy(document)


def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        need(key not in result, "usage_history_duplicate_json_key")
        result[key] = value
    return result


def _parse(data):
    try:
        value = json.loads(data.decode("utf-8"), object_pairs_hook=_unique_object,
                           parse_constant=lambda value: (_ for _ in ()).throw(ValueError("nonfinite")))
    except UsageHistoryError:
        raise
    except (ValueError, UnicodeError):
        raise UsageHistoryError("usage_history_json_invalid") from None
    return validate_snapshot(value)


def default_history_path(library):
    canonical = Path(library).expanduser().resolve()
    key = hashlib.sha256(str(canonical).encode("utf-8")).hexdigest()
    return canonical.parent / ".echoo-template-state" / ("daily-life-" + key + ".json")


def has_supported_images(library):
    """Match run's visible-directory, regular-image scan without reading pixels."""
    def scan_error(error):
        raise UsageHistoryError("usage_history_library_scan_failed") from None
    for parent, directories, files in os.walk(str(library), followlinks=False, onerror=scan_error):
        directories[:] = sorted(name for name in directories
                                if not name.startswith(".") and not (Path(parent) / name).is_symlink())
        for name in files:
            path = Path(parent) / name
            if not name.startswith(".") and path.suffix.lower() in SUPPORTED_EXTENSIONS:
                if not path.is_symlink() and path.is_file():
                    return True
    return False


def _safe_directory(info, final):
    need(stat.S_ISDIR(info.st_mode), "usage_history_parent_not_directory")
    need(info.st_uid in (0, os.geteuid()), "usage_history_parent_owner_unsafe")
    writable = info.st_mode & 0o022
    # System-owned sticky /tmp is an allowed ancestor, never a state parent.
    sticky_ancestor = not final and info.st_uid == 0 and info.st_mode & stat.S_ISVTX
    need(not writable or sticky_ancestor, "usage_history_parent_permissions_unsafe")


def _open_parent(path, create):
    need(path.is_absolute() and ".." not in path.parts, "usage_history_path_must_be_absolute")
    need(path.name not in ("", ".", ".."), "usage_history_path_invalid")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    descriptor = os.open("/", flags)
    try:
        parts = path.parent.parts[1:]
        for index, name in enumerate(parts):
            final = index == len(parts) - 1
            try:
                next_descriptor = os.open(name, flags, dir_fd=descriptor)
            except FileNotFoundError:
                need(create, "usage_history_parent_missing")
                try:
                    os.mkdir(name, 0o700, dir_fd=descriptor)
                except FileExistsError:
                    pass
                next_descriptor = os.open(name, flags, dir_fd=descriptor)
            try:
                _safe_directory(os.fstat(next_descriptor), final)
            except BaseException:
                os.close(next_descriptor)
                raise
            os.close(descriptor)
            descriptor = next_descriptor
        if not parts:
            _safe_directory(os.fstat(descriptor), True)
        return descriptor
    except BaseException:
        os.close(descriptor)
        raise


class UsageTransaction:
    def __init__(self, path):
        self.path = Path(path).expanduser()
        self.lock_path = self.path.with_name(self.path.name + ".lock")
        self._parent = self._lock = None
        self._data = self._digest = None
        self._committed = False
        self._entered = False

    def __enter__(self):
        need(not self._entered, "usage_history_transaction_reused")
        self._entered = True
        try:
            self._parent = _open_parent(self.path, create=True)
            self._parent_identity = os.fstat(self._parent)
            flags = os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW
            if hasattr(os, "O_CLOEXEC"):
                flags |= os.O_CLOEXEC
            self._lock = os.open(self.lock_path.name, flags, 0o600, dir_fd=self._parent)
            info = os.fstat(self._lock)
            need(stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid()
                 and info.st_nlink == 1 and not info.st_mode & 0o022, "usage_history_lock_unsafe")
            try:
                fcntl.flock(self._lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise UsageHistoryError("usage_history_busy") from None
            self._lock_identity = info
            self._data, self._digest = self._read_current()
            self._existed = self._digest is not None
            return self
        except BaseException as error:
            self.__exit__(None, None, None)
            if isinstance(error, UsageHistoryError):
                raise
            if isinstance(error, OSError):
                raise UsageHistoryError("usage_history_open_failed_or_unsafe") from None
            raise

    def _read_current(self):
        try:
            descriptor = os.open(self.path.name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=self._parent)
        except FileNotFoundError:
            return empty_snapshot(), None
        except OSError:
            raise UsageHistoryError("usage_history_file_open_failed_or_unsafe") from None
        try:
            info = os.fstat(descriptor)
            need(stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid()
                 and info.st_nlink == 1 and not info.st_mode & 0o022, "usage_history_file_unsafe")
            need(info.st_size <= MAX_HISTORY_BYTES, "usage_history_too_large")
            data = bytearray()
            while True:
                block = os.read(descriptor, 1024 * 1024)
                if not block:
                    break
                data.extend(block)
                need(len(data) <= MAX_HISTORY_BYTES, "usage_history_too_large")
            return _parse(bytes(data)), hashlib.sha256(data).hexdigest()
        finally:
            os.close(descriptor)

    def snapshot(self):
        need(self._lock is not None and self._data is not None, "usage_history_transaction_not_active")
        return validate_snapshot(self._data)

    def rotation_snapshot(self):
        """Cycle bases share the held history lock; exposure counts remain v1."""
        need(self._parent is not None and not self._committed, "rotation_transaction_not_active")
        name = self.path.name + ".rotation.json"
        try:
            descriptor = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=self._parent)
        except FileNotFoundError:
            return {"state": {}, "sha256": None}
        except OSError:
            raise UsageHistoryError("rotation_state_open_failed_or_unsafe") from None
        try:
            info = os.fstat(descriptor)
            need(stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid() and info.st_nlink == 1
                 and not info.st_mode & 0o022 and info.st_size <= MAX_HISTORY_BYTES,
                 "rotation_state_file_unsafe")
            data = bytearray()
            while True:
                block = os.read(descriptor, 1024 * 1024)
                if not block:
                    break
                data.extend(block)
                need(len(data) <= MAX_HISTORY_BYTES, "rotation_state_too_large")
            try:
                document = json.loads(bytes(data).decode("utf-8"), object_pairs_hook=_unique_object,
                                      parse_constant=lambda x: (_ for _ in ()).throw(ValueError("nonfinite")))
            except (ValueError, UnicodeError):
                raise UsageHistoryError("rotation_state_json_invalid") from None
            need(bool(document), "rotation_state_empty_file_invalid")
            return {"state": validate_rotation_state(document, self.snapshot()),
                    "sha256": hashlib.sha256(data).hexdigest()}
        finally:
            os.close(descriptor)

    def save_rotation_base(self, proposal, expected_sha256):
        """Persist a replay-verified base BEFORE count commit; failed renders never call this.

        Bases contain only pre-commit counts. An advance to an empty new cycle
        remains valid if the following count commit fails; seen is derived from
        committed real counts, so a second mutable exposure journal is unnecessary.
        """
        self._unchanged()
        previous = self.rotation_snapshot()
        need(previous["sha256"] == expected_sha256, "rotation_state_changed_during_transaction")
        proposal = validate_rotation_state(proposal, self.snapshot())
        need(bool(proposal), "rotation_proposal_missing")
        if proposal == previous["state"]:
            return {"status": "unchanged", "sha256": previous["sha256"]}
        name = self.path.name + ".rotation.json"
        payload = (json.dumps(proposal, sort_keys=True, indent=2, allow_nan=False) + "\n").encode()
        need(len(payload) <= MAX_HISTORY_BYTES, "rotation_state_too_large")
        pending = "." + name + ".pending-" + secrets.token_hex(12)
        descriptor = None
        replaced = False
        try:
            descriptor = os.open(pending, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                                 0o600, dir_fd=self._parent)
            position = 0
            while position < len(payload):
                written = os.write(descriptor, payload[position:])
                need(written > 0, "rotation_atomic_write_failed")
                position += written
            os.fsync(descriptor)
            os.close(descriptor)
            descriptor = None
            self._unchanged()
            need(self.rotation_snapshot()["sha256"] == expected_sha256,
                 "rotation_state_changed_during_transaction")
            os.replace(pending, name, src_dir_fd=self._parent, dst_dir_fd=self._parent)
            replaced = True
        except OSError:
            raise UsageHistoryError("rotation_atomic_write_failed") from None
        finally:
            if descriptor is not None:
                os.close(descriptor)
            if not replaced:
                try:
                    os.unlink(pending, dir_fd=self._parent)
                except FileNotFoundError:
                    pass
        synced = True
        try:
            os.fsync(self._parent)
        except OSError:
            synced = False
        return {"status": "base_saved", "sha256": hashlib.sha256(payload).hexdigest(),
                "directory_fsync": synced, "cycle_id": proposal["cycle_id"]}

    def _unchanged(self):
        descriptor = _open_parent(self.path, create=False)
        try:
            info = os.fstat(descriptor)
            need((info.st_dev, info.st_ino) == (self._parent_identity.st_dev, self._parent_identity.st_ino),
                 "usage_history_parent_replaced")
        finally:
            os.close(descriptor)
        try:
            lock = os.stat(self.lock_path.name, dir_fd=self._parent, follow_symlinks=False)
        except OSError:
            raise UsageHistoryError("usage_history_lock_replaced") from None
        need((lock.st_dev, lock.st_ino) == (self._lock_identity.st_dev, self._lock_identity.st_ino),
             "usage_history_lock_replaced")
        _, current_digest = self._read_current()
        need(current_digest == self._digest, "usage_history_changed_during_transaction")

    def commit(self, selected_sha):
        need(self._lock is not None and self._data is not None, "usage_history_transaction_not_active")
        need(not self._committed, "usage_history_already_committed")
        need(isinstance(selected_sha, (list, tuple)), "usage_history_selected_sha_invalid")
        need(len(selected_sha) <= 4, "usage_history_selected_count_invalid")
        need(all(isinstance(value, str) and SHA.fullmatch(value) for value in selected_sha),
             "usage_history_selected_sha_invalid")
        need(len(set(selected_sha)) == len(selected_sha), "usage_history_selected_sha_duplicate")
        self._unchanged()
        before = self.snapshot()
        receipt = {"status": "not_committed_zero_selection", "path": str(self.path),
                   "history_existed_before": self._existed,
                   "revision_before": before["revision"], "revision_after": before["revision"],
                   "generation_count_before": before["generation_count"],
                   "generation_count_after": before["generation_count"],
                   "selected_counts": [], "history_sha256_before": self._digest,
                   "history_sha256_after": self._digest}
        if not selected_sha:
            self._committed = True
            return receipt
        after = self.snapshot()
        after["revision"] += 1
        after["generation_count"] += 1
        for sha in selected_sha:
            old = after["counts"].get(sha, 0)
            after["counts"][sha] = old + 1
            receipt["selected_counts"].append({"sha256": sha, "before": old, "after": old + 1})
        payload = (json.dumps(after, ensure_ascii=False, sort_keys=True, indent=2, allow_nan=False) + "\n").encode("utf-8")
        need(len(payload) <= MAX_HISTORY_BYTES, "usage_history_too_large")
        pending = "." + self.path.name + ".pending-" + secrets.token_hex(12)
        descriptor = None
        replaced = False
        try:
            descriptor = os.open(pending, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                                 0o600, dir_fd=self._parent)
            position = 0
            while position < len(payload):
                written = os.write(descriptor, payload[position:])
                need(written > 0, "usage_history_atomic_commit_failed")
                position += written
            os.fsync(descriptor)
            os.close(descriptor)
            descriptor = None
            self._unchanged()  # Recheck after preparing/fsyncing the replacement.
            os.replace(pending, self.path.name, src_dir_fd=self._parent, dst_dir_fd=self._parent)
            replaced = True
        except UsageHistoryError:
            raise
        except OSError:
            raise UsageHistoryError("usage_history_atomic_commit_failed") from None
        finally:
            if descriptor is not None:
                os.close(descriptor)
            if not replaced:
                try:
                    os.unlink(pending, dir_fd=self._parent)
                except FileNotFoundError:
                    pass
        directory_synced = True
        try:
            os.fsync(self._parent)
        except OSError:
            # Replacement has already committed. Do not report a false rollback.
            directory_synced = False
        self._data = after
        self._digest = hashlib.sha256(payload).hexdigest()
        self._committed = True
        receipt.update({"status": "committed", "revision_after": after["revision"],
                        "generation_count_after": after["generation_count"],
                        "history_sha256_after": self._digest, "directory_fsync": directory_synced})
        return receipt

    def __exit__(self, exc_type, exc_value, traceback):
        if self._lock is not None:
            try:
                fcntl.flock(self._lock, fcntl.LOCK_UN)
            finally:
                os.close(self._lock)
                self._lock = None
        if self._parent is not None:
            os.close(self._parent)
            self._parent = None
        return False
