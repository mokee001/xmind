"""Local, synthetic staging tree. Never query a running service or restart a process."""
from contextlib import ExitStack, redirect_stdout
import io
import json
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import install_colorgrid_040 as release
else:
    import install_colorgrid_040 as release


ROOT = Path(__file__).resolve().parents[1]
svc = release.service


def put(folder, name, raw):
    path = folder / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(raw)
    return path


class ColorGridDeployment(unittest.TestCase):

    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.base = Path(stack.enter_context(tempfile.TemporaryDirectory())).resolve()
        self.app = self.base / "app"
        self.bundle = self.base / "candidate.tgz"
        self.sha = release.pack(ROOT, self.bundle)
        self.files, info = release.read_bundle(self.bundle)
        self.before = dict(self.files)
        # Exercise a removed file as well as additions. Only the synthetic old
        # source pins are replaced; the 0.4.0 payload is always checked as shipped.
        manifest = json.loads(self.before[release.MANIFEST])
        manifest["template"]["version"] = release.OLD
        manifest["files"] = manifest["files"][:-3]
        for name in ("test_protocol.py", "test_colorwalk.py", "check_integrity.py"):
            del self.before[release.PACKAGE + "runtime/" + name]
        old_name = "runtime/obsolete.py"
        raw = b"# previous implementation\n"
        self.before[release.PACKAGE + old_name] = raw
        manifest["files"].append(dict(path=old_name, size=len(raw), sha256=release.digest(raw)))
        self.before[release.MANIFEST] = json.dumps(manifest).encode()
        info.update(packageVersion=release.OLD, sha256=release.ZIP[release.OLD], archive="old.zip")
        self.before[release.DESCRIPTOR] = json.dumps(info).encode()
        for name in release.MODULES:
            self.before[name] = ("# previous " + name).encode()
        pins = {k: release.digest(self.before[k]) for k in release.PINS[release.OLD]}
        stack.enter_context(patch.dict(release.PINS, {release.OLD: pins}))
        for name, data in self.before.items():
            put(self.app, name, data)
        for key in release.OTHERS:
            name = f"assets/templates/{key}/template.json"
            put(self.app, name, (ROOT / name).read_bytes())
        self.others = release.unchanged_catalog(self.app)
        self.cache = release.PACKAGE + "runtime/__pycache__/run.pyc"
        put(self.app, self.cache, b"bytecode")
        (self.app / svc.NATIVE).chmod(0o640)
        self.other = put(self.app, "backend/daily_model.py", b"# untouched")
        stack.enter_context(redirect_stdout(io.StringIO()))
        stack.enter_context(patch.object(svc, "DATA", self.base / "data"))
        (svc.DATA / "daily-template-jobs").mkdir(parents=True)
        (self.base / "state/publish-tasks").mkdir(parents=True)
        self.process = stack.enter_context(patch.object(svc.subprocess, "run"))
        self.process.return_value.stdout = b""
        self.get = stack.enter_context(patch.object(svc, "get", side_effect=self.fake_get))
        self.idle = stack.enter_context(patch.object(svc, "check_idle", wraps=svc.check_idle))
        self.restart = stack.enter_context(patch.object(svc, "restart", wraps=svc.restart))

    def fake_get(self, path):
        if path == "/healthz":
            return {"status": "ok"}
        self.assertEqual(path, svc.CATALOG)
        catalog = {**self.others, release.GRID: json.loads((self.app / release.DESCRIPTOR).read_bytes())}
        return dict(contract=svc.CONTRACT, templates=[
            dict(item, available=True, qualified=True, readiness="ready", width=1800, height=2400)
            for item in catalog.values()
        ])

    def check_original(self):
        self.assertEqual(release.read_files(self.app), self.before)
        self.assertEqual(release.unchanged_catalog(self.app), self.others)
        self.assertEqual((self.app / self.cache).read_bytes(), b"bytecode")
        self.assertEqual(release.metadata(self.app / svc.NATIVE)["mode"], 0o640)
        self.assertEqual(self.other.read_bytes(), b"# untouched")

    def test_deterministic_pack_verify_extracted_and_tamper(self):
        self.assertEqual(self.sha, release.pack(ROOT, self.base / "again.tgz"))
        self.assertEqual(len(self.files), 16)
        with self.assertRaises(FileExistsError):
            release.pack(ROOT, self.bundle)
        stage = self.base / "extracted"
        with tarfile.open(self.bundle) as archive:
            for item in archive:
                put(stage, item.name, archive.extractfile(item).read())
        self.assertEqual(release.read_bundle(stage)[0], self.files)
        modified = dict(self.files)
        info = json.loads(modified[release.DESCRIPTOR])
        info["archive"] = "renamed.zip"
        modified[release.DESCRIPTOR] = json.dumps(info).encode()
        release.validate(modified, release.NEW)
        put(stage, svc.ROUTES, b"# unapproved")
        with self.assertRaisesRegex(ValueError, "bundle_hash_mismatch"):
            release.read_bundle(stage)
        with self.assertRaisesRegex(ValueError, "unexpected_module"):
            release.validate({**self.files, svc.NATIVE: b"# wrong"}, release.NEW)
        with self.assertRaisesRegex(ValueError, "changed_package_file"):
            release.validate({**self.files, release.PACKAGE + "config.json": b"{}"}, release.NEW)

    def test_install_repeat_and_rollback(self):
        self.assertIsNotNone(release.preflight(self.bundle, self.app))
        self.check_original()
        backup = release.install(self.bundle, self.app)
        self.assertEqual(release.read_files(self.app), self.files)
        self.assertEqual(release.read_files(backup), self.before)
        self.assertEqual(release.metadata(backup)["mode"], 0o700)
        self.assertFalse((self.app / self.cache).exists())
        self.assertFalse((self.app / release.PACKAGE / "runtime/obsolete.py").exists())
        self.assertEqual(self.other.read_bytes(), b"# untouched")
        self.assertEqual(release.unchanged_catalog(self.app), self.others)
        self.assertIsNone(release.install(self.bundle, self.app))
        self.restart.assert_called_once()
        self.assertEqual(len(self.restart.call_args[0][0]), 9)
        release.rollback(backup, self.app)
        self.check_original()
        self.assertEqual(self.restart.call_count, 2)
        restarts = [c.args[0] for c in self.process.call_args_list if c.args[0][0] == "systemctl"]
        self.assertEqual(restarts, [["systemctl", "restart", "photowall-selection"]] * 2)

    def test_busy_before_stage_and_before_activation(self):
        pending = put(svc.DATA, "daily-template-jobs/test/job.json", b'{"state":"pending"}')
        with self.assertRaisesRegex(ValueError, "pending_selection_job"):
            release.install(self.bundle, self.app)
        pending.write_bytes(b'{"state":"completed"}')
        self.idle.side_effect = [None, ValueError("busy_after_stage")]
        with self.assertRaisesRegex(ValueError, "busy_after_stage"):
            release.install(self.bundle, self.app)
        self.check_original()
        self.restart.assert_not_called()

    def test_stale_module_or_unknown_file(self):
        put(self.app, svc.ROUTES, b"# concurrent update")
        with self.assertRaisesRegex(ValueError, "unexpected_module"):
            release.install(self.bundle, self.app)
        put(self.app, svc.ROUTES, self.before[svc.ROUTES])
        extra = put(self.app, release.PACKAGE + "unknown.txt", b"unexpected")
        with self.assertRaisesRegex(ValueError, "unexpected_release_files"):
            release.install(self.bundle, self.app)
        self.assertEqual(extra.read_bytes(), b"unexpected")
        self.restart.assert_not_called()

    def test_partial_write_restores_originals(self):
        replace = svc.replace

        def fail_second(path, data, meta):
            if path == self.app / svc.ROUTES and data == self.files[svc.ROUTES]:
                raise OSError("write_failed")
            replace(path, data, meta)

        with patch.object(svc, "replace", side_effect=fail_second):
            with self.assertRaisesRegex(OSError, "write_failed"):
                release.install(self.bundle, self.app)
        self.check_original()
        self.restart.assert_called_once()

    def test_service_failure_restores_old_version(self):
        self.restart.side_effect = [ValueError("health_failure"), None]
        with self.assertRaisesRegex(ValueError, "health_failure"):
            release.install(self.bundle, self.app)
        self.check_original()
        self.assertEqual([c.args[0][release.GRID]["packageVersion"] for c in
                          self.restart.call_args_list], [release.NEW, release.OLD])

    def test_rollback_refuses_drift_or_damaged_backup(self):
        backup = release.install(self.bundle, self.app)
        changed = put(self.app, svc.NATIVE, b"# independent update")
        with self.assertRaisesRegex(ValueError, "changed_since_release"):
            release.rollback(backup, self.app)
        self.assertEqual(changed.read_bytes(), b"# independent update")
        changed.write_bytes(self.files[svc.NATIVE])
        put(backup, svc.ROUTES, b"# damaged")
        with self.assertRaisesRegex(ValueError, "damaged_backup"):
            release.rollback(backup, self.app)
        self.assertEqual(release.read_files(self.app), self.files)
        self.restart.assert_called_once()


if __name__ == "__main__":
    unittest.main()
