"""Exercise the five-pet Vision selection deployment with synthetic changes offline."""

from contextlib import ExitStack, redirect_stdout
import io
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import install_petpark as release, release_fixtures as fixtures
else:
    import install_petpark as release
    import release_fixtures as fixtures

svc, go = release.service, release.go
SELECTOR, JOB, POOL, READINESS, ROUTES = release.FILES


def put(root, name, data):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


class PetParkUpgrade(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        enter = stack.enter_context
        self.root = Path(enter(tempfile.TemporaryDirectory())).resolve()
        self.app, self.source = self.root / "service/app", self.root / "source"
        self.bundle = self.root / "test.tar.gz"
        self.jobs = self.root / "data/daily-template-jobs"
        self.jobs.mkdir(parents=True)
        (self.app.parent / "state/publish-tasks").mkdir(parents=True)
        # This deployment predates Pet Planet and validates the ten-template service.
        self.before = {n: fixtures.go_source(n) for n in (
            *go.FILES, *go.BASELINE, *(f"assets/templates/{k}/template.json" for k in go.PREVIOUS))}
        for name in release.FILES:
            self.before[name] = ("# base " + name + "\n").encode()
        self.before["backend/other.py"] = b"# unrelated\n"
        enter(patch.dict(release.PREVIOUS, {n: release.digest(self.before[n]) for n in release.FILES}))
        for name, data in self.before.items():
            put(self.app, name, data).chmod(0o640)
            source = "deploy/automatic_templates.py" if name == READINESS else name
            put(self.source, source, data + b"# change\n" if name in (POOL, READINESS, ROUTES) else data)
        self.sha = release.pack(self.source, self.bundle)
        self.files, changed = release.read_bundle(self.bundle)
        self.assertEqual(changed, [POOL, READINESS, ROUTES])
        self.output = enter(redirect_stdout(io.StringIO()))
        enter(patch.object(svc, "DATA", self.jobs.parent))
        self.process = enter(patch.object(svc.subprocess, "run"))
        self.process.return_value.stdout = b""
        enter(patch.object(svc, "get", side_effect=self.status))
        enter(patch.object(svc.time, "sleep"))

    def status(self, path):
        if path == "/healthz":
            return {"status": "ok"}
        self.assertEqual(path, svc.CATALOG)
        rows = [dict(row, available=True, qualified=True, readiness="ready", width=1800, height=2400)
                for row in release.catalog(self.app).values()]
        return dict(contract=svc.CONTRACT, templates=rows)

    def restarts(self):
        return [c.args[0] for c in self.process.call_args_list if c.args[0][0] == "systemctl"]

    def check_tree(self, expected):
        files = {p.relative_to(self.app).as_posix(): p.read_bytes()
                 for p in self.app.rglob("*") if p.is_file()}
        self.assertEqual(files, expected)
        for name in release.FILES:
            self.assertEqual((self.app / name).stat().st_mode & 0o777, 0o640)

    def test_reproducible_pack_verify_and_tamper(self):
        self.assertEqual(self.sha, release.pack(self.source, self.root / "again.tar.gz"))
        stage = self.root / "stage"
        with tarfile.open(self.bundle) as tar:
            for item in tar:
                self.assertTrue(item.isfile())
                put(stage, item.name, tar.extractfile(item).read())
        self.assertEqual(release.read_bundle(stage)[0], self.files)
        put(stage, POOL, b"# altered")
        with self.assertRaisesRegex(ValueError, "bundle_hash_mismatch"):
            release.install(stage, self.app)
        self.assertFalse(self.process.called)
        self.check_tree(self.before)

    def test_readiness_packs_deploy_source_only_and_rolls_back_backend_target(self):
        self.assertEqual(READINESS, "backend/automatic_templates.py")
        put(self.source, READINESS, b"# stale copy outside the deploy source\n")
        for name in (POOL, ROUTES):
            put(self.source, name, self.before[name])
        bundle = self.root / "readiness.tar.gz"
        release.pack(self.source, bundle)
        files, changed = release.read_bundle(bundle)
        self.assertEqual(changed, [READINESS])
        self.assertEqual(files[READINESS], (self.source / "deploy/automatic_templates.py").read_bytes())
        backup = release.install(bundle, self.app)
        self.check_tree({**self.before, **files})
        release.rollback(backup, self.app)
        self.check_tree(self.before)

    def test_install_repeat_and_explicit_rollback(self):
        unchanged = {n: (self.app / n).stat().st_ino for n in (SELECTOR, JOB)}
        release.preflight(self.bundle, self.app)
        self.check_tree(self.before)
        backup = release.install(self.bundle, self.app)
        self.assertEqual(backup.stat().st_mode & 0o777, 0o700)
        for name, inode in unchanged.items():
            self.assertEqual((self.app / name).stat().st_ino, inode)
        self.assertEqual({path.name for path in backup.iterdir()},
                         {Path(POOL).name, Path(READINESS).name, Path(ROUTES).name, "restore.json"})
        self.check_tree({**self.before, **self.files})
        self.assertIn("DISPLAY_ACCEPTANCE_PENDING", self.output.getvalue())
        self.assertIsNone(release.install(self.bundle, self.app))
        self.assertEqual(len(self.restarts()), 1)
        release.rollback(backup, self.app)
        self.assertEqual(self.restarts(), [["systemctl", "restart", "photowall-selection"]] * 2)
        self.check_tree(self.before)

    def test_refuse_changed_baseline_and_busy_service(self):
        for name in (*release.FILES, go.ALBUM, go.DESCRIPTOR):
            put(self.app, name, b"# drift")
            with self.assertRaises(ValueError):
                release.install(self.bundle, self.app)
            put(self.app, name, self.before[name])
        job = put(self.jobs, "abc/job.json", b'{"state":"working"}')
        with self.assertRaisesRegex(ValueError, "pending_selection_job"):
            release.install(self.bundle, self.app)
        job.write_bytes(b'{"state":"completed"}')
        self.process.return_value.stdout = b"POST /api/selection/five-pet"
        with self.assertRaisesRegex(ValueError, "recent_five_pet_request"):
            release.install(self.bundle, self.app)
        self.assertFalse(self.restarts())
        self.assertFalse((self.app.parent / "releases").exists())
        self.check_tree(self.before)

    def test_failed_health_check_restores_original_files(self):
        def health(path):
            if (self.app / POOL).read_bytes() == self.files[POOL]:
                return {"status": "error"}
            return self.status(path)
        with patch.object(svc, "get", side_effect=health):
            with self.assertRaisesRegex(ValueError, "selection_unhealthy"):
                release.install(self.bundle, self.app)
        self.assertEqual(len(self.restarts()), 2)
        self.check_tree(self.before)

    def test_partial_write_rolls_back(self):
        replace = svc.replace
        def fail(path, data, meta):
            if path == self.app / ROUTES:
                raise OSError("interrupted")
            replace(path, data, meta)
        with patch.object(svc, "replace", side_effect=fail):
            with self.assertRaisesRegex(OSError, "interrupted"):
                release.install(self.bundle, self.app)
        self.check_tree(self.before)

    def test_rollback_refuses_bad_backup_and_newer_changes(self):
        backup = release.install(self.bundle, self.app)
        put(self.app, ROUTES, b"# drift")
        with self.assertRaisesRegex(ValueError, "changed_since_release"):
            release.rollback(backup, self.app)
        put(self.app, ROUTES, self.files[ROUTES])
        put(backup, Path(POOL).name, b"# corrupt")
        with self.assertRaisesRegex(ValueError, "damaged_backup"):
            release.rollback(backup, self.app)
        self.check_tree({**self.before, **self.files})


if __name__ == "__main__":
    unittest.main()
