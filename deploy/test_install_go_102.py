"""Rehearse the isolated GO upgrade. Never contact a service or use real album data."""

from contextlib import ExitStack, redirect_stdout
import fcntl
import io
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import install_go_102 as release, release_fixtures as fixtures
else:
    import install_go_102 as release
    import release_fixtures as fixtures


svc = release.service
PREVIOUS = (
    "colorwalk_model_1", "cool_model_1", "sticker_model_1", "colorwalk_model_2",
    "petshare_model_1", "christmas_model_1", "traveljournal_model_1", "calendar_model_1", "dailylife_model_1",
)
GO = "assets/templates/go_model_1/"


def put(root, name, data):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else json.dumps(data).encode())
    return path


class GoUpgrade(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.base = Path(temp.name).resolve()
        cls.bundle = cls.base / "go.tar.gz"
        cls.source = cls.base / "go-source"
        for name in (*release.FILES, *release.BASELINE, *(f"assets/templates/{key}/template.json" for key in PREVIOUS)):
            put(cls.source, name, fixtures.go_source(name))
        cls.sha = release.pack(cls.source, cls.bundle)
        cls.files, _ = release.read_bundle(cls.bundle)
        cls.before = {release.ALBUM: fixtures.frozen("album-nine-040.py.gz"),
                      "backend/selection_gateway.py": b"# unrelated test file\n"}
        for name in (svc.NATIVE, svc.ROUTES, *(f"assets/templates/{key}/template.json" for key in PREVIOUS)):
            cls.before[name] = (cls.source / name).read_bytes()

    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        enter = stack.enter_context
        self.root = Path(enter(tempfile.TemporaryDirectory(dir=self.base))).resolve()
        self.app = self.root / "service/app"
        self.jobs = self.root / "data/daily-template-jobs"
        self.publications = self.app.parent / "state/publish-tasks"
        self.jobs.mkdir(parents=True)
        self.publications.mkdir(parents=True)
        for name, raw in self.before.items():
            put(self.app, name, raw)
        (self.app / release.ALBUM).chmod(0o640)
        self.output = enter(redirect_stdout(io.StringIO()))
        enter(patch.object(svc, "DATA", self.jobs.parent))
        self.process = enter(patch.object(svc.subprocess, "run"))
        self.process.return_value.stdout = b""
        self.get = enter(patch.object(svc, "get", side_effect=self.status))
        enter(patch.object(svc.time, "sleep"))

    def status(self, path):
        if path == "/healthz":
            return {"status": "ok"}
        self.assertEqual(path, svc.CATALOG)
        # Simulate the registry actually read after a restart. Do not advertise
        # the new card merely because a descriptor was copied into place.
        live = (self.app / release.ALBUM).read_bytes() == self.files[release.ALBUM]
        keys = (*PREVIOUS, "go_model_1") if live else PREVIOUS
        templates = []
        for key in keys:
            row = json.loads((self.app / f"assets/templates/{key}/template.json").read_bytes())
            templates.append(dict(row, available=True, qualified=True, readiness="ready", width=1800, height=2400))
        return dict(contract=svc.CONTRACT, templates=templates)

    def restarts(self):
        return [call.args[0] for call in self.process.call_args_list if call.args[0][0] == "systemctl"]

    def check_tree(self, expected):
        actual = {path.relative_to(self.app).as_posix(): path.read_bytes()
                  for path in self.app.rglob("*") if path.is_file()}
        self.assertEqual(actual.keys(), expected.keys())
        for name, raw in expected.items():
            self.assertTrue(actual[name] == raw, name)
        self.assertEqual((self.app / release.ALBUM).stat().st_mode & 0o777, 0o640)

    def test_pack_is_reproducible_and_only_go_is_added(self):
        self.assertEqual(release.ID, "go_model_1")
        self.assertEqual(self.sha, release.pack(self.source, self.root / "again.tar.gz"))
        self.assertEqual(set(self.files), {GO + "template.json", GO + "package/manifest.json", release.ALBUM})
        self.assertEqual(set(self.files) & self.before.keys(), {release.ALBUM})
        row = json.loads(self.files[GO + "template.json"])
        self.assertEqual((row["id"], row["title"], row["category"], row["packageVersion"], row["photoCount"]),
                         ("go_model_1", "gogo", "abstract", "1.0.2", 1))
        stage = self.root / "extracted"
        with tarfile.open(self.bundle) as archive:
            for item in archive:
                self.assertTrue(item.isfile())
                self.assertEqual((item.uname, item.gname, item.mtime), ("", "", 0))
                put(stage, item.name, archive.extractfile(item).read())
        self.assertEqual(release.read_bundle(stage)[0], self.files)
        put(stage, release.ALBUM, b"# altered")
        with self.assertRaisesRegex(ValueError, "bundle_hash_mismatch"):
            release.install(stage, self.app)
        self.assertFalse(self.get.called or self.process.called)
        self.check_tree(self.before)

    def test_preflight_install_repeat_and_explicit_rollback(self):
        self.assertIsNotNone(release.preflight(self.bundle, self.app))
        self.check_tree(self.before)
        self.assertFalse((self.app.parent / "releases").exists())
        backup = release.install(self.bundle, self.app)
        self.assertTrue(backup.is_dir())
        self.assertEqual(backup.stat().st_mode & 0o777, 0o700)
        self.check_tree({**self.before, **self.files})
        self.assertEqual(len(self.status(svc.CATALOG)["templates"]), 10)
        self.assertIn("DISPLAY_ACCEPTANCE_PENDING", self.output.getvalue())
        self.assertIsNone(release.install(self.bundle, self.app))
        self.assertEqual(len(self.restarts()), 1)
        self.assertEqual(list(backup.parent.iterdir()), [backup])
        release.rollback(backup, self.app)
        self.assertEqual(self.restarts(), [["systemctl", "restart", "photowall-selection"]] * 2)
        self.check_tree(self.before)
        self.assertEqual(len(self.status(svc.CATALOG)["templates"]), 9)

    def test_baseline_change_refused_before_writes(self):
        for name in (release.ALBUM, svc.NATIVE, svc.ROUTES, fixtures.GRID):
            with self.subTest(name=name):
                bad = (dict(json.loads(self.before[name]), sha256="0" * 64)
                       if name == fixtures.GRID else self.before[name] + b"\n# local change\n")
                path = put(self.app, name, bad)
                current = path.read_bytes()
                with self.assertRaises(ValueError):
                    release.install(self.bundle, self.app)
                self.check_tree({**self.before, name: current})
                self.assertFalse((self.app.parent / "releases").exists())
                path.write_bytes(self.before[name])
        self.assertFalse(self.get.called or self.process.called)

    def test_pending_work_refuses_install_and_activation_race_restores_tree(self):
        with put(self.jobs, "a/job.lock", b"").open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaisesRegex(ValueError, "locked"):
                release.install(self.bundle, self.app)
        put(self.jobs, "a/job.json", {"state": "render"})
        with self.assertRaisesRegex(ValueError, "pending_selection_job"):
            release.install(self.bundle, self.app)
        put(self.jobs, "a/job.json", {"state": "completed"})
        active = dict(binding_id="example", id="drop")
        put(self.publications, "a/active.json", active)
        receipt = "a/" + svc.digest(b"example|drop") + ".json"
        put(self.publications, receipt, dict(active, state="processing"))
        with self.assertRaisesRegex(ValueError, "pending_publication"):
            release.install(self.bundle, self.app)
        self.assertFalse((self.app.parent / "releases").exists())
        put(self.publications, receipt, dict(active, state="accepted"))
        with patch.object(svc, "check_idle", side_effect=[None, ValueError("new job")]):
            with self.assertRaisesRegex(ValueError, "new job"):
                release.install(self.bundle, self.app)
        self.assertEqual(self.restarts(), [])
        self.check_tree(self.before)

    def test_failed_restart_recovers_old_service(self):
        def fail_first_restart(cmd, **kwargs):
            if cmd[0] == "systemctl" and len(self.restarts()) == 1:
                raise subprocess.CalledProcessError(1, cmd)
            return subprocess.CompletedProcess(cmd, 0, stdout=b"")

        self.process.side_effect = fail_first_restart
        with self.assertRaises(subprocess.CalledProcessError):
            release.install(self.bundle, self.app)
        self.assertEqual(len(self.restarts()), 2)
        self.check_tree(self.before)

    def test_missing_go_after_restart_recovers_nine_templates(self):
        previous = self.status(svc.CATALOG)
        self.get.side_effect = lambda path: previous if path == svc.CATALOG else {"status": "ok"}
        with self.assertRaisesRegex(ValueError, "wrong_template_count"):
            release.install(self.bundle, self.app)
        self.assertEqual(len(self.restarts()), 2)
        self.check_tree(self.before)

    def test_rollback_protects_pending_job_and_independent_changes(self):
        backup = release.install(self.bundle, self.app)
        put(self.jobs, "a/job.json", {"state": "processing"})
        with self.assertRaisesRegex(ValueError, "pending_selection_job"):
            release.rollback(backup, self.app)
        self.check_tree({**self.before, **self.files})
        put(self.jobs, "a/job.json", {"state": "completed"})
        name = GO + "package/manifest.json"
        changed = b"# new revision"
        put(self.app, name, changed)
        with self.assertRaisesRegex(ValueError, "changed_since_release"):
            release.rollback(backup, self.app)
        self.check_tree({**self.before, **self.files, name: changed})
        self.assertEqual(len(self.restarts()), 1)


if __name__ == "__main__":
    unittest.main()
