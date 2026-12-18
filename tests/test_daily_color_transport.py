"""Offline ColorWalk transport checks, including resumes of pre-JPEG jobs."""

from hashlib import sha256
from io import BytesIO
import json
import unittest
from unittest.mock import patch

from PIL import Image, ImageOps

from backend import daily_template_routes as routes

if __package__:
    from . import test_daily_templates as fixtures
else:
    import test_daily_templates as fixtures


class ColorTransportTests(unittest.TestCase):
    start = fixtures.DailyTemplateTests.start
    advance = fixtures.DailyTemplateTests.advance

    def setUp(self):
        fixtures.DailyTemplateTests.setUp(self)
        model = patch.object(routes, "model_call", side_effect=AssertionError("unexpected model call"))
        self.model = model.start()
        self.addCleanup(model.stop)
        self.addCleanup(self.model.assert_not_called)

    def photo(self, size=(240, 320), mode="RGB", *, orientation=None, gps=False, **options):
        path = self.root / f"photo-{len(self.pool)}.jpg"
        image = Image.linear_gradient("L").resize(size)
        if mode == "RGB":
            image = ImageOps.colorize(image, "#10408b", "#329cfa")
        tags = Image.Exif()
        if orientation is not None:
            tags[274] = orientation
        if gps:
            tags[34853] = {1: "N", 3: "E"}
        if tags:
            options["exif"] = tags
        image.save(path, quality=91, **options)
        self.pool.append({"path": str(path), "sha256": sha256(path.read_bytes()).hexdigest(),
                          "quality": .8, "tags": []})
        return path

    def source(self, job, account="owner"):
        url = f"{routes.ROUTE}/{job['job_id']}/source/{job['next']['id']}"
        return self.client.get(url, headers={"X-Account-Token": account})

    def receipt(self, job, data, account="owner", status="pass"):
        url = f"{routes.ROUTE}/{job['job_id']}/result/{job['next']['id']}"
        evidence = dict(sha256=sha256(data).hexdigest(), status=status, faces=[], animals=[], attention=[])
        return self.client.post(url, headers={"X-Account-Token": account}, json=evidence)

    def test_start_and_receipts_chain_until_explicit_render(self):
        first = self.photo((1200, 1600)).read_bytes()
        second = self.photo((1600, 1200)).read_bytes()
        job = self.start()
        self.assertEqual(job["candidate_count"], 2)
        for index, data in enumerate((first, second)):
            self.assertEqual(job["completed_count"], index)
            self.assertEqual(job["next"]["photo_id"], sha256(data).hexdigest())
            self.assertEqual(job["next"]["action"], "color-evidence")
            response = self.source(job)
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response.headers["content-type"], "image/jpeg")
            self.assertEqual(response.headers["cache-control"], "no-store")
            self.assertEqual(response.content, data)
            accepted = self.receipt(job, data)
            self.assertEqual(accepted.status_code, 200)
            job = accepted.json()
            self.assertEqual(self.start(), job)
        self.assertEqual(job["completed_count"], 2)
        self.assertEqual(job["state"], "processing")
        self.assertNotIn("next", job)
        self.assertNotIn("wall", job)
        self.assertFalse(self.saved)
        final = self.advance(job)
        self.assertEqual(final["state"], "completed", final)
        self.assertIn(sha256(first).hexdigest(), final["wall"]["photoIDs"])

    def test_resumed_step_prefers_previous_png_and_binds_its_exact_bytes(self):
        source = self.photo()
        job = self.start()
        directory = self.root / "daily-template-jobs" / job["job_id"]
        photo_id = job["next"]["photo_id"]
        # Older server builds already sent this normalized PNG to the phone.
        cached = directory / (photo_id + ".png")
        with Image.open(source) as original:
            original.save(cached, compress_level=0)
        previous = cached.read_bytes()
        (directory / (photo_id + ".jpg")).write_bytes(source.read_bytes())
        self.assertEqual(self.advance(job), job)
        response = self.source(self.start())
        self.assertEqual(response.headers["content-type"], "image/png")
        self.assertEqual(response.content, previous)
        self.assertEqual(self.receipt(job, source.read_bytes()).status_code, 422)
        self.assertEqual(self.receipt(job, previous).status_code, 200)
        record, = json.loads((directory / "job.json").read_text())["records"]
        self.assertEqual(record["original_sha256"], photo_id)
        self.assertEqual(record["render_sha256"], sha256(previous).hexdigest())
        self.assertEqual(record["evidence"]["render_sha256"], record["render_sha256"])

    def test_unissued_photo_replacement_rejected_on_download_and_direct_receipt(self):
        photo = self.photo()
        original = photo.read_bytes()
        job = self.start()
        Image.new("RGB", (240, 320), "red").save(photo)
        for response in (self.source(job), self.receipt(job, photo.read_bytes()), self.receipt(job, original)):
            self.assertTrue(400 <= response.status_code < 500, response.status_code)
        self.assertEqual(self.start(), job)
        photo.write_bytes(original)
        self.assertEqual(self.source(job).content, original)

    def test_issued_bytes_pinned_across_source_change_and_resume(self):
        photo = self.photo()
        original = photo.read_bytes()
        job = self.start()
        self.assertEqual(self.source(job).content, original)
        Image.new("RGB", (240, 320), "red").save(photo)
        self.assertEqual(self.source(self.start()).content, original)
        self.assertEqual(self.receipt(job, photo.read_bytes()).status_code, 422)
        self.assertEqual(self.start(), job)
        self.assertEqual(self.receipt(job, original).status_code, 200)

    def test_upright_jpeg_removes_private_metadata_without_reencoding(self):
        from PIL import ImageCms
        profile = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        path = self.photo(orientation=1, gps=True, icc_profile=profile)
        # Include common private JPEG segments independently of Pillow's encoder version.
        private = [(0xE1, b"http://ns.adobe.com/xap/1.0/\0<xmp>private</xmp>"),
                   (0xED, b"Photoshop 3.0\0private-iptc"), (0xFE, b"private-comment")]
        segments = b"".join(bytes([255, tag]) + (len(data) + 2).to_bytes(2, "big") + data
                            for tag, data in private)
        adobe = b"\xff\xee\x00\x0eAdobe\x00\x64\x00\x00\x00\x00\x01"
        original = path.read_bytes()
        original = original[:2] + segments + adobe + original[2:]
        path.write_bytes(original)
        self.pool[0]["sha256"] = sha256(original).hexdigest()
        job = self.start()
        response = self.source(job)
        self.assertEqual(response.headers["content-type"], "image/jpeg")
        for _, value in private:
            self.assertNotIn(value, response.content)
        self.assertIn(adobe, response.content)
        with Image.open(path) as source, Image.open(BytesIO(response.content)) as decoded:
            self.assertIn(34853, source.getexif())
            self.assertFalse(decoded.getexif())
            self.assertEqual(decoded.info["icc_profile"], profile)
            self.assertEqual(decoded.info["jfif"], source.info["jfif"])
            self.assertEqual(decoded.tobytes(), source.tobytes())
        self.assertEqual(original[original.index(b"\xff\xda"):],
                         response.content[response.content.index(b"\xff\xda"):])
        self.assertEqual(self.receipt(job, original).status_code, 422)
        self.assertEqual(self.receipt(job, response.content).status_code, 200)

    def test_fallback_png_oriented_and_bound_to_transmitted_bytes(self):
        photos = [self.photo(orientation=6, gps=True), self.photo((1601, 240)), self.photo(mode="L")]
        job = self.start()
        for path in photos:
            with self.subTest(photo=path.name):
                response = self.source(job)
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.headers["content-type"], "image/png")
                with Image.open(path) as original, Image.open(BytesIO(response.content)) as decoded:
                    expected = ImageOps.exif_transpose(original).convert("RGB")
                    self.assertEqual((decoded.format, decoded.mode, decoded.size), ("PNG", "RGB", expected.size))
                    self.assertEqual(decoded.tobytes(), expected.tobytes())
                    self.assertNotIn(34853, decoded.getexif())
                self.assertEqual(self.receipt(job, path.read_bytes()).status_code, 422)
                accepted = self.receipt(job, response.content)
                self.assertEqual(accepted.status_code, 200)
                job = accepted.json()
        self.assertEqual(job["completed_count"], len(photos))

    def test_old_step_duplicate_conflict_and_account_isolation(self):
        data = self.photo().read_bytes()
        following = self.photo((320, 240)).read_bytes()
        first = self.start()
        self.assertEqual(self.source(first, "other").status_code, 404)
        self.assertEqual(self.receipt(first, data, "other").status_code, 404)
        self.assertEqual(self.source(first).content, data)
        second = self.receipt(first, data).json()
        self.assertEqual(second["completed_count"], 1)
        self.assertEqual(self.source(first).status_code, 409)
        self.assertEqual(self.receipt(first, data).json(), second)
        self.assertEqual(self.receipt(first, data, status="exclude").status_code, 409)
        self.assertEqual(self.receipt(first, data, "other").status_code, 404)
        self.assertEqual(self.source(second, "other").status_code, 404)
        self.assertEqual(self.receipt(second, data).status_code, 422)
        self.assertEqual(self.start(), second)
        self.assertEqual(self.source(second).content, following)
        final = self.receipt(second, following).json()
        self.assertEqual(final["completed_count"], 2)
        self.assertEqual(self.receipt(first, data).json(), final)
        self.assertNotIn("next", final)


if __name__ == "__main__":
    unittest.main()
