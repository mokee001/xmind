"""Exercise the release in isolation. All system and HTTP calls are simulated."""

from contextlib import redirect_stdout
import fcntl
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import time
import unittest
from unittest.mock import patch

if __package__:
    from . import install_petshare as release
else:
    import install_petshare as release


class PetShareReleaseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        directory = tempfile.TemporaryDirectory()
        cls.addClassCleanup(directory.cleanup)
        cls.root = Path(directory.name).resolve()
        cls.current = Path(__file__).resolve().parents[1]
        cls.source = cls.root / "five"
        # Exercise the standalone workflow against a five-template source
        # fixture. The current tree intentionally needs an additional module.
        for name in (release.ROUTES, release.MODULE,
                     *(n for n in release.collect(cls.current) if n.startswith(release.PREFIX)),
                     *(release.service.base(t) + "/template.json"
                       for t in {**release.service.OLD, **release.service.NEW})):
            path = cls.source / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(cls.current / name, path)
        # The current route needs daily_album. Simulate the unchanged legacy
        # route in both the release and the host, just as for the native fixture.
        prior_route = b"from . import daily_native\n"
        (cls.source / release.ROUTES).write_bytes(prior_route)
        route_pin = patch.object(release, "ROUTE_HASH", release.digest(prior_route))
        route_pin.start()
        cls.addClassCleanup(route_pin.stop)
        prior = b"from . import petshare\nIDS = (petshare.ID,)\n"
        (cls.source / release.NATIVE).write_bytes(prior)
        pin = patch.object(release, "FIVE_NATIVE", release.digest(prior))
        pin.start()
        cls.addClassCleanup(pin.stop)
        cls.bundle = cls.root / "stage.tar.gz"
        cls.sha = release.pack(cls.source, cls.bundle)
        cls.files, cls.descriptor = release.read_bundle(cls.bundle)

    def setUp(self):
        directory = tempfile.TemporaryDirectory(dir=self.root)
        self.addCleanup(directory.cleanup)
        self.temp = Path(directory.name)
        self.app = self.temp / "app"
        self.data = self.temp / "data"
        self.jobs = self.data / "daily-template-jobs"
        self.jobs.mkdir(parents=True)
        self.route = self.app / release.ROUTES
        self.native = self.app / release.NATIVE
        self.route.parent.mkdir(parents=True)
        shutil.copyfile(self.source / release.ROUTES, self.route)
        self.native.write_bytes(b"# simulated four-template service\n")
        self.native.chmod(0o640)
        self.patch(release, "BASELINE", release.digest(self.native.read_bytes()))
        self.patch(release, "DATA", self.data)
        self.protected = {}
        for name in {**release.service.OLD, **release.service.NEW}:
            path = Path(release.service.base(name)) / "template.json"
            (self.app / path).parent.mkdir(parents=True)
            self.protected[self.app / path] = (self.source / path).read_bytes()
            (self.app / path).write_bytes(self.protected[self.app / path])
        self.protected[self.route] = self.route.read_bytes()
        self.previous = release.service.previous_catalog(self.app)
        self.after = {**self.previous, release.TEMPLATE: self.descriptor}
        self.logs = redirect_stdout(io.StringIO())
        self.logs.__enter__()
        self.addCleanup(self.logs.__exit__, None, None, None)
        self.calls = self.patch(subprocess, "run", side_effect=self.simulate)
        self.http = self.patch(release.service, "get", side_effect=self.get)
        self.patch(time, "sleep")
        self.journal = b""
        self.reject_new = False
        self.restarts = 0

    def patch(self, obj, key, *args, **kwargs):
        mock = patch.object(obj, key, *args, **kwargs)
        self.addCleanup(mock.stop)
        return mock.start()

    def simulate(self, command, **options):
        if command[0] == "journalctl":
            self.assertIn("photowall-selection", command)
            return subprocess.CompletedProcess(command, 0, stdout=self.journal)
        self.assertEqual(command, ["systemctl", "restart", "photowall-selection"])
        self.restarts += 1
        return subprocess.CompletedProcess(command, 0)

    def get(self, path):
        if path == "/healthz":
            return {"status": "ok"}
        self.assertEqual(path, release.service.CATALOG)
        installed = self.native.read_bytes() == self.files[release.NATIVE]
        expected = self.after if installed else self.previous
        rows = [dict(info, available=True, qualified=True, readiness="ready", width=1800, height=2400)
                for info in expected.values()]
        if self.reject_new and installed:
            rows[0]["available"] = False
        return {"contract": release.service.CONTRACT, "templates": rows}

    def check_original(self):
        self.assertEqual(release.digest(self.native.read_bytes()), release.BASELINE)
        self.assertEqual(self.native.stat().st_mode & 0o777, 0o640)
        for path, data in self.protected.items():
            self.assertEqual(path.read_bytes(), data)
        for name in set(self.files) - {release.NATIVE}:
            self.assertFalse((self.app / name).exists())

    def test_deterministic_approved_delta_only(self):
        self.assertEqual(release.pack(self.source, self.temp / "other.tar.gz"), self.sha)
        self.assertEqual(len(self.files), 19)
        self.assertNotIn(release.ROUTES, self.files)
        with tarfile.open(self.bundle) as tar:
            self.assertEqual(set(tar.getnames()), {*self.files, *release.HELPERS, release.INDEX})
            for item in tar:
                self.assertTrue(item.isfile())
                self.assertEqual((item.uname, item.gname, item.uid, item.gid, item.mtime), ("", "", 0, 0, 0))
        self.assertFalse(self.http.called or self.calls.called)
        with self.assertRaisesRegex(ValueError, "petshare_file_mismatch"):
            release.validate({**self.files, release.PACKAGE + "src/pipeline.py": b"pass"})
        with self.assertRaisesRegex(ValueError, "unexpected_release_files"):
            release.validate({**self.files, "backend/unrelated.py": b"pass"})
        with self.assertRaisesRegex(ValueError, "wrong_petshare_descriptor"):
            release.validate({**self.files, release.DESCRIPTOR: b"{}"})

    def test_standalone_does_not_ship_a_service_that_needs_christmas(self):
        output = self.temp / "incomplete.tar.gz"
        with self.assertRaisesRegex(ValueError, "unexpected_local_route"):
            release.pack(self.current, output)
        with patch.object(release, "ROUTE_HASH", release.digest((self.current / release.ROUTES).read_bytes())):
            with self.assertRaisesRegex(ValueError, "expected_five_template_native"):
                release.pack(self.current, output)
        self.assertFalse(output.exists())
        self.assertFalse(self.calls.called or self.http.called)

    def test_only_exact_legacy_manifest_allows_older_helpers(self):
        stage = self.temp / "prior-release"
        with tarfile.open(self.bundle) as archive:
            for member in archive:
                path = release.safe(stage, member.name)
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(archive.extractfile(member).read())
        helper = stage / release.SCRIPT
        manifest = stage / release.INDEX
        def refresh():
            index = json.loads(manifest.read_bytes())
            index[release.SCRIPT] = release.digest(helper.read_bytes())
            manifest.write_text(json.dumps(index, sort_keys=True))
        helper.write_bytes(b"# historical helper\n")
        refresh()
        with patch.object(release, "LEGACY_INDEX", release.digest(manifest.read_bytes())):
            self.assertEqual(release.read_bundle(stage), (self.files, self.descriptor))
            helper.write_bytes(b"# untrusted helper\n")
            refresh()
            with self.assertRaisesRegex(ValueError, "installer_mismatch"):
                release.read_bundle(stage)

    def test_unpacked_install_repeat_and_rollback(self):
        stage = self.temp / "stage"
        with tarfile.open(self.bundle) as tar:
            for item in tar:
                path = release.safe(stage, item.name)
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(tar.extractfile(item).read())
        backup = release.install(stage, self.app)
        self.assertIsNone(release.install(stage, self.app))
        self.assertEqual(self.restarts, 1)
        self.assertEqual(self.native.stat().st_mode & 0o777, 0o640)
        for name, data in self.files.items():
            self.assertEqual((self.app / name).read_bytes(), data)
        for path, data in self.protected.items():
            self.assertEqual(path.read_bytes(), data)
        self.assertEqual(self.previous["sticker_model_1"]["packageVersion"], "0.2.5")
        release.rollback(backup, self.app)
        self.check_original()
        self.assertEqual(self.restarts, 2)
        (stage / release.MODULE).write_text("pass")
        with self.assertRaisesRegex(ValueError, "bundle_hash_mismatch"):
            release.install(stage, self.app)
        self.check_original()

    def test_refuses_unexpected_native_route_or_existing_module(self):
        for path, reason in ((self.native, "native_baseline_mismatch"), (self.route, "route_baseline_mismatch")):
            data = path.read_bytes()
            path.write_bytes(b"# changed\n")
            with self.assertRaisesRegex(ValueError, reason):
                release.install(self.bundle, self.app)
            path.write_bytes(data)
        new_path = self.app / release.MODULE
        new_path.write_bytes(b"# unrelated work\n")
        with self.assertRaisesRegex(ValueError, "petshare_file_exists"):
            release.install(self.bundle, self.app)
        self.assertEqual(new_path.read_bytes(), b"# unrelated work\n")
        self.assertFalse(self.calls.called)

    def test_live_generation_publication_and_five_pet_guard(self):
        directory = self.jobs / "test"
        directory.mkdir()
        job = directory / "job.json"
        for state in ("processing", "render"):
            job.write_text(json.dumps({"state": state}))
            with self.assertRaisesRegex(ValueError, "pending_selection_job"):
                release.install(self.bundle, self.app)
        job.write_text('{"state":"completed"}')
        with (directory / "job.lock").open("wb") as stream:
            fcntl.flock(stream, fcntl.LOCK_EX)
            with self.assertRaisesRegex(ValueError, "selection_or_publication_locked"):
                release.install(self.bundle, self.app)
        publications = self.temp / "state/publish-tasks/example"
        publications.mkdir(parents=True)
        (publications / "active.json").write_text('{"id":"a","binding_id":"b"}')
        receipt = publications / (release.digest(b"b|a") + ".json")
        receipt.write_text('{"state":"processing"}')
        with self.assertRaisesRegex(ValueError, "pending_publication"):
            release.install(self.bundle, self.app)
        receipt.write_text('{"state":"accepted"}')
        self.journal = b"POST /api/selection/five-pet HTTP/1.1"
        with self.assertRaisesRegex(ValueError, "recent_five_pet_request"):
            release.install(self.bundle, self.app)
        self.check_original()
        self.assertEqual(self.restarts, 0)
        self.journal = b""
        job.write_text('{"state":"processing"}')
        os.utime(job, (0, 0))
        release.check_idle(self.app)

    def test_activity_between_snapshot_and_switch_removes_new_files(self):
        self.patch(release, "check_idle", side_effect=[None, ValueError("pending_selection_job")])
        with self.assertRaisesRegex(ValueError, "pending_selection_job"):
            release.install(self.bundle, self.app)
        self.check_original()
        self.assertEqual(self.restarts, 0)

    def test_bad_new_catalog_auto_rolls_back(self):
        self.reject_new = True
        with self.assertRaisesRegex(ValueError, "template_not_ready"):
            release.install(self.bundle, self.app)
        self.check_original()
        self.assertEqual(self.restarts, 2)

    def test_rollback_refuses_busy_or_modified_installation(self):
        backup = release.install(self.bundle, self.app)
        self.journal = b"POST /api/selection/five-pet HTTP/1.1"
        with self.assertRaisesRegex(ValueError, "recent_five_pet_request"):
            release.rollback(backup, self.app)
        self.journal = b""
        (self.app / release.MODULE).write_text("# updated after release")
        with self.assertRaisesRegex(ValueError, "changed_since_release"):
            release.rollback(backup, self.app)
        self.assertEqual(self.native.read_bytes(), self.files[release.NATIVE])
        self.assertEqual(self.restarts, 1)


if __name__ == "__main__":
    unittest.main()
