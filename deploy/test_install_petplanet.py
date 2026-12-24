"""Rehearse the isolated Pet Planet 1.1.1 to 1.2.0 upgrade. Never contact a service or use real album data."""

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
    from . import install_petplanet as release, release_fixtures as fixtures
else:
    import install_petplanet as release
    import release_fixtures as fixtures


svc = release.service
PREVIOUS = (
    "colorwalk_model_1", "cool_model_1", "sticker_model_1", "colorwalk_model_2",
    "petshare_model_1", "christmas_model_1", "traveljournal_model_1", "calendar_model_1", "dailylife_model_1", "go_model_1",
)
PLANET = "assets/templates/petplanet_model_1/"


def put(root, name, data):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else json.dumps(data).encode())
    return path


class PlanetUpgrade(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.base = Path(temp.name).resolve()
        cls.bundle = cls.base / "petplanet.tar.gz"
        cls.sha = release.pack(fixtures.ROOT, cls.bundle)
        cls.files, _ = release.read_bundle(cls.bundle)
        # Recreate the previous three service files without shipping any artwork
        # or bundling the unapproved 1.1.1 release. Verify against its exact pins.
        old = json.loads(cls.files[release.DESCRIPTOR])
        old.update(packageVersion="1.1.1", archive="petplanet_model_1_1.1.1.zip",
                   sha256="436f271acea49b1e8642c944c0ba3034486ed7b033fbb6cae313c7201f85df9b",
                   assetManifestSHA256=release.OLD_PINS[release.MANIFEST])
        album = cls.files[release.ALBUM].decode()
        album = album.replace("1.2.0", "1.1.1").replace(
            json.loads(cls.files[release.MANIFEST])["layout.json"],
            "38e3b4c09306bdf6163e8f90cb49a26136874e45af9f4199631ff5846b26841c")
        album = album.replace('"C01": (3, 14)', '"C01": (3, 7)').replace("nine details", "two details")
        cls.before = {
            release.ALBUM: album.encode(),
            release.DESCRIPTOR: (json.dumps(old, indent=2, ensure_ascii=False) + "\n").encode(),
            release.MANIFEST: b'{\n  "layout.json": "38e3b4c09306bdf6163e8f90cb49a26136874e45af9f4199631ff5846b26841c"\n}\n',
            "backend/selection_gateway.py": b"# unrelated test file\n"}
        if {n: svc.digest(cls.before[n]) for n in release.FILES} != release.OLD_PINS:
            raise AssertionError("wrong 1.1.1 test baseline")
        for name in (svc.NATIVE, svc.ROUTES, *(f"assets/templates/{key}/template.json" for key in PREVIOUS)):
            cls.before[name] = (fixtures.ROOT / name).read_bytes()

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
        if svc.digest(self.before[svc.ROUTES]) == release.BASELINE[svc.ROUTES]:
            # The template-only archive contains the pre-scheduler route.
            enter(patch.object(release, "SCHEDULED_ROUTE", svc.digest(self.before[svc.ROUTES])))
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
        keys = (*PREVIOUS, release.ID)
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

    def test_pack_is_reproducible_and_only_planet_is_upgraded(self):
        self.assertEqual(release.ID, "petplanet_model_1")
        self.assertEqual(self.sha, release.pack(fixtures.ROOT, self.root / "again.tar.gz"))
        self.assertEqual(set(self.files), {PLANET + "template.json", PLANET + "package/manifest.json", release.ALBUM})
        self.assertEqual(set(self.files) & self.before.keys(), set(release.FILES))
        row = json.loads(self.files[PLANET + "template.json"])
        self.assertEqual((row["id"], row["title"], row["category"], row["packageVersion"], row["photoCount"]),
                         ("petplanet_model_1", "宠物星球", "pets", "1.2.0", 1))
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
        self.assertEqual(len(self.status(svc.CATALOG)["templates"]), 11)
        self.assertIn("DISPLAY_ACCEPTANCE_PENDING", self.output.getvalue())
        self.assertIsNone(release.install(self.bundle, self.app))
        self.assertEqual(len(self.restarts()), 1)
        self.assertEqual(list(backup.parent.iterdir()), [backup])
        release.rollback(backup, self.app)
        self.assertEqual(self.restarts(), [["systemctl", "restart", "photowall-selection"]] * 2)
        self.check_tree(self.before)
        self.assertEqual(len(self.status(svc.CATALOG)["templates"]), 11)

    def test_scheduled_display_is_not_interrupted(self):
        folder = self.app.parent / "state/cloud-daily"
        with put(folder, "example.lock", b"").open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaisesRegex(ValueError, "cloud_daily_busy"):
                release.install(self.bundle, self.app)
            self.check_tree(self.before)

    def test_baseline_change_refused_before_writes(self):
        for name in (*release.FILES, svc.NATIVE, svc.ROUTES, fixtures.GRID):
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

    def test_reject_partial_update_before_touching_other_files(self):
        for name in release.FILES:
            put(self.app, name, self.files[name])
            with self.assertRaisesRegex(ValueError, "wrong_planet_baseline"):
                release.install(self.bundle, self.app)
            self.check_tree({**self.before, name: self.files[name]})
            put(self.app, name, self.before[name])
        self.assertFalse(self.get.called or self.process.called)

    def test_failed_write_recovers_changed_file(self):
        original = svc.replace

        def fail_second_file(path, data, meta):
            if path == self.app / release.MANIFEST:
                raise OSError("write failed")
            original(path, data, meta)

        with patch.object(svc, "replace", side_effect=fail_second_file):
            with self.assertRaisesRegex(OSError, "write failed"):
                release.install(self.bundle, self.app)
        self.check_tree(self.before)
        self.assertEqual(len(self.restarts()), 1)

    def test_backup_integrity_required_for_rollback(self):
        backup = release.install(self.bundle, self.app)
        for name in release.FILES:
            path = put(backup, name, b"x")
            with self.assertRaises((ValueError, json.JSONDecodeError)):
                release.rollback(backup, self.app)
            self.check_tree({**self.before, **self.files})
            path.write_bytes(self.before[name])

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

    def test_stale_planet_after_restart_recovers_all_eleven_templates(self):
        previous = self.status(svc.CATALOG)
        self.get.side_effect = lambda path: previous if path == svc.CATALOG else {"status": "ok"}
        with self.assertRaisesRegex(ValueError, "wrong_template_version"):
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
        name = PLANET + "package/manifest.json"
        changed = b"# new revision"
        put(self.app, name, changed)
        with self.assertRaisesRegex(ValueError, "changed_since_release"):
            release.rollback(backup, self.app)
        self.check_tree({**self.before, **self.files, name: changed})
        self.assertEqual(len(self.restarts()), 1)


if __name__ == "__main__":
    unittest.main()
