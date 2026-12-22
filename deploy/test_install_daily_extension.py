"""Offline release tests, using a temporary service tree and simulated local GETs."""
from contextlib import redirect_stdout
from copy import deepcopy
import io
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import install_daily_extension as deploy, release_fixtures as fixtures
else:
    import install_daily_extension as deploy
    import release_fixtures as fixtures


class ReleaseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.root = Path(temp.name).resolve()
        # Use the actual six-template route. The current tree includes
        # daily_album, which this smaller bundle cannot install.
        cls.source = cls.root / "six"
        files = deploy.collect(fixtures.ROOT)
        files[deploy.ROUTES] = fixtures.frozen("routes-six-040.py.gz")
        for name, data in files.items():
            target = cls.source / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        cls.archive = cls.root / "daily.tar.gz"
        cls.archive_hash = deploy.pack(cls.source, cls.archive)
        cls.files, cls.added = deploy.read_bundle(cls.archive)

    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir=self.root)
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.app = self.base / "app"
        self.route = self.app / deploy.ROUTES
        self.route.parent.mkdir(parents=True)
        self.route.write_bytes(b"# verified route\n")
        self.route.chmod(0o640)
        self.baseline = deploy.digest(self.route.read_bytes())
        self.protected = ["backend/selection_gateway.py", "backend/daily_model.py", "backend/daily_abstract.py"]
        for name in self.protected:
            (self.app / name).write_bytes(b"# host code\n")
        self.old = {}
        for template in deploy.OLD:
            name = deploy.base(template) + "/template.json"
            row = json.loads((fixtures.ROOT / name).read_bytes())
            # The old ColorWalk on the machine may differ from the working copy.
            row["packageVersion"] = "existing-live-release"
            (self.app / name).parent.mkdir(parents=True)
            (self.app / name).write_text(json.dumps(row))
            self.old[template] = row
        self.after = {**self.old, **self.added}
        self.logs = io.StringIO()
        output = redirect_stdout(self.logs)
        output.__enter__()
        self.addCleanup(output.__exit__, None, None, None)
        self.service = self.mock(deploy.subprocess, "run")
        self.mock(deploy.time, "sleep")
        self.http = self.mock(deploy, "get", side_effect=self.respond)

    def mock(self, module, method, **opts):
        replacement = patch.object(module, method, **opts)
        self.addCleanup(replacement.stop)
        return replacement.start()

    def respond(self, path):
        if path == "/healthz":
            return {"status": "ok"}
        self.assertEqual(path, deploy.CATALOG)
        info = self.after if self.route.read_bytes() == self.files[deploy.ROUTES] else self.old
        return {"contract": deploy.CONTRACT, "templates": [
            dict(row, qualified=True, available=True, readiness="ready", width=1800, height=2400)
            for row in info.values()]}

    def unpack(self):
        bundle = self.base / "bundle"
        with tarfile.open(self.archive) as tar:
            for item in tar:
                path = deploy.safe(bundle, item.name)
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(tar.extractfile(item).read())
        return bundle

    def install(self):
        return deploy.install(self.archive, self.app, baseline=self.baseline)

    def assert_original(self):
        self.assertEqual(self.route.read_bytes(), b"# verified route\n")
        self.assertEqual(self.route.stat().st_mode & 0o777, 0o640)
        for path in self.files:
            if path != deploy.ROUTES:
                self.assertFalse((self.app / path).exists())
        for name in self.protected:
            self.assertEqual((self.app / name).read_bytes(), b"# host code\n")
        self.assertEqual(deploy.previous_catalog(self.app), self.old)

    def test_archive_is_repeatable_and_contains_only_the_approved_files(self):
        self.assertEqual(deploy.pack(self.source, self.base / "other.tar.gz"), self.archive_hash)
        with self.assertRaises(FileExistsError):
            deploy.pack(self.source, self.archive)
        with tarfile.open(self.archive) as tar:
            self.assertEqual(set(tar.getnames()), set(self.files) | {deploy.INDEX, *deploy.HELPERS})
            for item in tar:
                self.assertTrue(item.isfile())
                self.assertEqual((item.uname, item.gname, item.uid, item.gid, item.mtime), ("", "", 0, 0, 0))
        self.assertEqual(len(self.files), 62)
        for test in ("test_colorwalk.py", "test_protocol.py"):
            self.assertIn(f"assets/templates/{deploy.GRID}/package/runtime/{test}", self.files)
        self.assertEqual(set(self.added), {*deploy.NEW, deploy.PET, deploy.CHRISTMAS})
        christmas = deploy.christmas_release()
        self.assertEqual({n for n in self.files if n.startswith(christmas.PREFIX)},
                         {christmas.DESCRIPTOR, *christmas.ASSETS})
        self.assertIn(christmas.MODULE, self.files)
        self.assertIn("backend/petshare.py", self.files)
        self.assertIn("assets/templates/petshare_model_1/package/src/pipeline.py", self.files)
        self.assertFalse(self.http.called or self.service.called)

    def test_unpacked_installer_only_updates_requested_paths_and_can_revert(self):
        bundle = self.unpack()
        backup = deploy.install(bundle, self.app, baseline=self.baseline)
        self.assertEqual((backup / deploy.ROUTES).read_bytes(), b"# verified route\n")
        self.assertEqual(self.route.stat().st_mode & 0o777, 0o640)
        self.assertEqual(deploy.previous_catalog(self.app, include_petshare=True, include_christmas=True), self.after)
        self.assertEqual(set(deploy.previous_catalog(self.app, include_petshare=True)),
                         {*deploy.OLD, *deploy.NEW, deploy.PET})
        self.assertEqual(set(deploy.previous_catalog(self.app)), {*deploy.OLD, *deploy.NEW})
        self.assertIn("DISPLAY_ACCEPTANCE_PENDING", self.logs.getvalue())
        self.assertIsNone(deploy.install(bundle, self.app))  # No restart or rewrite for a repeat.
        self.service.assert_called_once_with(["systemctl", "restart", "photowall-selection"],
                                             check=True, timeout=90)
        deploy.rollback(backup, self.app)
        self.assert_original()
        self.assertEqual(self.service.call_count, 2)

    def test_baseline_required_for_changed_route(self):
        with self.assertRaisesRegex(ValueError, "baseline_mismatch"):
            deploy.install(self.archive, self.app)
        self.assertFalse(self.http.called or self.service.called)
        self.assert_original()

    def test_petshare_uses_the_same_pinned_inventory_in_the_combined_bundle(self):
        pipeline = deploy.base(deploy.PET) + "/package/src/pipeline.py"
        with self.assertRaisesRegex(ValueError, "petshare_file_mismatch"):
            deploy.validate({**self.files, pipeline: b"# changed\n"})
        for name in (pipeline, deploy.PET_MODULE):
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "unexpected_release_files"):
                deploy.validate({k: v for k, v in self.files.items() if k != name})
        self.assertFalse(self.http.called or self.service.called)

    def test_christmas_shipping_uses_only_checked_snapshot_and_no_desktop_runtime(self):
        bundle = self.unpack()
        christmas = deploy.christmas_release()
        desktop = bundle / christmas.PREFIX / "package/Start.command"
        desktop.write_bytes(b"# Desktop launcher must stay out of the release\n")
        self.assertEqual(deploy.pack(bundle, self.base / "limited.tar.gz"), self.archive_hash)
        with self.assertRaisesRegex(ValueError, "bundle_hash_mismatch"):
            deploy.read_bundle(bundle)
        for name in christmas.ASSETS:
            with self.subTest(asset=name), self.assertRaisesRegex(ValueError, "asset_changed"):
                deploy.validate({**self.files, name: self.files[name] + b" "})
        with self.assertRaisesRegex(ValueError, "unexpected_release_files"):
            deploy.validate({k: v for k, v in self.files.items() if k != christmas.MODULE})
        with self.assertRaisesRegex(ValueError, "unexpected_release_files"):
            deploy.validate({**self.files, desktop.relative_to(bundle).as_posix(): desktop.read_bytes()})
        self.assertFalse(self.http.called or self.service.called)

    def test_combined_service_and_standalone_delta_require_different_colorwalk_versions(self):
        christmas = deploy.christmas_release()
        self.assertEqual(self.added[deploy.GRID]["packageVersion"], "0.4.0")
        self.assertIn(b"color_scan_complete", self.files[deploy.ROUTES])
        self.assertNotIn(b"daily_album", self.files[deploy.ROUTES])
        with self.assertRaisesRegex(ValueError, "unexpected_combined_service"):
            deploy.validate({**self.files, deploy.ROUTES: fixtures.frozen("routes-six.py.gz")})
        with self.assertRaisesRegex(ValueError, "unexpected_color_change"):
            christmas.validate({n: self.files[n] for n in christmas.FILES})
        for name in (deploy.NATIVE, deploy.ROUTES):
            with self.subTest(module=name), self.assertRaisesRegex(ValueError, "unexpected_combined_service"):
                deploy.validate({**self.files, name: self.files[name] + b"\n"})
        self.assertFalse(self.http.called or self.service.called)

    def test_six_template_pack_rejects_the_nine_template_route(self):
        output = self.base / "unsafe.tar.gz"
        with self.assertRaisesRegex(ValueError, "unexpected_combined_service"):
            deploy.pack(fixtures.ROOT, output)
        self.assertFalse(output.exists())
        self.assertFalse(self.http.called or self.service.called)

    def test_standalone_petshare_backup_cannot_be_reverted_with_combined_installer(self):
        backup = self.install()
        path = backup / "restore.json"
        record = json.loads(path.read_bytes())
        record.pop("kind")
        path.write_text(json.dumps(record))
        with self.assertRaisesRegex(ValueError, "not_daily_extension_backup"):
            deploy.rollback(backup, self.app)
        self.assertEqual((self.app / deploy.PET_MODULE).read_bytes(), self.files[deploy.PET_MODULE])
        self.assertEqual(self.service.call_count, 1)

    def test_four_template_host_retains_both_previous_native_templates_on_rollback(self):
        for name, data in self.files.items():
            if name == deploy.NATIVE or any(name.startswith(deploy.base(t) + "/") for t in deploy.NEW):
                path = self.app / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"# previous native module\n" if name == deploy.NATIVE else data)
        self.old.update({key: self.added[key] for key in deploy.NEW})
        backup = self.install()
        self.assertEqual(deploy.previous_catalog(self.app, include_petshare=True, include_christmas=True), self.after)
        deploy.rollback(backup, self.app)
        self.assertEqual(deploy.previous_catalog(self.app, include_petshare=True), self.old)
        self.assertEqual((self.app / deploy.NATIVE).read_bytes(), b"# previous native module\n")
        self.assertFalse((self.app / deploy.PET_MODULE).exists())

    def test_five_template_host_restores_petshare_and_removes_only_christmas(self):
        christmas = deploy.christmas_release()
        self.old.update({key: row for key, row in self.added.items() if key != deploy.CHRISTMAS})
        # A five-template service already uses the same route as this release.
        for name, data in self.files.items():
            if name != deploy.NATIVE and name in christmas.FILES:
                continue
            path = self.app / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"# previous native\n" if name == deploy.NATIVE else data)
        self.baseline = deploy.digest(self.route.read_bytes())
        def respond(path):
            if path == "/healthz":
                return {"status": "ok"}
            activated = (self.app / deploy.NATIVE).read_bytes() == self.files[deploy.NATIVE]
            rows = self.after if activated else self.old
            return {"contract": deploy.CONTRACT, "templates": [
                dict(row, qualified=True, available=True, readiness="ready", width=1800, height=2400)
                for row in rows.values()]}
        self.http.side_effect = respond
        backup = self.install()
        record = json.loads((backup / "restore.json").read_bytes())
        self.assertEqual(record["catalog"], self.old)
        self.assertEqual(set(record["changes"]), set(christmas.FILES))
        self.assertIsNone(self.install())
        deploy.rollback(backup, self.app)
        self.assertEqual((self.app / deploy.NATIVE).read_bytes(), b"# previous native\n")
        self.assertEqual((self.app / deploy.PET_MODULE).read_bytes(), self.files[deploy.PET_MODULE])
        for name in set(christmas.FILES) - {deploy.NATIVE}:
            self.assertFalse((self.app / name).exists(), name)
        self.assertEqual(self.service.call_count, 2)

    def test_incomplete_wrong_or_unready_catalog_is_detected(self):
        for target in self.after:
            for field, value in [("id", "other"), ("sha256", "bad"), ("renderer", "other"),
                                 ("available", False), ("qualified", 1), ("width", 1),
                                 ("readiness", "pending"), ("packageVersion", "old")]:
                with self.subTest(target=target, field=field):
                    rows = [dict(row, qualified=True, available=True, readiness="ready", width=1800, height=2400)
                            for row in self.after.values()]
                    next(row for row in rows if row["id"] == target)[field] = value
                    with self.assertRaises(ValueError):
                        deploy.check_catalog({"contract": deploy.CONTRACT, "templates": rows}, self.after)
        with self.assertRaises(ValueError):
            deploy.check_catalog(self.respond(deploy.CATALOG), self.after)

    def test_bad_original_service_never_touched(self):
        self.http.side_effect = OSError("not running")
        with self.assertRaises(OSError):
            self.install()
        self.assertFalse(self.service.called)
        self.assert_original()

    def test_post_restart_failure_restores_files_and_rechecks_previous_catalog(self):
        self.after = deepcopy(self.after)
        self.after[deploy.GRID]["packageVersion"] = "wrong"
        with self.assertRaisesRegex(ValueError, "wrong_template_version"):
            self.install()
        self.assertEqual(self.service.call_count, 2)
        self.assertEqual(self.http.call_args.args, (deploy.CATALOG,))
        self.assertNotIn("CATALOG_READY", self.logs.getvalue())
        self.assert_original()

    def test_service_failure_and_partial_write_restore_old_content(self):
        self.service.side_effect = [subprocess.CalledProcessError(1, "systemctl"), None]
        with self.assertRaises(subprocess.CalledProcessError):
            self.install()
        self.assert_original()
        self.service.side_effect = None
        old_replace = deploy.replace

        def write(path, content, metadata):
            if path == self.route:
                raise OSError("route write failed")
            old_replace(path, content, metadata)

        with patch.object(deploy, "replace", side_effect=write), self.assertRaisesRegex(OSError, "route write"):
            self.install()
        self.assert_original()

    def test_modified_destination_blocks_rollback_before_any_changes(self):
        backup = self.install()
        (self.app / deploy.NATIVE).write_bytes(b"# unrelated new changes\n")
        with self.assertRaisesRegex(ValueError, "changed_since_release"):
            deploy.rollback(backup, self.app)
        self.assertEqual(self.route.read_bytes(), self.files[deploy.ROUTES])
        self.assertEqual((self.app / deploy.NATIVE).read_bytes(), b"# unrelated new changes\n")
        self.assertEqual(self.service.call_count, 1)

    def test_package_checks_block_tampering_and_unlisted_data(self):
        bundle = self.unpack()
        package = bundle / deploy.base(deploy.GRID) / "package"
        helper = package / "runtime/run.py"
        helper.write_text("pass\n")
        with self.assertRaisesRegex(ValueError, "bundle_hash_mismatch"):
            deploy.read_bundle(bundle)
        with self.assertRaisesRegex(ValueError, "handoff_file_mismatch"):
            deploy.pack(bundle, self.base / "wrong.tar.gz")
        helper.write_bytes(self.files[helper.relative_to(bundle).as_posix()])
        (package / ".DS_Store").write_bytes(b"ignore")
        cache = package / "__pycache__"
        cache.mkdir()
        (cache / "local.pyc").write_bytes(b"ignore")
        self.assertEqual(deploy.read_bundle(bundle)[0], self.files)
        (package / ".env").write_bytes(b"not-for-release")
        with self.assertRaisesRegex(ValueError, "unexpected_release_files"):
            deploy.pack(bundle, self.base / "private.tar.gz")
        self.assertFalse(self.http.called or self.service.called)

    def test_symlinks_are_rejected_in_both_trees(self):
        bundle = self.unpack()
        (bundle / deploy.NATIVE).unlink()
        (bundle / deploy.NATIVE).symlink_to(self.source / deploy.NATIVE)
        with self.assertRaisesRegex(ValueError, "symlink"):
            deploy.read_bundle(bundle)
        (self.app / deploy.NATIVE).symlink_to(self.route)
        with self.assertRaisesRegex(ValueError, "symlink"):
            self.install()
        self.assertFalse(self.http.called or self.service.called)


if __name__ == "__main__":
    unittest.main()
