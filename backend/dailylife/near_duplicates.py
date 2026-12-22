"""Local whole-image near-duplicate evidence; no identity, pixels from files or API.

Initial engineering thresholds, not a general image-authenticity guarantee.
Connected components deliberately over-group transitive matches: no representative
is chosen, no original/owner fact is deleted or transferred. Non-match means only
that this detector did not confirm similarity, never that images are unique.
"""
import argparse
import copy
import json
import math
from pathlib import Path
import re
import sys

RAW_SCHEMA = "echoo-visual-similarity-signatures-v1"
SCHEMA = "echoo-visual-similarity-groups-v1"
METHOD = "imageio-whole-image-phash63-dhash64-gray64-v1"
SHA = re.compile(r"^[0-9a-f]{64}$")
POLICY = {
    "version":"initial-engineering-thresholds-v1",
    "phash63_max_distance":12, "dhash64_max_distance":12,
    "aspect_ratio_ratio_max":1.20,
    "global_ssim_min":0.84, "luma_pearson_min":0.84, "luma_mae_max":0.12,
    "texture_std_min":0.08, "edge_energy_min":0.012,
    "block_size":8, "block_std_min":0.025, "block_ssim_min":0.55,
    "informative_blocks_min":12, "matched_block_fraction_min":0.50,
    "mean_informative_ssim_min":0.48, "matched_quadrants_min":3,
    "matched_blocks_per_quadrant_min":2,
    "non_match_means_unique":False, "is_identity_matching":False,
    "large_crop_rotation_or_exposure_invariance_validated":False,
    "thresholds_are_initial_engineering_values_not_universal_validation":True,
    "exact_pixel_alias_basis":"equal_sha256_of_successfully_rendered_srgb_rgb64_whole_image",
    "exact_pixel_alias_requires_texture":False,
}


class SimilarityError(Exception):
    pass


def need(condition, code):
    if not condition:
        raise SimilarityError(code)


def _integer(value, low, high):
    return type(value) is int and low <= value <= high


def _sources(expected):
    need(type(expected) is list, "near_duplicates_expected_sources_invalid")
    result, shas = {}, set()
    for source in expected:
        need(type(source) is dict and isinstance(source.get("id"), str) and source["id"]
             and isinstance(source.get("path"), str) and source["path"]
             and isinstance(source.get("sha256"), str) and SHA.fullmatch(source["sha256"]),
             "near_duplicates_expected_source_invalid")
        need(source["id"] not in result and source["sha256"] not in shas,
             "near_duplicates_duplicate_expected_source")
        result[source["id"]] = source
        shas.add(source["sha256"])
    return result


def validate_signatures(raw, expected_sources):
    expected = _sources(expected_sources)
    need(type(raw) is dict and raw.get("schema") == RAW_SCHEMA and type(raw.get("photos")) is list,
         "near_duplicates_raw_schema_invalid")
    # Empty input can bypass compilation and photo reads. This exact shortcut
    # cannot conceal an explicit error status or malformed nonempty document.
    if not expected and raw == {"schema":RAW_SCHEMA, "photos":[]}:
        return []
    need(raw.get("status") == "complete" and raw.get("method") == METHOD,
         "near_duplicates_signature_analysis_incomplete")
    need(_integer(raw.get("source_count"), 0, 10000) and raw["source_count"] == len(expected)
         and _integer(raw.get("failed_count"), 0, 0) and len(raw["photos"]) == len(expected),
         "near_duplicates_signature_source_count_mismatch")
    need(raw.get("model_api_calls") == 0 and type(raw.get("model_api_calls")) is int
         and raw.get("vision_requests") == 0 and type(raw.get("vision_requests")) is int
         and raw.get("identity_features") is False, "near_duplicates_method_provenance_invalid")
    found = set()
    result = []
    for row in raw["photos"]:
        need(type(row) is dict and isinstance(row.get("id"), str) and row["id"] in expected,
             "near_duplicates_unexpected_source")
        need(row["id"] not in found, "near_duplicates_duplicate_signature_source")
        found.add(row["id"])
        source = expected[row["id"]]
        need(row.get("sha256") == source["sha256"] and row.get("source_sha256") == source["sha256"]
             and row.get("path") == source["path"], "near_duplicates_source_identity_mismatch")
        need(row.get("status") == "complete" and "error_code" not in row,
             "near_duplicates_source_analysis_incomplete")
        for field in ("raw_width", "raw_height", "oriented_width", "oriented_height"):
            need(_integer(row.get(field), 1, 100000), "near_duplicates_dimensions_invalid")
        orientation = row.get("exif_orientation")
        need(_integer(orientation, 1, 8), "near_duplicates_orientation_invalid")
        width, height = row["raw_width"], row["raw_height"]
        if orientation >= 5:
            width, height = height, width
        need((row["oriented_width"], row["oriented_height"]) == (width, height),
             "near_duplicates_oriented_dimensions_mismatch")
        pw, ph = row.get("preview_width"), row.get("preview_height")
        need(_integer(pw, 1, 512) and _integer(ph, 1, 512)
             and max(pw, ph) == min(512, max(width, height))
             and abs(pw / ph - width / height) <= max(2 / ph, 2 * width / (height * ph)),
             "near_duplicates_preview_dimensions_invalid")
        signature = row.get("signature")
        need(type(signature) is dict and set(signature) == {"phash63", "dhash64", "gray64", "rgb64_sha256"},
             "near_duplicates_signature_invalid")
        need(type(signature["rgb64_sha256"]) is str and SHA.fullmatch(signature["rgb64_sha256"]),
             "near_duplicates_rgb_digest_invalid")
        for field, length in (("phash63", 63), ("dhash64", 64)):
            value = signature[field]
            need(type(value) is str and len(value) == length and set(value) <= {"0", "1"},
                 "near_duplicates_hash_bits_invalid")
        gray = signature["gray64"]
        need(type(gray) is list and len(gray) == 4096 and all(_integer(v, 0, 255) for v in gray),
             "near_duplicates_gray_grid_invalid")
        result.append(copy.deepcopy(row))
    need(found == set(expected), "near_duplicates_signature_source_set_mismatch")
    return sorted(result, key=lambda row:row["sha256"])


