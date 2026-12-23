"""Offline release tests. No real service, account, photo, publication or model access."""

import contextlib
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
    from . import install_daily_three as release, release_fixtures as fixtures
else:
    import install_daily_three as release
    import release_fixtures as fixtures


def put(root, name, data):
    target = root / name
    target.parent.mkdir(exist_ok=True, parents=True)
    target.write_bytes(data if isinstance(data, bytes) else json.dumps(data).encode())
    return target


class DailyDelta(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.base = Path(temp.name).resolve()
        cls.source = cls.base / "nine-033"
        for name in release.FILES:
            data = (fixtures.frozen("routes-nine-033.py.gz") if name == release.ROUTES
                    else fixtures.frozen("album-nine-040.py.gz") if name == release.ALBUM
                    else (fixtures.ROOT / name).read_bytes())
            put(cls.source, name, data)
        put(cls.source, release.NATIVE, fixtures.frozen("native-six.py.gz"))
        cls.bundle = cls.base / "delta.tar.gz"
        cls.sha = release.pack(cls.source, cls.bundle)
        cls.files, cls.added = release.read_bundle(cls.bundle)

    def setUp(self):
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        enter = stack.enter_context
        root = Path(enter(tempfile.TemporaryDirectory(dir=self.base))).resolve()
        self.app = root / "service/app"
        self.jobs = root / "data/daily-template-jobs"
        self.publications = self.app.parent / "state/publish-tasks"
        self.jobs.mkdir(parents=True)
        self.publications.mkdir(parents=True)
        self.output = enter(contextlib.redirect_stdout(io.StringIO()))
        self.run = enter(patch.object(release.service.subprocess, "run"))
        self.run.return_value.stdout = b""
        self.get = enter(patch.object(release.service, "get", side_effect=self.status))
        enter(patch.object(release.service.time, "sleep"))
        self.route = fixtures.frozen("routes-six.py.gz")
        enter(patch.object(release.service, "DATA", self.jobs.parent))
        put(self.app, release.ROUTES, self.route).chmod(0o640)
        self.previous = {}
        self.baseline = {release.NATIVE: (self.source / release.NATIVE).read_bytes(),
                         "backend/selection_gateway.py": b"# untouched gateway\n"}
        for key in release.PREVIOUS:
            name = f"assets/templates/{key}/template.json"
            self.baseline[name] = fixtures.historical(name)
            self.previous[key] = json.loads(self.baseline[name])
        for name, data in self.baseline.items():
            put(self.app, name, data)

    def status(self, path):
        if path == "/healthz":
            return {"status": "ok"}
        self.assertEqual(path, release.service.CATALOG)
        live = (self.app / release.ROUTES).read_bytes() == self.files[release.ROUTES]
        catalog = {**self.previous, **self.added} if live else self.previous
        return dict(contract=release.service.CONTRACT, templates=[
            dict(row, qualified=True, available=True, readiness="ready", width=1800, height=2400)
            for row in catalog.values()])

    def restarts(self):
        return [row.args[0] for row in self.run.call_args_list if row.args[0][0] == "systemctl"]

    def check_original(self):
        route = self.app / release.ROUTES
        self.assertEqual(route.read_bytes(), self.route)
        self.assertEqual(route.stat().st_mode & 0o777, 0o640)
        for name, data in self.baseline.items():
            self.assertEqual((self.app / name).read_bytes(), data)
        for name in set(release.FILES) - {release.ROUTES}:
            self.assertFalse((self.app / name).exists(), name)

    def test_repeatable_delta_only_and_extract_integrity(self):
        output = self.app.parent / "repeat.tar.gz"
        self.assertEqual(release.pack(self.source, output), self.sha)
        self.assertEqual(len(self.files), 14)
        self.assertEqual(set(self.added), {"traveljournal_model_1", "calendar_model_1", "dailylife_model_1"})
        self.assertNotIn(release.NATIVE, self.files)
        self.assertEqual({name for name in self.files if name.startswith("assets/")}, {
            f"assets/templates/{key}/{name}" for key in self.added
            for name in ("template.json", "package/manifest.json")})
        unpacked = self.app.parent / "extract"
        with tarfile.open(output) as archive:
            self.assertEqual(set(archive.getnames()), {*self.files, *release.HELPERS, release.INDEX})
            for item in archive:
                self.assertTrue(item.isfile())
                self.assertEqual((item.uname, item.gname, item.mtime), ("", "", 0))
                put(unpacked, item.name, archive.extractfile(item).read())
        self.assertEqual(release.read_bundle(unpacked), (self.files, self.added))
        put(unpacked, release.ALBUM, b"# altered")
        with self.assertRaisesRegex(ValueError, "bundle_hash_mismatch"):
            release.install(unpacked, self.app)
        self.assertFalse(self.get.called or self.run.called)
        self.check_original()

    def test_historical_pack_rejects_the_current_colorwalk_update(self):
        self.assertEqual(release.digest(self.files[release.ROUTES]),
                         "40d3e7bee882c892e929959c62f954175d45e372532febf65c1e629071c4b62e")
        output = self.app.parent / "unsafe.tar.gz"
        with self.assertRaisesRegex(ValueError, "unexpected_local_native"):
            release.pack(fixtures.ROOT, output)
        self.assertFalse(output.exists())
        self.assertFalse(self.get.called or self.run.called)

    def test_materials_descriptor_or_registration_change_is_rejected(self):
        for name, data, error in (
            (release.ROUTES, self.route, "missing_daily_registration"),
            (release.VISIBILITY, b"{}", "wrong_daily_visibility"),
            (release.ALBUM, b"# /Users/private/", "invalid_service_file"),
            ("backend/unrelated.py", b"pass", "unexpected_release_files"),
            *((f"assets/templates/{key}/template.json", b"{}", "wrong_daily_descriptor") for key in self.added),
            *((f"assets/templates/{key}/package/manifest.json", b"{}", "wrong_daily_inventory")
              for key in self.added),
        ):
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, error):
                release.validate({**self.files, name: data})
        broken = {k: v for k, v in self.files.items() if k != release.LIFE[0]}
        with self.assertRaisesRegex(ValueError, "unexpected_release_files"):
            release.validate(broken)

    def test_preflight_install_idempotence_rollback(self):
        release.preflight(self.bundle, self.app)
        self.check_original()
        self.assertFalse((self.app.parent / "releases").exists())
        backup = release.install(self.bundle, self.app)
        self.assertEqual((backup / "daily_template_routes.py").read_bytes(), self.route)
        for key, data in {**self.files, **self.baseline}.items():
            self.assertEqual((self.app / key).read_bytes(), data)
        self.assertIn("DISPLAY_ACCEPTANCE_PENDING", self.output.getvalue())
        self.assertIsNone(release.install(self.bundle, self.app))
        self.assertEqual(len(self.restarts()), 1)
        release.rollback(backup, self.app)
        self.assertEqual(self.restarts(), [["systemctl", "restart", "photowall-selection"]] * 2)
        self.check_original()

    def test_baseline_drift_and_concurrent_changes_refuse_activation(self):
        for name, data, error in (
            (release.NATIVE, b"# newer native", "native_baseline_mismatch"),
            (release.ROUTES, b"# newer route", "route_baseline_mismatch"),
            (fixtures.GRID, (fixtures.ROOT / fixtures.GRID).read_bytes(), "previous_template_changed"),
            (release.service.DESCRIPTOR, dict(self.previous[release.service.TEMPLATE], packageVersion="other"),
             "previous_template_changed"),
        ):
            old = (self.app / name).read_bytes()
            put(self.app, name, data)
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, error):
                release.install(self.bundle, self.app)
            put(self.app, name, old)
        self.assertFalse((self.app.parent / "releases").exists())
        put(self.app, release.ALBUM, b"# other module")
        with self.assertRaisesRegex(ValueError, "daily_three_file_exists"):
            release.install(self.bundle, self.app)
        self.assertFalse(self.get.called or self.run.called)

    def test_existing_or_incoming_job_blocks_switch(self):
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
        receipt = "a/" + release.digest(b"example|drop") + ".json"
        put(self.publications, receipt, dict(active, state="processing"))
        with self.assertRaisesRegex(ValueError, "pending_publication"):
            release.install(self.bundle, self.app)
        put(self.publications, receipt, dict(active, state="accepted"))
        self.run.return_value.stdout = b"POST /api/selection/five-pet"
        with self.assertRaisesRegex(ValueError, "recent_five_pet"):
            release.install(self.bundle, self.app)
        self.assertFalse((self.app.parent / "releases").exists())
        with patch.object(release.service, "check_idle", side_effect=[None, ValueError("busy")]):
            with self.assertRaisesRegex(ValueError, "busy"):
                release.install(self.bundle, self.app)
        self.assertEqual(self.restarts(), [])
        self.check_original()

    def test_incomplete_activation_rolls_back(self):
        prior = self.status(release.service.CATALOG)
        self.get.side_effect = lambda path: prior if path == release.service.CATALOG else {"status": "ok"}
        with self.assertRaisesRegex(ValueError, "wrong_template_count"):
            release.install(self.bundle, self.app)
        self.assertEqual(len(self.restarts()), 2)
        self.check_original()

    def test_failed_restart_restores_old_files_and_rechecks_catalog(self):
        done = subprocess.CompletedProcess([], 0, stdout=b"")
        self.run.side_effect = [done, done, subprocess.CalledProcessError(1, "systemctl"), done]
        with self.assertRaises(subprocess.CalledProcessError):
            release.install(self.bundle, self.app)
        self.assertEqual(len(self.restarts()), 2)
        self.check_original()

    def test_rollback_refuses_changed_module_or_busy_job(self):
        backup = release.install(self.bundle, self.app)
        put(self.jobs, "a/job.json", {"state": "processing"})
        with self.assertRaisesRegex(ValueError, "pending_selection_job"):
            release.rollback(backup, self.app)
        put(self.jobs, "a/job.json", {"state": "completed"})
        put(self.app, release.ALBUM, b"# changed after install")
        with self.assertRaisesRegex(ValueError, "changed_since_release"):
            release.rollback(backup, self.app)
        self.assertEqual((self.app / release.ROUTES).read_bytes(), self.files[release.ROUTES])
        self.assertEqual(len(self.restarts()), 1)


if __name__ == "__main__":
    unittest.main()
