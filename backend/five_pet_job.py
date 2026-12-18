"""Template-two selection and review stages shared by the cloud task handler."""

import json
import secrets
from copy import deepcopy
from io import BytesIO
from pathlib import Path

from PIL import Image

from .five_pet_selector import solve

DESIGN = Path(__file__).resolve().parents[1] / "assets/templates/five_pet/layout.json"
TEMPLATE_VERSION = "0.3.0"
RENDERER_CAPABILITY = f"five-pet-{TEMPLATE_VERSION}"


class FivePetJob:
    """Use admitted original facts and review only the masks requested by the plan."""

    def __init__(self, facts):
        self.config = json.loads(DESIGN.read_text(encoding="utf-8"))
        if self.config["version"] != TEMPLATE_VERSION:
            raise ValueError("Unexpected Five Pet Collage layout version")
        self.facts = deepcopy(facts)
        self.seed = secrets.randbits(64)
        self.reviewed = set()

    def plan(self):
        return solve(self.config, self.facts, seed=self.seed)

    def next_photos(self):
        plan = self.plan()
        return [
            {"photo_id": assignment["photo_id"], "target_bbox": photo["target_bbox"]}
            for assignment in plan["assignments"].values()
            for photo in self.facts["photos"]
            if assignment["photo_id"] == photo["image_id"]
            and assignment["photo_id"] not in self.reviewed
        ]

    def accept_cutout(self, photo_id, png, review):
        if photo_id not in {photo["photo_id"] for photo in self.next_photos()}:
            raise ValueError("Cutout was not requested for the current plan")
        photo = next(
            photo for photo in self.facts["photos"] if photo["image_id"] == photo_id
        )
        if review not in ("pass", "fail", "unknown"):
            raise ValueError("Invalid cutout review")
        if review != "pass":
            photo["processing_status"] = "failed" if review == "fail" else "pending"
            return
        with Image.open(BytesIO(png)) as source:
            if (
                source.format != "PNG"
                or source.mode != "RGBA"
                or list(source.size) != photo["preview_size"]
            ):
                raise ValueError("Expected a source-aligned RGBA PNG")
            image = source.copy()
        alpha = image.getchannel("A")
        bounds = alpha.getbbox()
        if bounds is None or alpha.getextrema()[0] == 255:
            raise ValueError("Expected a visible foreground with transparency")
        self.reviewed.add(photo_id)
        photo["media"] = {
            "source_size": list(image.size),
            "alpha_bbox": list(bounds),
            "cutout": photo_id,
        }
        photo["processing_status"] = "passed"

    def finalized_plan(self):
        plan = self.plan()
        selected = {row["photo_id"] for row in plan["assignments"].values()}
        if (
            plan["state"] not in ("standard", "fallback", "background")
            or not selected <= self.reviewed
        ):
            raise ValueError("The native render plan is not ready")
        return plan