def _moments(values):
    mean = math.fsum(values) / len(values)
    variance = math.fsum((value - mean) ** 2 for value in values) / len(values)
    return mean, variance


def _structure(a, b):
    ma, va = _moments(a)
    mb, vb = _moments(b)
    covariance = math.fsum((x - ma) * (y - mb) for x, y in zip(a, b)) / len(a)
    ssim = ((2 * ma * mb + 0.0001) * (2 * covariance + 0.0009)
            / ((ma * ma + mb * mb + 0.0001) * (va + vb + 0.0009)))
    pearson = covariance / math.sqrt(va * vb) if min(va, vb) > 1e-18 else None
    return ma, mb, va, vb, ssim, pearson


def _edge(values):
    horizontal = sum(abs(values[y * 64 + x] - values[y * 64 + x + 1]) for y in range(64) for x in range(63))
    vertical = sum(abs(values[y * 64 + x] - values[(y + 1) * 64 + x]) for y in range(63) for x in range(64))
    return (horizontal + vertical) / (64 * 63 * 2)


def pair_metrics(left, right):
    """Metrics of already validated, whole-image signatures. Does not open files."""
    sa, sb = left["signature"], right["signature"]
    a, b = [x / 255 for x in sa["gray64"]], [x / 255 for x in sb["gray64"]]
    _, _, va, vb, ssim, pearson = _structure(a, b)
    informative, matched, similarities = 0, 0, []
    quadrants = [0, 0, 0, 0]
    for by in range(8):
        for bx in range(8):
            aa = [a[y * 64 + x] for y in range(by * 8, by * 8 + 8) for x in range(bx * 8, bx * 8 + 8)]
            bb = [b[y * 64 + x] for y in range(by * 8, by * 8 + 8) for x in range(bx * 8, bx * 8 + 8)]
            _, _, av, bv, local, _ = _structure(aa, bb)
            if min(av, bv) < POLICY["block_std_min"] ** 2:
                continue
            informative += 1
            similarities.append(local)
            if local >= POLICY["block_ssim_min"]:
                matched += 1
                quadrants[(by // 4) * 2 + bx // 4] += 1
    ar = left["oriented_width"] / left["oriented_height"]
    br = right["oriented_width"] / right["oriented_height"]
    return {
        "left_sha256":left["sha256"], "right_sha256":right["sha256"],
        "phash63_distance":sum(x != y for x, y in zip(sa["phash63"], sb["phash63"])),
        "dhash64_distance":sum(x != y for x, y in zip(sa["dhash64"], sb["dhash64"])),
        "aspect_ratio_ratio":max(ar, br) / min(ar, br),
        "global_ssim":ssim, "luma_pearson":pearson,
        "luma_mae":sum(abs(x - y) for x, y in zip(a, b)) / 4096,
        "luma_rmse":math.sqrt(sum((x - y) ** 2 for x, y in zip(a, b)) / 4096),
        "texture_std_min":math.sqrt(min(va, vb)), "edge_energy_min":min(_edge(a), _edge(b)),
        "informative_blocks":informative, "matched_blocks":matched,
        "matched_block_fraction":matched / informative if informative else 0,
        "mean_informative_ssim":sum(similarities) / informative if informative else None,
        "matched_quadrants":sum(v >= POLICY["matched_blocks_per_quadrant_min"] for v in quadrants),
        "exact_rgb64_alias":sa["rgb64_sha256"] == sb["rgb64_sha256"],
    }


def is_match(metrics):
    p = POLICY
    return (metrics["exact_rgb64_alias"] or (metrics["phash63_distance"] <= p["phash63_max_distance"]
            and metrics["dhash64_distance"] <= p["dhash64_max_distance"]
            and metrics["aspect_ratio_ratio"] <= p["aspect_ratio_ratio_max"]
            and metrics["global_ssim"] >= p["global_ssim_min"]
            and metrics["luma_pearson"] is not None and metrics["luma_pearson"] >= p["luma_pearson_min"]
            and metrics["luma_mae"] <= p["luma_mae_max"]
            and metrics["texture_std_min"] >= p["texture_std_min"]
            and metrics["edge_energy_min"] >= p["edge_energy_min"]
            and metrics["informative_blocks"] >= p["informative_blocks_min"]
            and metrics["matched_block_fraction"] >= p["matched_block_fraction_min"]
            and metrics["mean_informative_ssim"] is not None
            and metrics["mean_informative_ssim"] >= p["mean_informative_ssim_min"]
            and metrics["matched_quadrants"] >= p["matched_quadrants_min"]))


def build_groups(raw, expected_sources):
    rows = validate_signatures(raw, expected_sources)
    parent = {row["sha256"]:row["sha256"] for row in rows}
    def find(sha):
        while parent[sha] != sha:
            parent[sha] = parent[parent[sha]]
            sha = parent[sha]
        return sha
    pairs = []
    for index, left in enumerate(rows):
        for right in rows[index + 1:]:
            # Hash tests are inexpensive; detailed structure only follows them.
            sa, sb = left["signature"], right["signature"]
            exact = sa["rgb64_sha256"] == sb["rgb64_sha256"]
            if not exact and sum(x != y for x,y in zip(sa["phash63"],sb["phash63"])) > POLICY["phash63_max_distance"]:
                continue
            if not exact and sum(x != y for x,y in zip(sa["dhash64"],sb["dhash64"])) > POLICY["dhash64_max_distance"]:
                continue
            metrics = pair_metrics(left, right)
            if is_match(metrics):
                metrics["match_kind"] = "exact_pixel_alias" if exact else "near_similar"
                pairs.append(metrics)
                a, b = find(left["sha256"]), find(right["sha256"])
                parent[max(a,b)] = min(a,b)
    groups = {}
    for sha in sorted(parent):
        groups.setdefault(find(sha), []).append(sha)
    return {"schema":SCHEMA,"status":"complete","method":METHOD,"policy":copy.deepcopy(POLICY),
            "source_count":len(rows),"pair_comparison_count":len(rows)*(len(rows)-1)//2,
            "groups":[{"id":min(members),"members":members} for _,members in sorted(groups.items())],
            "matched_pairs":pairs,"conservative_transitive_groups":True,
            "representatives_selected":False,"owner_facts_transferred":False,
            "limitations":["Initial thresholds; not universal semantic duplicate validation.",
                           "Connected components can conservatively exclude indirect transitive pairs.",
                           "Large crop, rotation, framing, exposure changes and low-texture pictures may be missed.",
                           "Exact alias compares a normalized RGB64 raster, not full-resolution original pixels.",
                           "No match is not proof of uniqueness; no face or identity comparison is performed."]}


def _read_json(path):
    def unique(pairs):
        value = {}
        for key,item in pairs:
            need(key not in value, "near_duplicates_duplicate_json_key")
            value[key] = item
        return value
    return json.loads(Path(path).read_text(encoding="utf-8"), object_pairs_hook=unique,
                      parse_constant=lambda _: (_ for _ in ()).throw(SimilarityError("near_duplicates_nonfinite_json")))


def main():
    parser=argparse.ArgumentParser(description="Whole-image local similarity groups; no models or photo reads")
    parser.add_argument("--input",required=True,help="Swift signature JSON")
    parser.add_argument("--sources",required=True,help="JSON {photos:[id,sha256,path]}")
    parser.add_argument("--output",required=True,help="new groups JSON")
    args=parser.parse_args()
    sources=_read_json(args.sources)
    need(type(sources) is dict and type(sources.get("photos")) is list,"near_duplicates_expected_sources_invalid")
    result=build_groups(_read_json(args.input),sources["photos"])
    with Path(args.output).open("x",encoding="utf-8") as stream:
        json.dump(result,stream,ensure_ascii=False,indent=2,allow_nan=False)
        stream.write("\n")
    print(json.dumps({"status":"complete","source_count":result["source_count"],
                      "groups":len(result["groups"]),"matched_pairs":len(result["matched_pairs"])}))


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        category=str(error) if isinstance(error,SimilarityError) else type(error).__name__
        print(json.dumps({"status":"error","error":category}),file=sys.stderr)
        sys.exit(1)
