"""Offline tests. All service checks and restarts are simulated in a temporary tree."""

from contextlib import redirect_stdout
from copy import deepcopy
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import release_fixtures as fixtures
    from . import install_daily_templates as deploy
else:
    import release_fixtures as fixtures
    import install_daily_templates as deploy


class InstallerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.app = root / "app"
        self.gateway = self.app / "backend/selection_gateway.py"
        self.gateway.parent.mkdir(parents=True)
        self.gateway.write_text("import sys\n")
        self.old = self.app / "backend/daily_abstract.py"
        self.old.write_text("# previous release\n")
        self.old.chmod(0o640)
        self.bundle = root / "bundle"
        self.source = Path(__file__).resolve().parents[1]
        metadata = []
        for template in deploy.TEMPLATES:
            relative = Path("assets/templates") / template
            if template == deploy.native.CHRISTMAS:
                christmas = deploy.native.christmas_release()
                for name in (christmas.DESCRIPTOR, *christmas.ASSETS):
                    (self.bundle / name).parent.mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(self.source / name, self.bundle / name)
            else:
                shutil.copytree(self.source / relative, self.bundle / relative,
                                ignore=shutil.ignore_patterns("__pycache__", ".DS_Store"))
            info = json.loads((self.bundle / relative / "template.json").read_bytes())
            metadata.append(dict(info, readiness="ready", qualified=True, width=1800, height=2400))
        self.catalog = {"contract": deploy.CONTRACT, "templates": metadata}
        self.expected = {row["id"]: deepcopy(row) for row in metadata}
        (self.bundle / "backend").mkdir()
        for module in deploy.MODULES:
            (self.bundle / module).parent.mkdir(parents=True, exist_ok=True)
            if module == deploy.native.ROUTES:
                (self.bundle / module).write_bytes(fixtures.go_source(module))
            else:
                shutil.copyfile(self.source / module, self.bundle / module)
        self.manifest = self.bundle / "daily-template-files.json"
        self.refresh_manifest()
        self.service = self.mock(deploy.subprocess, "run")
        self.mock(deploy.time, "sleep")
        self.deps = self.mock(deploy, "check_dependencies")
        self.probe = self.mock(deploy, "check_live_model")
        self.http = self.mock(deploy.urllib.request, "urlopen", side_effect=self.respond)
        self.logs = io.StringIO()
        stream = redirect_stdout(self.logs)
        stream.__enter__()
        self.addCleanup(stream.__exit__, None, None, None)

    def mock(self, module, name, **opts):
        replacement = patch.object(module, name, **opts)
        self.addCleanup(replacement.stop)
        return replacement.start()

    def refresh_manifest(self):
        data = {str(p.relative_to(self.bundle)): hashlib.sha256(p.read_bytes()).hexdigest()
                for p in self.bundle.rglob("*") if p.is_file() and p != self.manifest}
        self.manifest.write_text(json.dumps(data))

    def respond(self, url, timeout):
        self.assertGreater(timeout, 0)
        if url == deploy.SELECTION + "/healthz":
            value = {"status": "ok"}
        elif url == deploy.SELECTION + "/api/selection/daily-template/catalog":
            value = self.catalog
        else:
            self.fail("unexpected HTTP request")
        stream = io.BytesIO(json.dumps(value).encode())
        stream.status = 200
        stream.geturl = lambda: url
        return stream

    def test_eleven_matching_versions_are_only_catalog_ready(self):
        self.assertEqual(set(self.expected), {"colorwalk_model_1", "cool_model_1",
                                              "sticker_model_1", "colorwalk_model_2", "petshare_model_1",
                                              "christmas_model_1", "calendar_model_1", "traveljournal_model_1",
                                              "dailylife_model_1", "go_model_1", "petplanet_model_1"})
        self.assertEqual(self.expected[deploy.native.GRID]["packageVersion"], "0.4.0")
        self.assertEqual(self.expected[deploy.native.GRID]["title"], "颜色验证码")
        self.assertEqual(self.expected[deploy.planet.ID]["title"], "宠物星球")
        self.assertEqual(self.expected[deploy.planet.ID]["packageVersion"], "1.2.0")
        backup = deploy.install(self.bundle, self.app)
        for name, digest in json.loads(self.manifest.read_bytes()).items():
            self.assertEqual(hashlib.sha256((self.app / name).read_bytes()).hexdigest(), digest, name)
        self.assertEqual((backup / "backend/daily_abstract.py").read_bytes(), b"# previous release\n")
        self.assertEqual(self.gateway.read_bytes().count(deploy.REGISTRATION), 1)
        self.assertEqual(self.old.stat().st_mode & 0o777, 0o640)
        self.assertIn("backend/daily_model.py", json.loads((backup / "new-files.json").read_bytes()))
        self.assertIn("backend/petshare.py", json.loads((backup / "new-files.json").read_bytes()))
        self.assertIn("backend/christmas.py", json.loads((backup / "new-files.json").read_bytes()))
        self.service.assert_called_once_with(["systemctl", "restart", "photowall-selection"],
                                             check=True, timeout=90)
        self.probe.assert_called_once_with(self.app)
        self.assertIn("DISPLAY_ACCEPTANCE_PENDING", self.logs.getvalue())
        self.assertIn("verify_daily_displays.py", self.logs.getvalue())
        deploy.install(self.bundle, self.app)
        self.assertEqual(self.gateway.read_bytes().count(deploy.REGISTRATION), 1)

    def test_pinned_workspace_migrates_once_and_retains_original_for_rollback(self):
        legacy = b'os.environ["ECHOO_QWEN_BASE_URL"]="https://old.example.invalid/v1"'
        digest = patch.object(deploy, "LEGACY_BASE_SHA256", hashlib.sha256(legacy).hexdigest())
        digest.start()
        self.addCleanup(digest.stop)
        old = b"import os, sys\n" + legacy + b"\n" + deploy.REGISTRATION
        self.gateway.write_bytes(old)
        backup = deploy.install(self.bundle, self.app)
        self.assertEqual((backup / "backend/selection_gateway.py").read_bytes(), old)
        first = self.gateway.read_bytes()
        self.assertNotIn(legacy, first)
        self.assertEqual(first.count(deploy.CONFIGURED_BASE), 1)
        deploy.install(self.bundle, self.app)
        self.assertEqual(first, self.gateway.read_bytes())

    def test_ids_alone_incomplete_old_or_unavailable_catalogs_do_not_pass(self):
        rows = self.catalog["templates"]
        for invalid in (None, {"templates": rows}, {"contract": deploy.CONTRACT},
                        {**self.catalog, "templates": [rows[0]]},
                        {**self.catalog, "templates": [rows[1], rows[1]]},
                        {**self.catalog, "templates": [{"id": r["id"]} for r in rows]}):
            with self.assertRaises(ValueError):
                deploy.check_catalog(invalid, self.expected)
        for field, value in (("qualified", False), ("qualified", 1), ("readiness", None),
                             ("readiness", "unavailable"), ("available", False),
                             ("packageVersion", "stale"), ("sha256", "0" * 64),
                             ("renderer", "other"), ("width", 1), ("contract", "old"), ("theme", "other")):
            for index in range(len(rows)):
                with self.subTest(field=field, value=value, index=index):
                    invalid = deepcopy(self.catalog)
                    invalid["templates"][index][field] = value
                    with self.assertRaises(ValueError):
                        deploy.check_catalog(invalid, self.expected)

    def test_source_version_is_checked_before_restart(self):
        for template in deploy.TEMPLATES:
            path = self.bundle / "assets/templates" / template / "template.json"
            original = path.read_bytes()
            path.write_text(json.dumps({**json.loads(original), "packageVersion": "wrong"}))
            self.refresh_manifest()
            reason = "wrong_source_zip" if template in deploy.native.NEW else "source_package_mismatch"
            if template == deploy.native.PET:
                reason = "wrong_petshare_descriptor"
            if template == deploy.native.CHRISTMAS:
                reason = "wrong_christmas_descriptor"
            if template in deploy.daily.TEMPLATES:
                reason = "wrong_daily_descriptor"
            if template in (deploy.go.ID, deploy.planet.ID):
                reason = f"unexpected_release_content:assets/templates/{template}/template.json"
            with self.assertRaisesRegex(ValueError, reason):
                deploy.install(self.bundle, self.app)
            path.write_bytes(original)
        self.service.assert_not_called()
        self.http.assert_not_called()
        self.assertEqual(self.gateway.read_text(), "import sys\n")

    def test_native_source_tampering_cannot_be_hidden_by_rebuilding_the_release_manifest(self):
        cases = (
            (deploy.planet.ID, "manifest.json", "unexpected_release_content"),
            (deploy.go.ID, "manifest.json", "unexpected_release_content"),
            *((template, "manifest.json", "wrong_daily_inventory") for template in deploy.daily.TEMPLATES),
            ("sticker_model_1", "交付清单.json", "wrong_sticker_inventory"),
            ("sticker_model_1", "交付校验.json", "wrong_handoff_manifest"),
            ("sticker_model_1", "assets/background.png", "handoff_file_mismatch"),
            ("sticker_model_1", "config.json", "handoff_file_mismatch"),
            ("colorwalk_model_2", "config.json", "handoff_file_mismatch"),
            ("colorwalk_model_2", "package-manifest.json", "wrong_handoff_manifest"),
            ("colorwalk_model_2", "runtime/photo-prompt.txt", "handoff_file_mismatch"),
            ("colorwalk_model_2", "runtime/test_colorwalk.py", "handoff_file_mismatch"),
            ("colorwalk_model_2", "runtime/test_protocol.py", "handoff_file_mismatch"),
            ("petshare_model_1", "src/pipeline.py", "petshare_file_mismatch"),
            ("petshare_model_1", "manifest.json", "wrong_petshare_manifest"),
            ("christmas_model_1", "运行材料/设计快照/layout.json", "asset_changed"),
            ("christmas_model_1", "运行材料/设计快照/foreground-sticker.png", "asset_changed"),
        )
        for template, name, error in cases:
            with self.subTest(template=template, file=name):
                path = self.bundle / "assets/templates" / template / "package" / name
                original = path.read_bytes()
                path.write_bytes(original + b" ")
                self.refresh_manifest()
                with self.assertRaisesRegex(ValueError, error):
                    deploy.install(self.bundle, self.app)
                path.write_bytes(original)
        self.service.assert_not_called()
        self.http.assert_not_called()

    def test_full_bundle_rejects_other_service_versions_with_rebuilt_checksums(self):
        for name, fixture in ((deploy.native.ROUTES, "routes-six.py.gz"),
                              (deploy.native.ROUTES, "routes-six-040.py.gz"),
                              (deploy.native.ROUTES, "routes-nine-033.py.gz"),
                              (deploy.native.NATIVE, "native-six.py.gz")):
            with self.subTest(fixture=fixture):
                path = self.bundle / name
                original = path.read_bytes()
                path.write_bytes(fixtures.frozen(fixture))
                self.refresh_manifest()
                with self.assertRaisesRegex(ValueError, "unexpected_combined_service"):
                    deploy.install(self.bundle, self.app)
                path.write_bytes(original)
        self.service.assert_not_called()
        self.http.assert_not_called()
        self.probe.assert_not_called()
        self.assertEqual(self.gateway.read_text(), "import sys\n")

    def test_color_grid_title_checked_in_bundle_and_catalog(self):
        row = next(r for r in self.catalog["templates"] if r["id"] == deploy.native.GRID)
        row["title"] = "wrong"
        with self.assertRaisesRegex(ValueError, "catalog_package_mismatch"):
            deploy.check_catalog(self.catalog, self.expected)
        path = self.bundle / fixtures.GRID
        path.write_text(json.dumps(dict(json.loads(path.read_bytes()), title="wrong")))
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "grid_source_mismatch"):
            deploy.install(self.bundle, self.app)
        self.service.assert_not_called()
        self.http.assert_not_called()

    def test_go_and_planet_require_exact_titles_and_app_asset_manifests(self):
        for template in (deploy.go.ID, deploy.planet.ID):
            for field in ("title", "assetManifestSHA256"):
                invalid = deepcopy(self.catalog)
                row = next(r for r in invalid["templates"] if r["id"] == template)
                row[field] = "changed"
                with self.assertRaisesRegex(ValueError, "catalog_package_mismatch"):
                    deploy.check_catalog(invalid, self.expected)
            (self.bundle / f"assets/templates/{template}/package/extra.txt").write_bytes(b"extra")
            self.refresh_manifest()
            with self.assertRaisesRegex(ValueError, "unexpected_release_files"):
                deploy.install(self.bundle, self.app)
            (self.bundle / f"assets/templates/{template}/package/extra.txt").unlink()
        self.service.assert_not_called()

    def test_full_release_rejects_pre_planet_album_even_with_rebuilt_checksums(self):
        (self.bundle / deploy.planet.ALBUM).write_bytes(fixtures.go_source(deploy.planet.ALBUM))
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "unexpected_release_content:backend/daily_album.py"):
            deploy.install(self.bundle, self.app)
        self.service.assert_not_called()
        self.http.assert_not_called()

    def test_full_release_does_not_remove_installed_scheduling_support(self):
        route = self.app / deploy.native.ROUTES
        route.write_bytes(b"# scheduled route")
        with patch.object(deploy.planet, "SCHEDULED_ROUTE", deploy.planet.digest(route.read_bytes())):
            with self.assertRaisesRegex(ValueError, "scheduled_host_requires_incremental_release"):
                deploy.install(self.bundle, self.app)
        self.assertEqual(route.read_bytes(), b"# scheduled route")
        self.service.assert_not_called()
        self.http.assert_not_called()

    def test_daily_three_require_exact_inventory_before_activation(self):
        visibility = self.bundle / deploy.daily.VISIBILITY
        original = visibility.read_bytes()
        visibility.write_bytes(original + b" ")
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "wrong_daily_visibility"):
            deploy.install(self.bundle, self.app)
        visibility.write_bytes(original)
        extra = self.bundle / "assets/templates/calendar_model_1/package/NotoSerifSC.ttf"
        extra.write_bytes(b"mobile only")
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "unexpected_release_files"):
            deploy.install(self.bundle, self.app)
        extra.unlink()
        for key in deploy.daily.TEMPLATES:
            catalog = deepcopy(self.catalog)
            row = next(r for r in catalog["templates"] if r["id"] == key)
            row["title"] = "unexpected"
            with self.assertRaisesRegex(ValueError, "catalog_package_mismatch"):
                deploy.check_catalog(catalog, self.expected)
        self.http.assert_not_called()
        self.service.assert_not_called()

    def test_native_packages_reject_incomplete_or_extra_files_before_install(self):
        path = self.bundle / "assets/templates/sticker_model_1/package"
        extra = path / "extra.txt"
        extra.write_text("unexpected")
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "unexpected_release_files"):
            deploy.install(self.bundle, self.app)
        extra.unlink()
        (path / "交付校验.json").unlink()
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "incomplete_native_package"):
            deploy.install(self.bundle, self.app)
        self.service.assert_not_called()
        self.http.assert_not_called()

    def test_missing_modules_tampered_assets_and_unrelated_targets_fail_closed(self):
        pet = self.bundle / "backend/petshare.py"
        original = pet.read_bytes()
        pet.unlink()
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "missing_daily_module"):
            deploy.install(self.bundle, self.app)
        pet.write_bytes(original)
        self.refresh_manifest()
        name = "backend/daily_model.py"
        path = self.bundle / name
        path.write_text("# changed\n")
        with self.assertRaisesRegex(ValueError, "bundle_hash_mismatch"):
            deploy.install(self.bundle, self.app)
        path.unlink()
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "missing_daily_module"):
            deploy.install(self.bundle, self.app)
        path.write_text("# restored\n")
        unrelated = self.bundle / "backend/server.py"
        unrelated.write_text("# unrelated\n")
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "invalid_bundle_path"):
            deploy.install(self.bundle, self.app)
        unrelated.unlink()
        asset = self.bundle / "assets/templates" / deploy.COLOR / "package/engine.py"
        asset.write_text("# wrong engine\n")
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "color_file_mismatch"):
            deploy.install(self.bundle, self.app)
        self.service.assert_not_called()
        self.http.assert_not_called()

    def test_broken_dependency_or_baseline_leaves_existing_files_alone(self):
        self.deps.side_effect = ImportError("missing renderer")
        with self.assertRaises(ImportError):
            deploy.install(self.bundle, self.app)
        self.deps.side_effect = None
        self.http.side_effect = OSError("not running")
        with self.assertRaises(OSError):
            deploy.install(self.bundle, self.app)
        self.assertEqual(self.old.read_bytes(), b"# previous release\n")
        self.service.assert_not_called()

    def assert_rolled_back(self):
        self.assertEqual(self.service.call_count, 2)
        self.assertEqual(self.gateway.read_text(), "import sys\n")
        self.assertEqual(self.old.read_text(), "# previous release\n")
        self.assertEqual(self.old.stat().st_mode & 0o777, 0o640)
        self.assertFalse((self.app / "backend/daily_model.py").exists())
        self.assertFalse((self.app / "backend/petshare.py").exists())
        self.assertFalse((self.app / "backend/christmas.py").exists())
        self.assertFalse(list((self.app / "assets").rglob("*.*")))
        self.assertEqual(self.http.call_args.args[0], deploy.SELECTION + "/healthz")
        self.assertNotIn("CATALOG_READY", self.logs.getvalue())

    def test_not_ready_rolls_back_files_and_rechecks_health(self):
        self.catalog["templates"][1]["readiness"] = "unavailable"
        with self.assertRaisesRegex(ValueError, "template_not_ready"):
            deploy.install(self.bundle, self.app)
        self.assert_rolled_back()

    def test_previous_five_template_catalog_rolls_back_incomplete_activation(self):
        christmas = deploy.native.christmas_release()
        self.catalog["templates"] = [r for r in self.catalog["templates"] if r["id"] != christmas.TEMPLATE]
        self.gateway.write_bytes(b"import sys\n" + deploy.REGISTRATION)
        original = {}
        for name in json.loads(self.manifest.read_bytes()):
            if name == christmas.NATIVE:
                data = b"# five templates\n"
            elif name in christmas.FILES:
                continue
            else:
                data = (self.bundle / name).read_bytes()
            file = self.app / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(data)
            original[file] = data
        with self.assertRaisesRegex(ValueError, "catalog_count"):
            deploy.install(self.bundle, self.app)
        for path, data in original.items():
            self.assertEqual(path.read_bytes(), data, str(path))
        for name in set(christmas.FILES) - {christmas.NATIVE}:
            self.assertFalse((self.app / name).exists(), name)
        self.assertEqual(self.service.call_count, 2)
        self.probe.assert_not_called()

    def test_christmas_excludes_desktop_files_and_requires_checked_title(self):
        christmas = deploy.native.christmas_release()
        desktop = self.bundle / christmas.PREFIX / "package/Start.command"
        desktop.write_bytes(b"no desktop code")
        self.refresh_manifest()
        with self.assertRaisesRegex(ValueError, "unexpected_release_files"):
            deploy.install(self.bundle, self.app)
        self.service.assert_not_called()
        self.http.assert_not_called()
        row = next(r for r in self.catalog["templates"] if r["id"] == christmas.TEMPLATE)
        row["title"] = "wrong"
        with self.assertRaisesRegex(ValueError, "catalog_package_mismatch"):
            deploy.check_catalog(self.catalog, self.expected)

    def test_model_access_denied_after_healthy_catalog_rolls_back(self):
        self.probe.side_effect = ValueError("template_model_call_failed")
        with self.assertRaisesRegex(ValueError, "template_model_call_failed"):
            deploy.install(self.bundle, self.app)
        self.probe.assert_called_once_with(self.app)
        self.assert_rolled_back()

    def test_failed_restart_restores_previous_release(self):
        self.service.side_effect = [subprocess.CalledProcessError(1, "systemctl"), None]
        with self.assertRaises(subprocess.CalledProcessError):
            deploy.install(self.bundle, self.app)
        self.assert_rolled_back()


