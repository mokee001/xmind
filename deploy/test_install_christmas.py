"""Offline tests. Service state lives only in a fresh temporary directory."""

import contextlib
import fcntl
import io
import json
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import install_christmas as release
else:
    import install_christmas as release


def put(root, name, content):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content if isinstance(content, bytes) else json.dumps(content).encode())
    return path


def descriptor(template, version, sha):
    return dict(id=template, title="圣诞限定" if template == release.TEMPLATE else template,
                packageVersion=version, theme="daily", category="christmas", sha256=sha,
                renderer="ios-christmas", canvas=[1800, 2400], contract=release.CONTRACT)


class ChristmasReleaseTests(unittest.TestCase):
    def setUp(self):
        cleanup = contextlib.ExitStack()
        self.addCleanup(cleanup.close)
        enter = cleanup.enter_context
        base = Path(enter(tempfile.TemporaryDirectory())).resolve()
        enter(contextlib.redirect_stdout(io.StringIO()))
        self.app = base / "service/app"
        self.source, self.bundle = base / "source", base / "christmas.tar.gz"
        self.jobs, self.pubs = base / "data/daily-template-jobs", self.app.parent / "state/publish-tasks"
        self.jobs.mkdir(parents=True)
        self.pubs.mkdir(parents=True)
        self.run = enter(patch.object(release.subprocess, "run"))
        self.run.return_value.stdout = b""
        self.get = enter(patch.object(release, "get", side_effect=self.local_service))
        enter(patch.object(release.time, "sleep"))
        self.original = b"# previous native service\n"
        self.route = b"# unchanged routes\n"
        functions = "\n".join(f"def {k}():\n    return None" for k in release.COLOR_FUNCTIONS).encode()
        enter(patch.multiple(release, DATA=self.jobs.parent, BASELINE=release.digest(self.original),
                             ROUTE_HASH=release.digest(self.route), COLOR_HASH=release.digest(functions)))
        put(self.app, release.NATIVE, self.original)
        put(self.app, release.ROUTES, self.route)
        self.previous = {key: descriptor(key, *value) for key, value in release.PREVIOUS.items()}
        for key, row in self.previous.items():
            put(self.app, f"assets/templates/{key}/template.json", row)
        self.info = descriptor(release.TEMPLATE, "1.0.0", release.SOURCE_HASH)
        put(self.source, release.DESCRIPTOR, self.info)
        put(self.source, release.ROUTES, self.route)
        put(self.source, release.NATIVE, functions + b"\nfrom . import christmas\n")
        put(self.source, release.MODULE, b'ID = "christmas_model_1"\n')
        for name in release.ASSETS:
            put(self.source, name, (Path(__file__).resolve().parents[1] / name).read_bytes())
        self.sha = release.pack(self.source, self.bundle)

    def local_service(self, path):
        if path == "/healthz":
            return {"status": "ok"}
        self.assertEqual(path, release.CATALOG)
        rows = list(self.previous.values())
        if (self.app / release.NATIVE).read_bytes() != self.original:
            rows.append(self.info)
        return dict(contract=release.CONTRACT, templates=[
            dict(row, available=True, qualified=True, readiness="ready", width=1800, height=2400) for row in rows])

    def restarts(self):
        return [c.args[0] for c in self.run.call_args_list if c.args[0][0] == "systemctl"]

    def assert_original(self):
        self.assertEqual((self.app / release.NATIVE).read_bytes(), self.original)
        self.assertEqual((self.app / release.ROUTES).read_bytes(), self.route)
        for name in release.FILES:
            if name != release.NATIVE:
                self.assertFalse((self.app / name).exists(), name)

    def test_exact_files_deterministic_archive_and_tampered_extract(self):
        put(self.source, "assets/templates/colorwalk_model_2/template.json", b"0.4.0")
        self.assertEqual(release.pack(self.source, self.bundle.with_suffix(".other")), self.sha)
        files, info = release.read_bundle(self.bundle)
        self.assertEqual(info, self.info)
        self.assertEqual(set(files), {release.MODULE, release.NATIVE, release.DESCRIPTOR, *release.ASSETS})
        unpacked = self.source.parent / "unpacked"
        with tarfile.open(self.bundle, "r:gz") as archive:
            self.assertEqual(set(archive.getnames()), {*files, release.SCRIPT, release.INDEX})
            for item in archive:
                put(unpacked, item.name, archive.extractfile(item).read())
        self.assertEqual(release.read_bundle(unpacked), (files, info))
        put(unpacked, release.MODULE, b"# corrupted")
        with self.assertRaisesRegex(ValueError, "bundle_hash_mismatch"):
            release.install(unpacked, self.app)
        self.assert_original()

    def test_reject_unrelated_color_change_and_wrong_material(self):
        files, _ = release.read_bundle(self.bundle)
        for name, content, error in (
            (release.NATIVE, files[release.NATIVE] + b'# 0.4.0', "unexpected_color_change"),
            (release.NATIVE, files[release.NATIVE].replace(b"None", b"False"), "unexpected_color_change"),
            (release.DESCRIPTOR, json.dumps(dict(self.info, packageVersion="1.0.1")).encode(), "wrong_christmas"),
            (next(iter(release.ASSETS)), b"invalid", "asset_changed"),
        ):
            with self.subTest(error=error), self.assertRaisesRegex(ValueError, error):
                release.validate({**files, name: content})
        put(self.source, release.ROUTES, b"wrong")
        with self.assertRaisesRegex(ValueError, "unexpected_local_route"):
            release.pack(self.source, self.bundle.with_suffix(".bad"))

    def test_preflight_install_repeat_and_rollback(self):
        release.preflight(self.bundle, self.app)
        self.assert_original()
        self.assertFalse((self.app.parent / "releases").exists())
        backup = release.install(self.bundle, self.app)
        self.assertEqual((backup / "daily_native.py").read_bytes(), self.original)
        for name in release.FILES:
            self.assertEqual((self.app / name).read_bytes(), (self.source / name).read_bytes())
        self.assertIsNone(release.install(self.bundle, self.app))
        self.assertEqual(len(self.restarts()), 1)
        release.rollback(backup, self.app)
        self.assert_original()
        self.assertEqual(self.restarts(), [["systemctl", "restart", "photowall-selection"]] * 2)

    def test_server_drift_or_unavailable_old_template_blocks_update(self):
        captcha = "assets/templates/colorwalk_model_2/template.json"
        for name, data, reason in (
            (release.NATIVE, b"# parallel change", "native_baseline_mismatch"),
            (release.ROUTES, b"# other routes", "route_baseline_mismatch"),
            (captcha, dict(self.previous["colorwalk_model_2"], packageVersion="0.4.0"), "previous_template_changed"),
        ):
            old = (self.app / name).read_bytes()
            put(self.app, name, data)
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, reason):
                release.install(self.bundle, self.app)
            put(self.app, name, old)
        bad = self.local_service(release.CATALOG)
        bad["templates"][0]["available"] = False
        self.get.side_effect = [{"status": "ok"}, bad]
        with self.assertRaisesRegex(ValueError, "template_not_ready"):
            release.install(self.bundle, self.app)
        self.assertFalse((self.app.parent / "releases").exists())
        self.assert_original()

    def test_busy_job_publication_or_five_pet_blocks_switch(self):
        with put(self.jobs, "one/job.lock", b"").open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaisesRegex(ValueError, "locked"):
                release.check_idle(self.app)
        put(self.jobs, "one/job.json", dict(state="render"))
        with self.assertRaisesRegex(ValueError, "pending_selection_job"):
            release.install(self.bundle, self.app)
        put(self.jobs, "one/job.json", dict(state="completed"))
        active = dict(binding_id="test", id="drop")
        put(self.pubs, "one/active.json", active)
        receipt = "one/" + release.digest(b"test|drop") + ".json"
        put(self.pubs, receipt, dict(active, state="processing"))
        with self.assertRaisesRegex(ValueError, "pending_publication"):
            release.check_idle(self.app)
        put(self.pubs, receipt, dict(active, state="accepted"))
        self.run.return_value.stdout = b"POST /api/selection/five-pet"
        with self.assertRaisesRegex(ValueError, "recent_five_pet"):
            release.check_idle(self.app)
        self.assertFalse((self.app.parent / "releases").exists())
        self.assert_original()

    def test_new_work_while_staging_removes_partial_install(self):
        with patch.object(release, "check_idle", side_effect=[None, ValueError("busy")]):
            with self.assertRaisesRegex(ValueError, "busy"):
                release.install(self.bundle, self.app)
        self.assertEqual(self.restarts(), [])
        self.assert_original()

    def test_restart_with_missing_new_template_rolls_back(self):
        initial = self.local_service(release.CATALOG)
        self.get.side_effect = lambda path: initial if path == release.CATALOG else {"status": "ok"}
        with self.assertRaisesRegex(ValueError, "wrong_template_count"):
            release.install(self.bundle, self.app)
        self.assertEqual(len(self.restarts()), 2)
        self.assert_original()

    def test_rollback_will_not_overwrite_later_edits(self):
        backup = release.install(self.bundle, self.app)
        put(self.app, release.MODULE, b"# changed after install")
        with self.assertRaisesRegex(ValueError, "changed_since_release"):
            release.rollback(backup, self.app)
        self.assertEqual((self.app / release.NATIVE).read_bytes(), (self.source / release.NATIVE).read_bytes())
        self.assertEqual(len(self.restarts()), 1)


if __name__ == "__main__":
    unittest.main()
