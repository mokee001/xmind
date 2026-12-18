"""Transparency exclusion, identity binding and failure semantics; no Vision calls.

All image inputs are synthetic and all native invocations are replaced in tests.
Run with: python3 -m unittest test_transparency -v
"""
from __future__ import annotations

import contextlib
import copy
import hashlib
import io
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

from PIL import Image

import run as application


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def envelope(items):
    return {"status": "complete", "items": items, "task_calls": {},
            "model": "synthetic fixture; no native invocation", "paid_model_calls": 0,
            "network_requests": 0}


def transparent_item(source):
    return {"image_id": source["image_id"], "status": "excluded_transparent",
            "error_category": "transparent_image", "source_path": source["source_path"],
            "source_sha256": source["source_sha256"],
            "original_sha256": source["source_sha256"],
            "render_path": None, "render_sha256": None, "evidence": None,
            "ocr": None, "task_calls": {}, "task_revisions": {},
            "transparency": {"has_alpha": True, "has_transparent_pixels": True,
                             "scan_precision": "synthetic_float32_fixture",
                             "min_alpha": 0.0, "source_bits_per_component": 8,
                             "scanned_pixels": 576, "total_pixels": 576}}


class TransparencyTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="echoo-alpha-unit-")
        self.root = Path(self.temporary.name)

    def tearDown(self):
        self.temporary.cleanup()

    def source(self, name="source.png", mode="RGB"):
        image = Image.new("RGB", (80, 64))
        image.putdata([((x * 5 + y) % 240, (y * 7 + x) % 230,
                        80 + (x + y) % 170)
                       for y in range(64) for x in range(80)])
        if mode == "RGBA":
            image = image.convert("RGBA")  # Every used alpha is 255.
        path = self.root / name
        image.save(path)
        return {"image_id": "photo_0001", "source_dataset_id": name,
                "source_path": str(path), "source_sha256": digest(path),
                "relative_path": name}

    def good_item(self, source):
        render = self.root / (Path(source["source_path"]).stem + "-normalized.png")
        with Image.open(source["source_path"]) as image:
            image.convert("RGB").save(render)
        return {"image_id": source["image_id"], "status": "ok",
                "source_path": source["source_path"],
                "source_sha256": source["source_sha256"],
                "original_sha256": source["source_sha256"],
                "render_path": str(render), "render_sha256": digest(render),
                "evidence": {"status": "known"},
                "ocr": {"status": "clear", "risk_codes": []}, "labels": [],
                "task_calls": {}, "task_revisions": {}}

    def test_transparent_exclusion_precedes_pixel_and_render_reads(self):
        source = {"image_id": "photo_0001", "source_dataset_id": "unread",
                  "source_path": "/must-not-open/hidden-rgb.png",
                  "source_sha256": "a" * 64}
        item = transparent_item(source)
        with mock.patch.object(application.Image, "open", side_effect=AssertionError("pixel read")), \
                mock.patch.object(application, "sha", side_effect=AssertionError("render read")):
            accepted, excluded, pending = application.adapt_records(envelope([item]), [source])
        self.assertEqual(accepted, [])
        self.assertEqual(pending, [])
        self.assertEqual(len(excluded), 1)
        self.assertEqual(excluded[0]["image_id"], source["image_id"])
        self.assertIn("transparent", excluded[0]["reason"])

    def test_transparent_wrong_original_or_source_sha_is_not_excluded_as_valid(self):
        source = self.source()
        for field in ("source_sha256", "original_sha256"):
            with self.subTest(field=field):
                item = transparent_item(source)
                item[field] = "0" * 64
                with self.assertRaisesRegex(RuntimeError, "transparency_exclusion_invalid|binding|sha|identity"):
                    application.adapt_records(envelope([item]), [source])

    def test_transparent_status_cannot_hide_inconsistent_native_metadata(self):
        source = self.source()
        corruptions = ({"error_category": "another_error"},
                       {"transparency": {"has_transparent_pixels": False}},
                       {"task_calls": {"VNClassifyImageRequest": 1}},
                       {"render_path": "/must-not-open/normalized.png"},
                       {"render_sha256": "c" * 64},
                       {"evidence": {"status": "known"}})
        for changes in corruptions:
            with self.subTest(changes=changes):
                item = transparent_item(source)
                item.update(changes)
                with self.assertRaisesRegex(RuntimeError, "transparency_exclusion_invalid"):
                    application.adapt_records(envelope([item]), [source])

    def test_opaque_rgb_png_jpeg_and_rgba_are_retained(self):
        for filename, mode in (("rgb.png", "RGB"), ("rgb.jpg", "RGB"),
                               ("opaque-rgba.png", "RGBA")):
            with self.subTest(filename=filename):
                source = self.source(filename, mode)
                item = self.good_item(source)
                accepted, excluded, pending = application.adapt_records(envelope([item]), [source])
                self.assertEqual(len(accepted), 1)
                self.assertEqual(accepted[0]["original_sha256"], source["source_sha256"])
                self.assertEqual(excluded, [])
                self.assertEqual(pending, [])

    def test_opaque_normalization_and_source_binding_remain_strict(self):
        source = self.source()
        good = self.good_item(source)
        for field in ("render_sha256", "original_sha256"):
            with self.subTest(field=field):
                item = copy.deepcopy(good)
                item[field] = "0" * 64
                with self.assertRaisesRegex(RuntimeError, "binding"):
                    application.adapt_records(envelope([item]), [source])
        # A valid file hash is insufficient when the decoded content is wrong.
        bad = copy.deepcopy(good)
        Image.new("RGB", (80, 64), "white").save(bad["render_path"])
        bad["render_sha256"] = digest(bad["render_path"])
        with self.assertRaisesRegex(RuntimeError, "normalization_content_mismatch"):
            application.adapt_records(envelope([bad]), [source])

    def test_unknown_evidence_is_pending_and_unknown_status_is_failure(self):
        source = self.source()
        item = self.good_item(source)
        item["evidence"]["status"] = "unknown"
        accepted, excluded, pending = application.adapt_records(envelope([item]), [source])
        self.assertEqual((accepted, excluded), ([], []))
        self.assertEqual(len(pending), 1)
        item["status"] = "unexpected_status"
        with self.assertRaisesRegex(RuntimeError, "native_item_failed"):
            application.adapt_records(envelope([item]), [source])
        with self.assertRaisesRegex(RuntimeError, "native_report_not_successful"):
            application.adapt_records({"status": "failed", "items": [item]}, [source])

    def test_mixed_transparent_and_opaque_keeps_only_opaque(self):
        opaque = self.source()
        excluded_source = {"image_id": "photo_0002", "source_dataset_id": "hidden",
                           "source_path": "/must-not-open/hidden.png", "source_sha256": "b" * 64}
        items = [transparent_item(excluded_source), self.good_item(opaque)]
        accepted, excluded, pending = application.adapt_records(envelope(items), [opaque, excluded_source])
        self.assertEqual([row["image_id"] for row in accepted], [opaque["image_id"]])
        self.assertEqual([row["image_id"] for row in excluded], [excluded_source["image_id"]])
        self.assertEqual(pending, [])

    def execute_with(self, native_callback, include_invalid=False):
        library = self.root / "library"
        library.mkdir()
        # This synthetic transparent original is inventoried, then the fake native
        # response below supplies explicit exclusion. No actual Vision is invoked.
        Image.new("RGBA", (24, 24), (250, 0, 0, 0)).save(library / "hidden.png")
        if include_invalid:
            (library / "broken.jpg").write_bytes(b"synthetic undecodable image")
        run_dir = self.root / "results" / "run-unit"
        run_dir.mkdir(parents=True)
        args = SimpleNamespace(library=str(library), color="blue")
        with mock.patch.object(application, "run_native", side_effect=native_callback), \
                mock.patch.object(application.platform, "system", return_value="Darwin"), \
                mock.patch.object(application.platform, "mac_ver", return_value=("13.0", (), "")), \
                contextlib.redirect_stdout(io.StringIO()):
            code = application.execute(args, run_dir)
        return code, run_dir, json.loads((run_dir / "run-record.json").read_text())

    def test_all_transparent_is_real_zero_composition_not_invalid_resource(self):
        def fake_native(manifest_path, output_path, work):
            sources = json.loads(Path(manifest_path).read_text())["items"]
            report = envelope([transparent_item(source) for source in sources])
            application.write_json(output_path, report)
            return report

        code, directory, record = self.execute_with(fake_native)
        self.assertEqual(code, 0)
        self.assertEqual(record["status"], "succeeded")
        self.assertEqual(record["native"]["task_calls"], {})
        self.assertEqual(record["admission"]["accepted_count"], 0)
        self.assertEqual(len(record["admission"]["excluded"]), 1)
        self.assertEqual(record["admission"]["pending"], [])
        self.assertEqual(record["engine"]["selected"], [])
        self.assertEqual(record["engine"]["status"], "no_photos")
        self.assertIsNone(record["engine"]["representative_hex"])
        self.assertIsNone(record["pantone"])
        self.assertTrue((directory / "poster.png").is_file())
        self.assertFalse((directory / "work/normalized").exists())

    def test_transparent_plus_confirmed_invalid_may_be_zero_with_distinct_reasons(self):
        def fake_native(manifest_path, output_path, work):
            sources = json.loads(Path(manifest_path).read_text())["items"]
            items = []
            for source in sources:
                item = transparent_item(source)
                if Path(source["source_path"]).name == "broken.jpg":
                    item.update(status="invalid_resource", error_category="confirmed_image_decode_invalid")
                    item.pop("transparency")
                items.append(item)
            report = envelope(items)
            application.write_json(output_path, report)
            return report

        code, directory, record = self.execute_with(fake_native, include_invalid=True)
        self.assertEqual(code, 0)
        self.assertEqual(record["status"], "succeeded")
        self.assertEqual(record["admission"]["accepted_count"], 0)
        reasons = [row["reason"] for row in record["admission"]["excluded"]]
        self.assertEqual(len(reasons), 2)
        self.assertTrue(any("transparent" in reason for reason in reasons))
        self.assertIn("confirmed_unreadable_resource", reasons)
        self.assertIsNone(record["engine"]["representative_hex"])

    def test_all_confirmed_invalid_retains_resource_error(self):
        def fake_native(manifest_path, output_path, work):
            sources = json.loads(Path(manifest_path).read_text())["items"]
            items = [{**transparent_item(source), "status": "invalid_resource",
                      "error_category": "confirmed_image_decode_invalid"} for source in sources]
            report = envelope(items)
            application.write_json(output_path, report)
            return report

        with contextlib.redirect_stderr(io.StringIO()):
            code, directory, record = self.execute_with(fake_native)
        self.assertNotEqual(code, 0)
        self.assertEqual(record["status"], "failed")
        self.assertIn("all_source_resources_invalid", record["error"]["category"])
        self.assertFalse((directory / "poster.png").exists())

    def test_real_native_failure_is_not_swallowed_as_zero(self):
        def fail_native(*args):
            raise RuntimeError("apple_vision_request_failed_fixture")

        with contextlib.redirect_stderr(io.StringIO()):
            code, directory, record = self.execute_with(fail_native)
        self.assertNotEqual(code, 0)
        self.assertEqual(record["status"], "failed")
        self.assertIn("apple_vision_request_failed_fixture", record["error"]["category"])
        self.assertFalse((directory / "poster.png").exists())
        self.assertNotIn("engine", record)


if __name__ == "__main__":
    unittest.main()
