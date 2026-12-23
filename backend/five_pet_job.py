"""Template-two selection and review stages shared by the cloud task handler."""

import json
import secrets
from copy import deepcopy
from io import BytesIO
from itertools import groupby
from math import ceil
from pathlib import Path

from PIL import Image

from .five_pet_selector import EDGES, solve

DESIGN = Path(__file__).resolve().parents[1] / "assets/templates/five_pet/layout.json"
TEMPLATE_VERSION = "0.3.0"
RENDERER_CAPABILITY = f"five-pet-{TEMPLATE_VERSION}"


def mask_cut_edges(alpha):
    """Measure continuous foreground at the four ORIGINAL photo boundaries.

    Use the untrimmed Vision alpha channel, not the fitted subject rectangle.
    Tolerate a soft border pixel, but require solid support immediately behind
    it so that a hair, a thin rim or scattered foreground noise isn't a cut.
    """
    core = alpha.point(lambda a: 255 if a >= 128 else 0).getbbox()
    if core is None:
        return ()
    w, h = alpha.size
    x0, y0, x1, y1 = core
    # At least six adjacent pixels and 5% of the subject's span on this axis.
    # Only read the first three scanlines, directed from the edge inward.
    def cut(span, outer, inner, support):
        minimum = max(6, ceil(span * 0.05))
        solid = (a >= 64 and b >= 128 and c >= 128
                 for a, b, c in zip(outer, inner, support))
        return any(value and sum(1 for _ in run) >= minimum
                   for value, run in groupby(solid))

    def row(y):
        return alpha.crop((0, y, w, y + 1)).tobytes()

    def column(x):
        return alpha.crop((x, 0, x + 1, h)).tobytes()

    hits = {
        "top": h >= 3 and cut(x1 - x0, row(0), row(1), row(2)),
        "right": w >= 3 and cut(y1 - y0, column(w - 1), column(w - 2), column(w - 3)),
        "bottom": h >= 3 and cut(x1 - x0, row(h - 1), row(h - 2), row(h - 3)),
        "left": w >= 3 and cut(y1 - y0, column(0), column(1), column(2)),
    }
    return tuple(edge for edge in EDGES if hits[edge])


class FivePetJob:
    """Use admitted original facts and review only the masks requested by the plan."""

    def __init__(self, facts):
        self.config = json.loads(DESIGN.read_text(encoding="utf-8"))
        if self.config["version"] != TEMPLATE_VERSION:
            raise ValueError("Unexpected Five Pet Collage layout version")
        self.facts = deepcopy(facts)
        self.seed = secrets.randbits(64)
        self.reviewed = set()
        self._plan = None

    def plan(self):
        # The bounded joint solver can examine up to 95,040 permutations.
        if self._plan is None:
            self._plan = solve(self.config, self.facts, seed=self.seed)
        return deepcopy(self._plan)

    def retained_facts(self):
        """Only a fully reviewed layout can seed the next joint comparison."""
        plan = self.plan()
        ids = {a["photo_id"] for a in plan["assignments"].values()}
        if not ids <= self.reviewed or len(ids) >= 5:
            raise ValueError("Invalid continuation")
        return {
            "photos": [p for p in self.facts["photos"] if p["image_id"] in ids],
            "identity_pairs": [pair for pair in self.facts.get("identity_pairs", [])
                               if pair["a"] in ids and pair["b"] in ids],
        }

    def extend(self, new_facts):
        # Preserve reviewed evidence, never force a placement or infer identity
        # between photos which have not been compared.
        carry = self.retained_facts()
        job = FivePetJob(dict(upstream_state="ok", allow_confirmed_subset=True,
                              photos=carry["photos"] + new_facts["photos"],
                              identity_pairs=carry["identity_pairs"] + new_facts["identity_pairs"]))
        job.reviewed = {p["image_id"] for p in carry["photos"]}
        job.seed = self.seed
        return job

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
        self._plan = None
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
        # The model's original cuts remain binding even if Vision removed the
        # affected area. Let the existing solver decide which slots still fit.
        cuts = mask_cut_edges(alpha)
        for edge in cuts:
            photo["cut_edges"][edge] = True
        self.reviewed.add(photo_id)
        photo["media"] = {
            "source_size": list(image.size),
            "alpha_bbox": list(bounds),
            "cutout": photo_id,
        }
        photo["processing_status"] = "passed"
        return cuts

    def finalized_plan(self):
        plan = self.plan()
        selected = {row["photo_id"] for row in plan["assignments"].values()}
        if (
            plan["state"] not in ("standard", "fallback")
            or not selected
            or not selected <= self.reviewed
        ):
            raise ValueError("The native render plan is not ready")
        return plan