class LiveCheckTests(unittest.TestCase):
    def test_list_access_is_not_enough_and_no_photos_are_read(self):
        compile(deploy.MODEL_PROBE, "template_check", "exec")
        response = subprocess.CompletedProcess([], 0, stdout=(
            "/etc/photowall-staging.env (ignore_errors=no) "
            "/etc/photowall-selection-model.env (ignore_errors=no)"))
        denied = subprocess.CompletedProcess([], 1, stdout="MODEL_PROBE_FAILED qwen_http_403")
        accepted = subprocess.CompletedProcess([], 0, stdout="MODEL_PROBE_OK\n")
        with patch.object(deploy.subprocess, "run", side_effect=[response, denied, response, accepted]) as run:
            with self.assertRaisesRegex(ValueError, "template_model_call_failed"):
                deploy.check_live_model(Path("/opt/photowall/app"))
            deploy.check_live_model(Path("/opt/photowall/app"))
            cmd = run.call_args.args[0]
            self.assertIn("User=photowall", cmd)
            self.assertIn("Image.new(", cmd[-1])
            self.assertNotIn("job.json", cmd[-1])
            self.assertNotIn("candidate_pool", cmd[-1])

    def test_unknown_configuration_stops_before_model_call(self):
        changed = subprocess.CompletedProcess([], 0, stdout="/etc/unknown.env (ignore_errors=no)")
        with patch.object(deploy.subprocess, "run", return_value=changed) as run:
            with self.assertRaisesRegex(ValueError, "unexpected_selection_environment"):
                deploy.check_live_model(Path("/opt/photowall/app"))
            self.assertEqual(run.call_count, 1)


if __name__ == "__main__":
    unittest.main()
