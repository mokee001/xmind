#!/usr/bin/env python3
"""Joint Daily selection from supplied evidence; never opens a photo or calls a model.

Python 3.9 standard library. Coordinates refer to EXIF-oriented source images.
CLI exits 0 for a ready plan, 2 for a provisional plan, 1 for invalid input.
"""
import argparse
import copy
import hashlib
import itertools
import json
import math
from pathlib import Path
from fractions import Fraction
import random
import re
import secrets
import sys
import time
from typing import NamedTuple

SLOTS = ("photo1", "photo2", "photo3", "photo4")
DEFAULT_PROFILE = "full_slots_front_balanced"
ROTATION_PROFILE = "whole_album_rotation"
PROFILES = (DEFAULT_PROFILE,ROTATION_PROFILE,"legacy_owner")
SIZES = ((720.6888,456.6489), (577.3832,591.8506),
         (936.4341,482.5581), (539.9238,555.6718))
DEFAULT_POLICY = {
    "schema":"echoo-daily-selection-policy-v1", "version":"Daily-automatic-0.5.15",
    "geometry_mode":"main_subject_centered",
    "standard_min_people":2, "prefer_frontal":True, "prefer_scene_diversity":True,
    "scene_vocabulary":["portrait","food","pet","landscape","architecture","objects",
                        "indoor","outdoor","activity","other"],
    "scene_aliases":{"people":"portrait","pets":"pet","nature":"landscape","object":"objects"},
    "fallback_slot_preferences":{
        "1":[["photo3"],["photo1"],["photo2"],["photo4"]],
        "2":[["photo1","photo3"],["photo2","photo4"]],
        "3":[["photo1","photo2","photo3"],["photo1","photo3","photo4"]]}}
EPS = 1e-9
FIT_PRECISION, SHARPNESS_PRECISION = 10**9, 10**6
HEAD_SAFETY = {"top_face_heights":1.3,"side_face_widths":1.0,"bottom_face_heights":0.25,
               "basis":"conservative_face_relative_hair_headwear_guard_v1","is_segmentation":False}


class SolverError(Exception):
    pass


def require(condition, category):
    if not condition:
        raise SolverError(category)


def finite(value, low, high):
    return type(value) in (int,float) and low <= value <= high and math.isfinite(value)


def canonical_hash(value):
    try:
        raw = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",",":"), allow_nan=False)
    except (TypeError,ValueError,OverflowError):
        raise SolverError("non_json_or_nonfinite_evidence")
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


def policy_from(config):
    policy = copy.deepcopy(DEFAULT_POLICY)
    if config is not None:
        require(isinstance(config,dict) and set(config).issubset(policy), "unknown_policy_field")
        for key,value in config.items():
            if key == "fallback_slot_preferences":
                require(isinstance(value,dict) and set(value).issubset({"1","2","3"}), "invalid_slot_preferences")
                policy[key].update(copy.deepcopy(value))
            else:
                policy[key] = copy.deepcopy(value)
    require(policy["schema"] == DEFAULT_POLICY["schema"] and isinstance(policy["version"],str)
            and policy["version"], "invalid_policy_version")
    require(type(policy["standard_min_people"]) is int and 2 <= policy["standard_min_people"] <= 4,
            "standard_people_min_must_be_2_to_4")
    require(type(policy["prefer_frontal"]) is bool and type(policy["prefer_scene_diversity"]) is bool,
            "policy_preferences_must_be_boolean")
    require(policy["geometry_mode"] in ("main_subject_centered","preserve_regions"),
            "invalid_geometry_mode")
    vocabulary = policy["scene_vocabulary"]
    require(isinstance(vocabulary,list) and 1 <= len(vocabulary) <= 12
            and all(isinstance(x,str) and x and x == x.lower().strip() for x in vocabulary)
            and len(set(vocabulary)) == len(vocabulary) and "other" in vocabulary, "invalid_scene_vocabulary")
    aliases = policy["scene_aliases"]
    require(isinstance(aliases,dict) and all(isinstance(k,str) and isinstance(v,str) and v in vocabulary
                                           for k,v in aliases.items()), "invalid_scene_aliases")
    ranks = {}
    for count in (1,2,3):
        preferences = policy["fallback_slot_preferences"][str(count)]
        require(isinstance(preferences,list), "invalid_slot_preferences")
        masks = []
        for subset in preferences:
            require(isinstance(subset,list) and len(subset) == count and len(set(subset)) == count
                    and all(slot in SLOTS for slot in subset), "invalid_preferred_slot_subset")
            mask = sum(1 << SLOTS.index(slot) for slot in subset)
            require(mask not in masks, "duplicate_preferred_slot_subset")
            masks.append(mask)
        for subset in itertools.combinations(range(4),count):
            mask = sum(1 << slot for slot in subset)
            if mask not in masks:
                masks.append(mask)
        ranks[count] = {mask:rank for rank,mask in enumerate(masks)}
    return policy,ranks


def normalized_subject_focus(row):
    """Validate supplied top-left head geometry; never detects a subject itself."""
    if "subject_focus" not in row:
        return None,[],None,None  # Old fixture/evidence compatibility, no new fact.
    value=row["subject_focus"]
    if not isinstance(value,dict) or value.get("status") not in ("measured","unknown","not_applicable"):
        return None,[],"error","invalid_subject_focus"
    if (type(value.get("animal_head_required")) is not bool or
            value.get("animal_head_status") not in ("measured","unknown","not_applicable") or
            not isinstance(value.get("regions"),list)):
        return None,[],"error","invalid_subject_focus_contract"
    regions=[]
    for region in value["regions"]:
        if not isinstance(region,dict) or region.get("kind") not in ("animal_head","person_head"):
            return None,[],"error","invalid_subject_focus_region"
        box=region.get("box")
        if (not isinstance(box,dict) or not all(finite(box.get(k),0,1) for k in ("x","y","width","height"))
                or box["width"]<=0 or box["height"]<=0 or box["x"]+box["width"]>1+EPS or box["y"]+box["height"]>1+EPS
                or not isinstance(region.get("source"),str) or not region["source"]
                or not finite(region.get("confidence"),0,1)):
            return None,[],"error","invalid_subject_focus_box"
        regions.append({"kind":region["kind"],"box":{k:float(box[k]) for k in ("x","y","width","height")},
                        "source":region["source"],"confidence":region["confidence"]})
    if value["animal_head_required"] and (value["status"]!="measured" or value["animal_head_status"]!="measured"
            or not any(region["kind"]=="animal_head" for region in regions)):
        return None,[],"pending","animal_head_focus_unknown"
    if value["status"]=="measured" and not regions:
        return None,[],"pending","subject_focus_measured_regions_missing"
    canonical=copy.deepcopy(value);canonical["regions"]=regions
    return canonical,regions if value["status"]=="measured" else [],None,None


def clear_frontal(photo):
    return (photo["people"] is True and photo["frontal"] is True
            and photo.get("portrait_quality",{}).get("clear_person") is True)


def selection_front(photo):
    # The new profile's strong rule requires confirmed face quality. Explicit
    # replay profiles retain their historical front-preference interpretation.
    return photo.get("selection_front_eligible",clear_frontal(photo))


def incidental_scene_proxy(row, profile=DEFAULT_PROFILE):
    """A scene may contain incidental people without claiming clear portraits."""
    scene = row.get("scene_presentation_admission")
    if profile != DEFAULT_PROFILE or not isinstance(scene,dict) or scene.get("decision") is not True:
        return False,None
    meta = row.get("capture_metadata_evidence")
    facts = row.get("scene_source_facts")
    flags = ("camera_make_present","camera_model_present","date_time_original_valid",
             "exposure_time_valid","iso_valid","fnumber_valid")
    valid = (scene.get("status")=="accepted_local_scene_proxy"
        and scene.get("basis")=="capture_and_technical_incidental_scene_proxy_v1"
        and scene.get("scope")=="background_people_scene"
        and scene.get("counts_as_portrait") is False and scene.get("counts_as_frontal") is False
        and row.get("people") is None and row.get("frontal") is None
        and isinstance(row.get("portrait_quality"),dict) and "clear_person" in row["portrait_quality"]
        and row["portrait_quality"]["clear_person"] is None
        and isinstance(row.get("subject_composition"),dict)
        and all(k in row["subject_composition"] and row["subject_composition"][k] is None
                for k in ("single_person_candidate","group_candidate"))
        and isinstance(meta,dict) and meta.get("status")=="complete" and meta.get("strong") is True
        and meta.get("basis")=="camera_capture_metadata_validity_proxy_v1"
        and isinstance(meta.get("fields"),dict) and all(meta["fields"].get(k) is True for k in flags)
        and isinstance(facts,dict) and facts.get("schema")=="echoo-incidental-scene-source-facts-v1"
        and all(facts.get(k) is True for k in ("native_required_fields_present","face_refinement_consistent",
            "background_geometry_verified","risk_requests_verified"))
        and facts.get("raw_person_detected") is True
        and "raw_person_is_primary_geometry" in facts and facts["raw_person_is_primary_geometry"] is None
        and facts.get("all_person_requests_complete") is True
        and facts.get("person_requests_verified") is True
        and type(facts.get("primary_human_count")) is int and facts["primary_human_count"]==0
        and type(facts.get("primary_face_count")) is int and facts["primary_face_count"]==0
        and isinstance(facts.get("scene_depiction_risk"),dict)
        and facts["scene_depiction_risk"].get("status")=="no_risk_detected_proxy"
        and scene.get("raw_person_detected") is True
        and "raw_person_is_primary" in scene and scene["raw_person_is_primary"] is None
        and type(scene.get("primary_human_count")) is int and scene["primary_human_count"]==0
        and type(scene.get("primary_face_count")) is int and scene["primary_face_count"]==0
        and all(scene.get(k) is True for k in ("all_person_requests_complete","no_primary_human_or_face",
            "risk_assessment_complete","source_capture_supported","does_not_establish_person_or_frontal"))
        and scene.get("risk_status")=="no_risk_detected_proxy"
        and finite(row.get("sharpness"),0.35,1)
        and isinstance(row.get("life_photo_admission"),dict)
        and row["life_photo_admission"].get("decision") is True
        and row["life_photo_admission"].get("status")=="accepted_local_proxy")
    return (True,None) if valid else (False,"invalid_incidental_scene_positive_evidence")


def normalize(row, scene_index, aliases, profile=DEFAULT_PROFILE):
    """Return (usable evidence, skip classification); unknown is never coerced to false."""
    status = row["analysis_status"]
    if status != "complete":
        return None,{"pending":"pending","error":"error","rejected":"rejected"}[status],"analysis_"+status
    admission = row.get("life_photo_admission")
    if not isinstance(admission,dict) or admission.get("decision") is None:
        return None,"pending","life_photo_admission_unknown"
    if type(admission.get("decision")) is not bool:
        return None,"error","invalid_life_photo_admission"
    if admission["decision"] is False:
        return None,"rejected","life_photo_admission_rejected"
    if admission.get("status") != "accepted_local_proxy":
        return None,"pending","life_photo_admission_unconfirmed"
    scene_ok,scene_error = incidental_scene_proxy(row,profile)
    if scene_error:return None,"error",scene_error
    rotation = profile != "legacy_owner"
    focus,focus_regions,state,reason = normalized_subject_focus(row) if rotation else (None,[],None,None)
    if state is not None:return None,state,reason
    if row.get("people") is None and not rotation:
        return None,"pending","people_unknown"
    if row.get("people") is not None and type(row.get("people")) is not bool:
        return None,"error","invalid_people_evidence"
    people = row.get("people")
    owner = row.get("owner_present")
    if owner is not None and type(owner) is not bool:
        return None,"error","invalid_owner_present"
    labelled_count = row.get("external_person_count_lower_bound")
    if labelled_count is not None and (type(labelled_count) is not int or labelled_count < 0):
        return None,"error","invalid_external_person_count_lower_bound"
    if not rotation and labelled_count is not None and labelled_count >= 2 and isinstance(row.get("subject_composition"),dict) and row["subject_composition"].get("single_person_candidate") is True:
        return None,"pending","external_multi_person_labels_conflict_with_single_geometry"
    clear = None
    single,group = (None,None) if rotation and people is not False else (False,False)
    presentation = None
    if (rotation and people is True and isinstance(row.get("portrait_quality"),dict)
            and row["portrait_quality"].get("clear_person") is False):
        return None,"rejected","portrait_not_clear"
    if rotation and people is not False and not scene_ok:
        presentation = row.get("person_presentation_admission")
        if not isinstance(presentation,dict) or presentation.get("decision") is None:
            return None,"pending","person_presentation_admission_unknown"
        if type(presentation["decision"]) is not bool:
            return None,"error","invalid_person_presentation_admission"
        if presentation["decision"] is False:
            return None,"rejected","person_presentation_admission_rejected"
        if presentation.get("status") != "accepted_local_proxy":
            return None,"pending","person_presentation_admission_unconfirmed"
        presentation = {"decision":True,"status":"accepted_local_proxy"}
    if people:
        quality = row.get("portrait_quality")
        clear = quality.get("clear_person") if isinstance(quality,dict) else None
        if clear is None and not rotation:
            return None,"pending","portrait_quality_unknown"
        if clear is not None and type(clear) is not bool:
            return None,"error","invalid_portrait_quality"
        if clear is False:
            return None,"rejected","portrait_not_clear"
        composition = row.get("subject_composition")
        if not isinstance(composition,dict) and not rotation:
            return None,"pending","portrait_composition_unknown"
        single,group = ((composition.get("single_person_candidate"),composition.get("group_candidate"))
                        if isinstance(composition,dict) else (None,None))
        if (single is None or group is None) and not rotation:
            return None,"pending","portrait_composition_unknown"
        if (single is not None and type(single) is not bool) or (group is not None and type(group) is not bool):
            return None,"error","invalid_portrait_composition"
        if single == group and not rotation:
            return None,"pending","portrait_composition_inconsistent"
    elif rotation and people is None:
        composition = row.get("subject_composition")
        if isinstance(composition,dict):
            single,group = composition.get("single_person_candidate"),composition.get("group_candidate")
            if (single is not None and type(single) is not bool) or (group is not None and type(group) is not bool):
                return None,"error","invalid_portrait_composition"
    frontal = row.get("frontal")
    if frontal is None and people and not rotation:
        return None,"pending","frontal_unknown"
    if frontal is not None and type(frontal) is not bool:
        return None,"error","invalid_frontal_evidence"
    # Preserve unknown in the new profile. Only known people+frontal=True can
    # earn a face preference; back/body views may still be admitted separately.
    frontal = (frontal if people is not False else False) if rotation else frontal is True and people
    width,height = row.get("width"),row.get("height")
    if not finite(width,1,10**9) or not finite(height,1,10**9):
        return None,"pending","oriented_dimensions_unknown"
    sharpness = row.get("sharpness")
    if sharpness is None:
        return None,"pending","sharpness_unknown"
    if not finite(sharpness,0,1):
        return None,"error","sharpness_not_normalized_0_to_1"
    raw_boxes = row.get("protected_boxes")
    if raw_boxes is None:
        return None,"pending","protected_boxes_unknown"
    if not isinstance(raw_boxes,list):
        return None,"error","invalid_protected_boxes"
    boxes = []
    for box in raw_boxes:
        if (not isinstance(box,dict) or box.get("kind") not in ("body","head","face","hand","subject")
                or not all(finite(box.get(k),0,1) for k in ("x","y","width","height"))
                or box["width"] <= 0 or box["height"] <= 0
                or box["x"]+box["width"] > 1+EPS or box["y"]+box["height"] > 1+EPS):
            return None,"error","invalid_protected_box"
        boxes.append({k:(box[k] if k == "kind" else float(box[k]))
                      for k in ("kind","x","y","width","height")})
    if not scene_ok and ((rotation and people is not False) or people or frontal) and not any(box["kind"] in ("body","head","face") for box in boxes):
        return None,"pending","human_protection_evidence_missing"
    if people is not False:
        # Detector head/body boxes can omit tall hair or headwear. Protect a
        # conservative face-relative band before cover and foreground checks.
        # This is geometry, not accessory recognition or precise segmentation.
        for box in list(boxes):
            if box["kind"] != "face":
                continue
            x0=max(0,box["x"]-HEAD_SAFETY["side_face_widths"]*box["width"])
            x1=min(1,box["x"]+(1+HEAD_SAFETY["side_face_widths"])*box["width"])
            y0=max(0,box["y"]-HEAD_SAFETY["top_face_heights"]*box["height"])
            y1=min(1,box["y"]+(1+HEAD_SAFETY["bottom_face_heights"])*box["height"])
            boxes.append({"kind":"head","x":x0,"y":y0,"width":x1-x0,"height":y1-y0})
    # Measured focus heads are hard-protected as well as being centering targets.
    # A caller cannot make an animal head advisory-only by omitting its matching
    # protected_regions entry. Existing body/head/hand constraints remain intact.
    for region in focus_regions:
        boxes.append(dict(region["box"],kind="head"))
    labels = row.get("scene_labels")
    unknown_scene = labels is None
    if unknown_scene:
        labels = []  # Unknown preference contributes no known scene bits; it is not an eligibility failure.
    if not isinstance(labels,list) or not all(isinstance(x,str) and x.strip() for x in labels):
        return None,"error","invalid_scene_labels"
    normalized,unknown = set(),set()
    for label in labels:
        name = label.strip().lower()
        name = aliases.get(name,name)
        if name not in scene_index:
            unknown.add(label)
            name = "other"
        normalized.add(name)
    bits = sum(1 << scene_index[label] for label in normalized)
    result = {"id":row["id"],"sha256":row["sha256"],"path":row["path"],"people":people,
              "frontal":frontal,"width":float(width),"height":float(height),"protected_boxes":boxes,
              "sharpness":float(sharpness),"scene_bits":bits,"scene_labels":sorted(normalized),
              "life_photo_admission":{"decision":True,"status":"accepted_local_proxy"},
              "portrait_quality":{"clear_person":clear},
              "person_presentation_admission":presentation,
              "scene_presentation_admission":row.get("scene_presentation_admission") if scene_ok else None,
              "capture_metadata_evidence":row.get("capture_metadata_evidence"),
              "scene_source_facts":row.get("scene_source_facts") if scene_ok else None,
              "subject_focus":focus,"focus_regions":focus_regions,
              "clear_frontal_confirmed":people is True and frontal is True and clear is True,
              "selection_front_eligible":((people is True and frontal is True and clear is True)
                                            if profile==DEFAULT_PROFILE else people is True and frontal is True),
              "subject_composition":{"single_person_candidate":single,"group_candidate":group},
              "composition":("scene_with_incidental_people" if scene_ok else "non_person" if people is False else
                             ("single_person" if single is True and group is False else
                              ("group" if group is True and single is False else "unknown"))),
              "single_person_candidate":single,"group_candidate":group,"owner_present":owner,
              "owner_single_anchor":False if rotation else people and clear is True and single and owner is True,
              "unmapped_scene_labels":sorted(unknown),"unknown_scene_preference":unknown_scene,
              "scene_analysis_status":row.get("scene_analysis_status") or ("unknown" if unknown_scene else "complete")}
    return result,None,None


def visibility_slots(visibility, active=SLOTS):
    """A conservative top-left grid exported from the actual static layers."""
    if visibility is None:
        return None
    require(isinstance(visibility,dict) and visibility.get("schema") == "echoo-daily-slot-visibility-v1",
            "invalid_visibility_schema")
    slots = visibility.get("slots")
    require(isinstance(slots,dict) and set(slots) == set(active), "invalid_visibility_slots")
    for alias in active:
        index = SLOTS.index(alias)
        data = slots[alias]
        require(isinstance(data,dict), "invalid_visibility_slot")
        cols,rows = data.get("grid_cols"),data.get("grid_rows")
        require(type(cols) is int and type(rows) is int and 1 <= cols <= 512 and 1 <= rows <= 512,
                "invalid_visibility_grid")
        blocked = data.get("blocked_cells")
        require(isinstance(blocked,list) and all(type(cell) is int and 0 <= cell < cols*rows for cell in blocked)
                and len(blocked) == len(set(blocked)), "invalid_visibility_cells")
        size = data.get("slot_local_size")
        require(isinstance(size,list) and len(size) == 2
                and all(finite(value,1,100000) and abs(value-expected) < .002
                        for value,expected in zip(size,SIZES[index])), "visibility_slot_geometry_mismatch")
    return slots


def geometry_boxes(photo):
    mode=photo.get("geometry_mode","preserve_regions")
    require(mode in ("main_subject_centered","preserve_regions"),"invalid_derived_geometry_mode")
    boxes=photo["protected_boxes"]
    return ([box for box in boxes if box["kind"] in ("head","face","subject")]
            if mode=="main_subject_centered" else boxes)


def avoid_visibility(photo, slot_mask, window, limits):
    """Subtract forbidden crop intervals; cover has only one movable source axis."""
    left,top,fw,fh = window
    kinds=("head","face","subject") if photo.get("geometry_mode")=="main_subject_centered" else ("head","face","hand")
    critical = [box for box in geometry_boxes(photo) if box["kind"] in kinds]
    if not critical:
        return left,top
    horizontal = fw < 1-EPS
    low,high = limits[:2] if horizontal else limits[2:]
    preferred = left if horizontal else top
    cols,rows = slot_mask["grid_cols"],slot_mask["grid_rows"]
    forbidden = []
    for cell in slot_mask["blocked_cells"]:
        col,row = cell % cols,cell // cols
        ux0,ux1,uy0,uy1 = col/cols,(col+1)/cols,row/rows,(row+1)/rows
        for box in critical:
            if horizontal:
                if box["y"]+box["height"] <= top+fh*uy0+EPS or box["y"] >= top+fh*uy1-EPS:
                    continue
                a,b = box["x"]-fw*ux1,box["x"]+box["width"]-fw*ux0
            else:
                if box["x"]+box["width"] <= left+fw*ux0+EPS or box["x"] >= left+fw*ux1-EPS:
                    continue
                a,b = box["y"]-fh*uy1,box["y"]+box["height"]-fh*uy0
            if high-low <= EPS:
                if a+EPS < low < b-EPS:
                    return None
            elif b > low+EPS and a < high-EPS:
                forbidden.append((a,b))
    # Endpoints represent zero-area contact; cells already conservatively expand
    # pixel opacity. Merge overlapping open intervals before selecting a boundary.
    merged = []
    for a,b in sorted(forbidden):
        if merged and a < merged[-1][1]-EPS:
            merged[-1] = (merged[-1][0],max(merged[-1][1],b))
        else:
            merged.append((a,b))
    if not any(a+EPS < preferred < b-EPS for a,b in merged):
        return left,top
    candidates = [value for interval in merged for value in interval if low-EPS <= value <= high+EPS]
    for value in sorted(candidates,key=lambda value:(abs(value-preferred),value)):
        value = max(low,min(high,value))
        if not any(a+EPS < value < b-EPS for a,b in merged):
            return (value,top) if horizontal else (left,value)
    return None


def cover_edge(photo, slot, slot_mask=None):
    width,height = photo["width"],photo["height"]
    sw,sh = SIZES[slot]
    scale = max(sw/width,sh/height)
    fw,fh = min(1.0,sw/scale/width),min(1.0,sh/scale/height)
    boxes = geometry_boxes(photo)
    if boxes:
        x0,y0 = min(b["x"] for b in boxes),min(b["y"] for b in boxes)
        x1,y1 = max(b["x"]+b["width"] for b in boxes),max(b["y"]+b["height"] for b in boxes)
    else:
        x0,y0,x1,y1 = .5,.5,.5,.5
    low_x,high_x = max(0,x1-fw),min(1-fw,x0)
    low_y,high_y = max(0,y1-fh),min(1-fh,y0)
    if low_x > high_x+EPS or low_y > high_y+EPS:
        return None
    focus = photo.get("focus_regions") or []
    if focus:
        focus_x=(min(region["box"]["x"] for region in focus)+max(region["box"]["x"]+region["box"]["width"] for region in focus))/2
        focus_y=(min(region["box"]["y"] for region in focus)+max(region["box"]["y"]+region["box"]["height"] for region in focus))/2
    else:
        focus_x,focus_y=(x0+x1)/2,(y0+y1)/2
    # Nearest focus center subject to every original protected-region boundary.
    high_x,high_y = max(low_x,high_x),max(low_y,high_y)
    left = max(low_x,min(high_x,focus_x-fw/2))
    top = max(low_y,min(high_y,focus_y-fh/2))
    left,top = max(0,min(1-fw,left)),max(0,min(1-fh,top))
    if slot_mask is not None:
        allowed = avoid_visibility(photo,slot_mask,[left,top,fw,fh],[low_x,high_x,low_y,high_y])
        if allowed is None:
            return None
        left,top = allowed
    center = [left+fw/2,top+fh/2]
    return {"fit_mode":"cover","crop_center":center,"crop_rect_normalized":[left,top,fw,fh],
            "geometry_mode":photo.get("geometry_mode","preserve_regions"),
            "body_and_hands_may_crop":photo.get("geometry_mode")=="main_subject_centered",
            "crop_rect_source_pixels":[left*width,top*height,fw*width,fh*height],
            "cover_scale":scale,"retained_source_fraction":fw*fh,
            "fit_units":round(fw*fh*FIT_PRECISION),"static_visibility_checked":slot_mask is not None,
            "focus_center_normalized":[focus_x,focus_y],"focus_basis":"measured_subject_focus" if focus else "protected_union_or_image_center",
            "focus_distance_units":round((((focus_x-center[0])/fw)**2+((focus_y-center[1])/fh)**2)*FIT_PRECISION)}


def fingerprint(row):
    return (row["people"],row["frontal"],row["width"],row["height"],row["sharpness"],row["scene_bits"],
            row.get("geometry_mode","preserve_regions"),
            row["single_person_candidate"],row["group_candidate"],row["owner_present"],row["owner_single_anchor"],
            canonical_hash(row.get("person_presentation_admission")),
            canonical_hash(row.get("scene_presentation_admission")),
            canonical_hash(row.get("capture_metadata_evidence")),
            canonical_hash(row.get("scene_source_facts")),
            canonical_hash(row.get("subject_focus")),
            canonical_hash(row.get("portrait_quality")),
            tuple(sorted(tuple(box[k] for k in ("kind","x","y","width","height"))
                         for box in row["protected_boxes"])))


def bind_visual_similarity(evidence, candidates):
    """Validate a complete disjoint partition; this solver never compares pixels.

    Missing metadata keeps old pure fixtures callable, but explicitly does not
    claim that visual similarity was checked. Provided groups are conservative
    connected components: even nonadjacent members of a similarity chain cannot
    occur together. Every member retains its own geometry, owner facts and usage.
    """
    expected = {row["sha256"] for row in candidates}
    present = "visual_similarity" in evidence
    meta = evidence.get("visual_similarity")
    if not present:
        groups = [{"id":sha,"members":[sha]} for sha in sorted(expected)]
    else:
        require(isinstance(meta,dict) and meta.get("schema") == "echoo-visual-similarity-groups-v1",
                "invalid_visual_similarity_schema")
        require(meta.get("status") == "complete", "visual_similarity_not_complete")
        require(isinstance(meta.get("groups"),list), "invalid_visual_similarity_groups")
        require(isinstance(meta.get("method"),(str,dict)) and bool(meta["method"]),
                "visual_similarity_method_required")
        # Validate every supplied metadata value before copying it into a report.
        canonical_hash(meta)
        seen = set(); groups = []
        for group in meta["groups"]:
            require(isinstance(group,dict) and isinstance(group.get("members"),list)
                    and bool(group["members"]), "invalid_visual_similarity_group")
            members = group["members"]
            require(all(isinstance(sha,str) and re.fullmatch(r"[0-9a-f]{64}",sha)
                        for sha in members), "invalid_visual_similarity_member_sha256")
            require(len(set(members)) == len(members), "duplicate_visual_similarity_member")
            require(isinstance(group.get("id"),str) and group["id"] == min(members),
                    "visual_similarity_group_id_must_be_min_member_sha256")
            require(not (set(members)-expected), "unknown_visual_similarity_member")
            require(not (set(members)&seen), "overlapping_visual_similarity_groups")
            seen.update(members)
            groups.append({"id":group["id"],"members":sorted(members)})
        require(seen == expected, "visual_similarity_incomplete_coverage")
        groups.sort(key=lambda group:group["id"])
    membership = {sha:group["id"] for group in groups for sha in group["members"]}
    for row in candidates:
        row["visual_similarity_group"] = membership[row["sha256"]]
    return {"checked":present,"status":"complete" if present else "not_provided_singleton_compatibility",
            "schema":"echoo-visual-similarity-groups-v1" if present else None,
            "method":copy.deepcopy(meta["method"]) if present else None,
            "metadata_sha256":canonical_hash(meta) if present else None,
            "candidate_count":len(candidates),"group_count":len(groups),
            "multi_member_group_count":sum(len(group["members"])>1 for group in groups),
            "groups":groups,"constraint":"at_most_one_member_per_visual_similarity_group",
            "conservative_transitive_groups":True if present else False,
            "limitation":"Connected-component groups conservatively forbid all co-members, including members connected only through a similarity chain; the solver trusts supplied evidence and does not verify image similarity." if present else
                         "No visual comparison evidence was supplied; singleton groups only preserve the diagnostic/fixture API."}


def similarity_batches(candidates):
    """Group frontier is a sufficient compatibility state, unlike per-photo DP.

    All options of a group expand the SAME previous layer. Merging only after
    that group has been processed cannot lose a path's future compatibility.
    In particular, group members are not reduced to a quality-ranked exemplar.
    With singleton groups this is exactly the former candidate iteration order.
    """
    batches = {}
    for index,photo in enumerate(candidates):
        batches.setdefault(photo.get("visual_similarity_group",photo["sha256"]),[]).append(index)
    return tuple(tuple(indexes) for indexes in batches.values())


def prepare(evidence, policy, profile=DEFAULT_PROFILE):
    require(profile in PROFILES,"invalid_selection_profile")
    require(isinstance(evidence,dict) and evidence.get("schema") == "echoo-daily-candidate-evidence-v1"
            and isinstance(evidence.get("candidates"),list), "invalid_candidate_evidence_schema")
    scene_index = {label:i for i,label in enumerate(policy["scene_vocabulary"])}
    groups,seen = {},set()
    for row in evidence["candidates"]:
        require(isinstance(row,dict) and isinstance(row.get("id"),str) and row["id"], "candidate_id_required")
        require(row["id"] not in seen, "duplicate_candidate_id")
        seen.add(row["id"])
        require(isinstance(row.get("sha256"),str) and re.fullmatch(r"[0-9a-f]{64}",row["sha256"]), "invalid_source_sha256")
        require(isinstance(row.get("path"),str) and row["path"], "candidate_path_required")
        require(row.get("analysis_status") in ("complete","pending","error","rejected"), "invalid_analysis_status")
        data,state,reason = normalize(row,scene_index,policy["scene_aliases"],profile=profile)
        if data is not None:
            has_head=any(box["kind"] in ("head","face") for box in data["protected_boxes"])
            data["geometry_mode"]=("main_subject_centered" if profile==DEFAULT_PROFILE
                and policy["geometry_mode"]=="main_subject_centered"
                and (data["people"] is False or data.get("scene_presentation_admission") or has_head) else "preserve_regions")
        groups.setdefault(row["sha256"],[]).append((row,data,state,reason))
    candidates,skipped = [],[]
    for sha,items in sorted(groups.items()):
        complete = sorted([item[1] for item in items if item[1] is not None],key=lambda row:row["id"])
        if complete and len({fingerprint(row) for row in complete}) > 1:
            skipped.extend({"id":item[0]["id"],"status":"error","reason":"duplicate_sha_evidence_conflict"} for item in items)
            continue
        if complete:
            chosen = complete[0]
            candidates.append(chosen)
            skipped.extend({"id":item[0]["id"],"status":"duplicate","reason":"same_sha_already_analyzed"}
                           for item in items if item[0]["id"] != chosen["id"])
        else:
            skipped.extend({"id":item[0]["id"],"status":item[2],"reason":item[3]} for item in items)
    candidates.sort(key=lambda row:row["id"])
    bind_visual_similarity(evidence,candidates)
    return candidates,sorted(skipped,key=lambda row:row["id"])


def joint_dp(candidates, edges, policy, ranks):
    """Exact similarity-group mask DP; no exemplar shortlist or N-choose-four enumeration."""
    # Key: slot mask, capped clear-people count, known-frontal flag, scene union,
    # selected owner-single anchor, selected group. A group partial state is kept
    # so a later candidate can provide its anchor; only complete sets are judged.
    # Value: four candidate indexes, retained-source fit units, technical sharpness units.
    empty = (0,0,0,0,0,0)
    dp = {empty:((-1,-1,-1,-1),0,0)}
    best = {False:{0:(empty,dp[empty])},True:{}}
    counts = [bin(mask).count("1") for mask in range(16)]
    scene_counts = [bin(bits).count("1") for bits in range(1 << len(policy["scene_vocabulary"]))]
    minimum = policy["standard_min_people"]
    peak,transitions = 1,0

    def stable(value):
        return tuple(candidates[index]["id"] for index in value[0] if index >= 0)

    def better_value(left,right):
        return (left[1],left[2]) > (right[1],right[2]) or ((left[1],left[2]) == (right[1],right[2]) and stable(left) < stable(right))

    def objective(key,value):
        mask,people,front,scenes,anchor,group = key
        count = counts[mask]
        return (int(count == 2 and people >= 2),front if policy["prefer_frontal"] else 0,
                -ranks[count][mask] if count in ranks else 0,
                scene_counts[scenes] if policy["prefer_scene_diversity"] else 0,value[1],value[2])

    def consider(key,value):
        if key[5] and not key[4]:
            return  # A group is never selected without an anchor in this same set.
        count = counts[key[0]]
        bucket = best[bool(key[4])]
        previous = bucket.get(count)
        score = objective(key,value)
        if previous is None or score > objective(*previous) or (score == objective(*previous) and stable(value) < stable(previous[1])):
            bucket[count] = (key,value)

    for batch in similarity_batches(candidates):
        following = dp.copy()
        for index in batch:
            photo,options = candidates[index],edges[index]
            quality = round(photo["sharpness"]*SHARPNESS_PRECISION)
            for key,value in dp.items():
                mask,people,front,scenes,anchor,group = key
                for slot,edge in options.items():
                    if mask & (1 << slot):
                        continue
                    transitions += 1
                    new_key = (mask | (1 << slot),min(minimum,people+int(photo["people"] is True)),
                               front | int(selection_front(photo)),scenes | photo["scene_bits"],
                               anchor | int(photo["owner_single_anchor"]),group | int(photo["group_candidate"] is True))
                    assignment = list(value[0]);assignment[slot] = index
                    new_value = (tuple(assignment),value[1]+edge["fit_units"],value[2]+quality)
                    if new_key[0] == 15:
                        if new_key[1] >= minimum:
                            consider(new_key,new_value)
                        continue  # Complete plans need no future transitions or storage.
                    old = following.get(new_key)
                    if old is None or better_value(new_value,old):
                        following[new_key] = new_value
                        consider(new_key,new_value)
        dp = following
        peak = max(peak,len(dp))
    # An actual owner-confirmed fallback is preferred over an ownerless four-slot
    # preview. The anchor remains jointly selected, never prelocked to one photo.
    bucket = best[True] if best[True] else best[False]
    count = max(bucket)
    key,value = bucket[count]
    return count,key,value,{"algorithm":"visual_similarity_group_slot_mask_dp","partial_states_peak":peak,
                            "transitions_considered":transitions,"unique_candidates_considered":len(candidates)}


def random_joint_dp(candidates,edges,policy,rng):
    """Exact path counts + one uniform reservoir assignment per sufficient state.

    Immutable payloads keep skip states independent from incoming mutations.
    Each group's alternatives read only its previous layer, never each other.
    """
    empty=(0,0,0,0,0,0)
    dp={empty:(1,((-1,-1,-1,-1),0,0),0)}
    peak,transitions=1,0
    minimum=policy["standard_min_people"]
    for batch in similarity_batches(candidates):
        following=dp.copy()  # One skip path for every prior assignment.
        for index in batch:
            photo=candidates[index]
            quality=round(photo["sharpness"]*SHARPNESS_PRECISION)
            for key,(incoming_count,value,prefix_support) in dp.items():
                mask,people,front,scenes,anchor,group=key
                if mask == 15:
                    continue
                for slot in sorted(edges[index]):
                    if mask & (1 << slot):
                        continue
                    transitions+=1
                    new_key=(mask | (1 << slot),min(minimum,people+int(photo["people"] is True)),
                             front | int(selection_front(photo)),scenes | photo["scene_bits"],
                             anchor | int(photo["owner_single_anchor"]),group | int(photo["group_candidate"] is True))
                    assignment=list(value[0]);assignment[slot]=index
                    sample=(tuple(assignment),value[1]+edges[index][slot]["fit_units"],value[2]+quality)
                    incoming_support=prefix_support | (1 << index)
                    old=following.get(new_key)
                    if old is None:
                        following[new_key]=(incoming_count,sample,incoming_support)
                    else:
                        total=old[0]+incoming_count
                        # Integer weighting is exact even for arbitrarily large counts.
                        following[new_key]=(total,sample if rng.randrange(total)<incoming_count else old[1],old[2] | incoming_support)
        dp=following
        peak=max(peak,len(dp))
    return dp,{"algorithm":"exact_group_counting_mask_dp_uniform_state_reservoir_v1",
               "partial_states_peak":peak,"transitions_considered":transitions,
               "unique_candidates_considered":len(candidates)}


def choose_random_stage(records,policy,ranks,rng):
    """Apply front/layout priorities, then positive scene weights to all paths."""
    before=sum(record["count"] for record in records)
    if policy["prefer_frontal"] and any(record["key"][2] for record in records):
        records=[record for record in records if record["key"][2]]
    count=bin(records[0]["key"][0]).count("1")
    if count in ranks:
        rank=min(ranks[count][record["key"][0]] for record in records)
        records=[record for record in records if ranks[count][record["key"][0]]==rank]
    records=sorted(records,key=lambda record:(record["layout"],record["key"]))
    weights=[record["count"]*(1+bin(record["key"][3]).count("1") if policy["prefer_scene_diversity"] else 1)
             for record in records]
    total=sum(weights)
    ticket=rng.randrange(total)
    chosen=None
    for record,weight in zip(records,weights):
        if ticket<weight:
            chosen=record
            break
        ticket-=weight
    require(chosen is not None,"random_terminal_sampling_failed")
    support=0
    for record in records:
        support |= record["support_bits"]
    return chosen,{"feasible_assignment_count_before_preferences":before,
                   "feasible_assignment_count":sum(record["count"] for record in records),
                   "weighted_assignment_total":total,"terminal_state_count":len(records),
                   "frontal_preference_applied":bool(policy["prefer_frontal"] and any(record["key"][2] for record in records)),
                   "selected_layout_mask":chosen["layout"],
                   "supported_candidate_bits":support,
                   "scene_weight_rule":"1_plus_distinct_known_scene_count" if policy["prefer_scene_diversity"] else "uniform_assignment_weight_1",
                   "all_assignments_after_hard_preferences_have_positive_probability":True}


def choose_random_plan(candidates,policy,ranks,masks,layouts,make_edges,rng):
    """No shortlist/retry: count complete joint paths at each actual layout."""
    cache={};searches=[];stages=[]

    def get(layout):
        cache_key=layout if layouts else 15
        if cache_key not in cache:
            current=layouts[layout] if layouts else masks
            edges,bad=make_edges(current,layout if layouts else 15)
            dp,metrics=random_joint_dp(candidates,edges,policy,rng)
            cache[cache_key]=(dp,edges,bad)
            searches.append(metrics)
        return cache[cache_key]

    def stage_records(count,owner):
        records=[]
        for layout in range(1,16):
            if bin(layout).count("1")!=count:
                continue
            dp,edges,bad=get(layout)
            for key,(paths,value,support) in dp.items():
                # A partial full-layout path is never counted as another hidden
                # layout. Every final assignment belongs to exactly this mask.
                if key[0]!=layout or bool(key[4])!=owner or (key[5] and not key[4]):
                    continue
                if count==4 and key[1]<policy["standard_min_people"]:
                    continue
                records.append({"key":key,"count":paths,"value":value,"edges":edges,
                                "infeasible":bad,"layout":layout,"support_bits":support})
        # A true two-photo capacity fallback prefers two clear people when such
        # a complete joint plan exists; it never fabricates a second person.
        two_people_preference = count == 2 and any(record["key"][1]>=2 for record in records)
        if two_people_preference:
            records = [record for record in records if record["key"][1]>=2]
        stages.append({"owner_anchor_required":owner,"photo_count":count,
                       "two_clear_people_preference_applied":two_people_preference,
                       "feasible_assignment_count":sum(record["count"] for record in records)})
        return records

    chosen=None;diagnostics={};selected_tier="background_or_pending_background"
    if candidates:
        for owner in (True,False):
            for count in (4,3,2,1):
                records=stage_records(count,owner)
                if records:
                    chosen,diagnostics=choose_random_stage(records,policy,ranks,rng)
                    selected_tier=("owner_standard" if count==4 else "owner_fallback") if owner else "ownerless_preview"
                    break
            if chosen is not None:
                break
    compatible=[{} for _ in candidates]
    for dp,edges,bad in cache.values():
        for i,options in enumerate(edges):
            compatible[i].update(options)
    if chosen is None:
        count,key,value,edges,bad,layout=0,(0,0,0,0,0,0),((-1,-1,-1,-1),0,0),compatible,[],0
        diagnostics={"feasible_assignment_count_before_preferences":1,"feasible_assignment_count":1,
                     "weighted_assignment_total":1,"terminal_state_count":1,"selected_layout_mask":0,
                     "supported_candidate_bits":0,
                     "frontal_preference_applied":False,
                     "scene_weight_rule":"1_plus_distinct_known_scene_count" if policy["prefer_scene_diversity"] else "uniform_assignment_weight_1",
                     "all_assignments_after_hard_preferences_have_positive_probability":True}
    else:
        key,value,edges,bad,layout=chosen["key"],chosen["value"],chosen["edges"],chosen["infeasible"],chosen["layout"]
        count=bin(key[0]).count("1")
    metrics={"algorithm":"exact_counting_mask_dp_uniform_state_reservoir_v1",
             "partial_states_peak":max([item["partial_states_peak"] for item in searches] or [1]),
             "transitions_considered":sum(item["transitions_considered"] for item in searches),
             "unique_candidates_considered":len(candidates),"layout_searches":len(cache)}
    support=diagnostics.pop("supported_candidate_bits")
    supported=[photo["sha256"] for i,photo in enumerate(candidates) if support & (1 << i)]
    diagnostics.update({"algorithm":metrics["algorithm"],"selected_tier":selected_tier,
                        "supported_candidate_count":len(supported),"supported_candidate_sha256":supported,
                        "cover_compatible_unique_candidate_count":sum(bool(edge) for edge in compatible),
                        "any_safe_slot_scope":"layouts_counted_before_first_feasible_owner_tier_or_ownerless_preview",
                        "fit_sharpness_role":"diagnostic_only","stages_checked":stages,
                        "distribution_unit":"feasible_source_set_plus_slot_assignment",
                        "shortlist_limit":None,"finite_retries":0})
    return count,key,value,metrics,edges,bad,layout,diagnostics


def validate_usage_counts(counts):
    require(isinstance(counts,dict),"usage_counts_must_be_object")
    for sha,value in counts.items():
        require(isinstance(sha,str) and re.fullmatch(r"[0-9a-f]{64}",sha),"invalid_usage_source_sha256")
        require(type(value) is int and value>=0,"usage_count_must_be_nonnegative_integer")
    return dict(counts)


def load_usage_snapshot(snapshot):
    require(isinstance(snapshot,dict) and "counts" in snapshot,"usage_snapshot_counts_required")
    require("schema" not in snapshot or snapshot["schema"]=="echoo-photo-usage-history-v1","invalid_usage_snapshot_schema")
    require("template_id" not in snapshot or snapshot["template_id"]=="daily.life","usage_snapshot_template_mismatch")
    for name in ("revision","generation_count"):
        require(name not in snapshot or (type(snapshot[name]) is int and snapshot[name]>=0),"invalid_usage_snapshot_metadata")
    return validate_usage_counts(snapshot["counts"])


class BalancedState(NamedTuple):
    all_count:int
    support_bits:int
    mandatory_bits:int
    usage_sum:int
    profile_cost:int
    priority_bits:int
    optimal_count:int
    value:tuple
    placement_cost:int=0


def balanced_joint_dp(candidates,edges,policy,rng,usages,profile_costs,priorities,prefer_center=False):
    """Count every path while independently retaining an optimal representative.

    Global support/count/intersection never inherit the optimized path's pruning.
    Same score includes a unique photo-set bitset, so reservoir ties vary only
    the safe slot assignment of that same set, not the set's selection weight.
    """
    empty=(0,0,0,0,0,0)
    dp={empty:BalancedState(1,0,0,0,0,0,1,((-1,-1,-1,-1),0,0))}
    peak,transitions=1,0
    for batch in similarity_batches(candidates):
        following=dp.copy()
        for index in batch:
            photo=candidates[index]
            for key,prefix in dp.items():
                if key[0]==15:continue
                for slot in sorted(edges[index]):
                    if key[0] & (1<<slot):continue
                    transitions+=1
                    new_key=(key[0]|(1<<slot),min(policy["standard_min_people"],key[1]+int(photo["people"] is True)),
                             key[2]|int(selection_front(photo)),key[3]|photo["scene_bits"],
                             key[4]|int(photo["owner_single_anchor"]),key[5]|int(photo["group_candidate"] is True))
                    assignment=list(prefix.value[0]);assignment[slot]=index
                    value=(tuple(assignment),prefix.value[1]+edges[index][slot]["fit_units"],
                           prefix.value[2]+round(photo["sharpness"]*SHARPNESS_PRECISION))
                    incoming=BalancedState(prefix.all_count,prefix.support_bits|(1<<index),prefix.mandatory_bits|(1<<index),
                        prefix.usage_sum+usages[index],prefix.profile_cost+profile_costs[index],
                        prefix.priority_bits+priorities[index],prefix.optimal_count,value,
                        prefix.placement_cost+(edges[index][slot].get("focus_distance_units",0) if prefer_center else 0))
                    old=following.get(new_key)
                    if old is None:
                        following[new_key]=incoming
                        continue
                    incoming_score=(incoming.usage_sum,incoming.profile_cost,-incoming.priority_bits,incoming.placement_cost)
                    old_score=(old.usage_sum,old.profile_cost,-old.priority_bits,old.placement_cost)
                    best=incoming if incoming_score<old_score else old
                    if incoming_score==old_score:
                        total=old.optimal_count+incoming.optimal_count
                        best=best._replace(optimal_count=total,value=incoming.value if rng.randrange(total)<incoming.optimal_count else old.value)
                    following[new_key]=best._replace(all_count=old.all_count+incoming.all_count,
                        support_bits=old.support_bits|incoming.support_bits,
                        mandatory_bits=old.mandatory_bits&incoming.mandatory_bits)
        dp=following;peak=max(peak,len(dp))
    return dp,{"algorithm":"exact_group_count_support_intersection_and_balanced_optimum_mask_dp_v1",
               "partial_states_peak":peak,"transitions_considered":transitions,
               "unique_candidates_considered":len(candidates)}


def choose_balanced_plan(candidates,policy,ranks,masks,layouts,make_edges,rng,usage_counts):
    """Exact current-round mean-usage balancing over the owner 4/3 band.

    Counts/support/mandatory are computed before fairness optimization. A photo
    priority is drawn once before any path RNG. Slot multiplicity never weights
    set choice. Actual fallback masks are counted independently.
    """
    order=list(range(len(candidates)));rng.shuffle(order)
    priorities=[0]*len(candidates)
    for rank,index in enumerate(order):priorities[index]=1<<rank
    cache={};searches=[];stages=[];zero=[0]*len(candidates);three_people_preference=False;two_people_preference=False

    def get(layout):
        cache_key=layout if layouts else 15
        if cache_key not in cache:
            edges,bad=make_edges(layouts[layout] if layouts else masks,layout if layouts else 15)
            dp,metrics=balanced_joint_dp(candidates,edges,policy,rng,zero,zero,zero)
            cache[cache_key]=(dp,edges,bad);searches.append(metrics)
        return cache[cache_key]

    def collect(owner,count):
        nonlocal three_people_preference,two_people_preference
        current=[]
        for layout in range(1,16):
            if bin(layout).count("1")!=count:continue
            dp,edges,bad=get(layout)
            for key,state in dp.items():
                if key[0]!=layout or bool(key[4])!=owner or (key[5] and not key[4]):continue
                if count==4 and key[1]<policy["standard_min_people"]:continue
                current.append({"key":key,"state":state,"layout":layout,"edges":edges,"infeasible":bad})
        raw_count=sum(record["state"].all_count for record in current)
        if owner and count==3 and any(record["key"][1]>=2 for record in current):
            current=[record for record in current if record["key"][1]>=2]
            three_people_preference=True
        applied_two = count==2 and any(record["key"][1]>=2 for record in current)
        if applied_two:
            current=[record for record in current if record["key"][1]>=2]
            two_people_preference=True
        stages.append({"owner_anchor_required":owner,"photo_count":count,
                       "two_clear_people_preference_applied":applied_two,
                       "feasible_assignment_count_before_three_people_preference":raw_count,
                       "feasible_assignment_count":sum(record["state"].all_count for record in current)})
        return current

    def front_filter(current):
        if policy["prefer_frontal"] and any(record["key"][2] for record in current):
            return [record for record in current if record["key"][2]]
        return current

    records=[];band="background_or_pending_background";before=0
    if candidates:
        # Front is preferred over the entire legal 4/3 band, not separately per
        # count. Layout ranks must not exclude a three-photo set without photo3.
        records=collect(True,4)+collect(True,3)
        if records:
            band="owner_four_or_three_fairness_band";before=sum(r["state"].all_count for r in records)
            records=front_filter(records)
        else:
            # Fairness alone never downgrades to two. These are genuine capacity
            # fallbacks only after neither owner four nor owner three is feasible.
            for owner,counts in ((True,(2,1)),(False,(4,3,2,1))):
                for count in counts:
                    current=collect(owner,count)
                    if not current:continue
                    before=sum(r["state"].all_count for r in current)
                    records=front_filter(current)
                    if count in ranks:
                        rank=min(ranks[count][r["layout"]] for r in records)
                        records=[r for r in records if ranks[count][r["layout"]]==rank]
                    band="owner_capacity_fallback" if owner else "ownerless_fixed_tier_preview"
                    break
                if records:break
    compatible=[{} for _ in candidates]
    for dp,edges,bad in cache.values():
        for index,options in enumerate(edges):compatible[index].update(options)
    support=0;mandatory=None
    for record in records:
        support |= record["state"].support_bits
        mandatory=record["state"].mandatory_bits if mandatory is None else mandatory&record["state"].mandatory_bits
    mandatory=mandatory or 0;mandatory_count=bin(mandatory).count("1")
    supported=[i for i in range(len(candidates)) if support&(1<<i)]
    optional=[i for i in supported if not mandatory&(1<<i)]
    usages=[usage_counts.get(photo["sha256"],0) for photo in candidates]
    values=sorted({usages[i] for i in optional});usage_rank={value:rank for rank,value in enumerate(values)}
    scoring_usage=[usages[i] if i in optional else 0 for i in range(len(candidates))]
    costs=[5**usage_rank[usages[i]] if i in optional else 0 for i in range(len(candidates))]
    total_paths=sum(record["state"].all_count for record in records)
    has_optional_plan=any(bin(r["key"][0]).count("1")>mandatory_count for r in records)
    optimization={};terminals=[]
    if records:
        for record in records:
            layout=record["layout"];cache_key=layout if layouts else 15
            if cache_key not in optimization:
                edges=[{slot:edge for slot,edge in row.items() if not layouts or layout&(1<<slot)} for row in record["edges"]]
                dp,metrics=balanced_joint_dp(candidates,edges,policy,rng,scoring_usage,costs,priorities)
                optimization[cache_key]=(dp,edges);searches.append(metrics)
            dp,edges=optimization[cache_key];state=dp[record["key"]]
            require(state.all_count==record["state"].all_count and state.support_bits==record["state"].support_bits
                    and state.mandatory_bits==record["state"].mandatory_bits,"balanced_count_pass_mismatch")
            n=bin(record["key"][0]).count("1");denominator=n-mandatory_count
            if denominator==0 and has_optional_plan:continue
            mean=Fraction(state.usage_sum,denominator) if denominator else Fraction(0)
            score=(mean,-n,state.profile_cost,-state.priority_bits)
            terminals.append((score,record,state,edges))
        best_score=min(item[0] for item in terminals)
        winners=[item for item in terminals if item[0]==best_score]
        before_placement=sum(item[2].optimal_count for item in winners)
        count=-best_score[1]
        if count in ranks:
            placement_rank=min(ranks[count][item[1]["layout"]] for item in winners)
            winners=[item for item in winners if ranks[count][item[1]["layout"]]==placement_rank]
        optimal_count=sum(item[2].optimal_count for item in winners);ticket=rng.randrange(optimal_count)
        for score,record,state,edges in winners:
            if ticket<state.optimal_count:break
            ticket-=state.optimal_count
        key,value,layout=record["key"],state.value,record["layout"]
        bad=[row for row in record["infeasible"] if layout&(1<<SLOTS.index(row["slot"]))]
        selected_nonforced_sum=state.usage_sum;profile_cost=state.profile_cost;mean=score[0]
    else:
        count,key,value,edges,bad,layout=0,(0,0,0,0,0,0),((-1,-1,-1,-1),0,0),compatible,[],0
        total_paths=1;optimal_count=before_placement=1;selected_nonforced_sum=profile_cost=0;mean=Fraction(0)
    chosen=[index for index in value[0] if index>=0]
    nonforced_chosen=[i for i in chosen if not mandatory&(1<<i)]
    usage_before={candidates[index]["sha256"]:usages[index] for index in chosen}
    selected_usage_sum=sum(usages[i] for i in chosen)
    support_total=sum(usages[i] for i in supported);support_square=sum(usages[i]**2 for i in supported);N=len(supported)
    tier=("owner_standard" if count==4 else "owner_fallback") if key[4] else ("ownerless_preview" if count else "background_or_pending_background")
    diagnostics={"algorithm":"two_pass_exact_group_hard_support_then_usage_balanced_mask_dp_v1",
        "objective":"min_mean_prior_usage_of_nonforced_selected_then_larger_tier_then_profile_then_photo_priority",
        "balance_band":band,"selected_tier":tier,"selected_layout_mask":layout,
        "owner_three_prefer_at_least_two_clear_people_applied":three_people_preference,
        "two_prefer_at_least_two_clear_people_applied":two_people_preference,
        "feasible_assignment_count_before_preferences":before if records else 1,
        "feasible_assignment_count":total_paths,"hard_feasible_assignment_count":total_paths,
        "feasible_count_scope":"owner_four_or_three_band_after_global_front_preference_before_fairness" if band=="owner_four_or_three_fairness_band" else "selected_capacity_tier_after_hard_preferences",
        "selected_tier_hard_feasible_assignment_count":sum(r["state"].all_count for r in records if bin(r["key"][0]).count("1")==count),
        "weighted_assignment_total":None,"terminal_state_count":len(records) if records else 1,
        "selected_photo_set_safe_assignment_count":optimal_count,
        "selected_photo_set_safe_assignment_count_before_placement_preferences":before_placement,
        "supported_candidate_count":N,"supported_candidate_sha256":[candidates[i]["sha256"] for i in supported],
        "mandatory_candidate_count":mandatory_count,
        "mandatory_candidate_sha256":[photo["sha256"] for i,photo in enumerate(candidates) if mandatory&(1<<i)],
        "mandatory_scope":"intersection_of_all_hard_feasible_plans_in_comparison_band",
        "mandatory_exception":"Common mandatory sources are excluded from fairness comparison but are still committed to usage history.",
        "all_mandatory_plan_ignored_when_optional_plan_exists":has_optional_plan,
        "selected_all_mandatory_exception":bool(count and not nonforced_chosen),
        "cover_compatible_unique_candidate_count":sum(bool(edge) for edge in compatible),
        "any_safe_slot_scope":"layouts_counted_for_hard_feasible_band_and_capacity_search",
        "usage_before_selected":usage_before,"usage_after_selected":{sha:value+1 for sha,value in usage_before.items()},
        "usage_before_supported":{candidates[i]["sha256"]:usages[i] for i in supported},
        "selected_usage_sum":selected_usage_sum,"selected_nonforced_usage_sum":selected_nonforced_sum,
        "selected_nonforced_count":len(nonforced_chosen),
        "mean_prior_usage_nonforced_selected":{"numerator":mean.numerator,"denominator":mean.denominator},
        "fairness_profile":sorted([usages[i] for i in nonforced_chosen],reverse=True),
        "selected_usage_profile_including_mandatory":sorted([usages[i] for i in chosen],reverse=True),
        "fairness_cost":profile_cost,"fairness_cost_base":5,"fairness_rank_values_low_to_high":values,
        "support_post_commit_variance_numerator":N*(support_square+2*selected_usage_sum+count)-(support_total+count)**2 if N else 0,
        "support_variance_denominator":N*N if N else 1,"post_commit_variance_is_diagnostic_not_cross_tier_objective":True,
        "photo_priority_sha256_low_to_high":[candidates[i]["sha256"] for i in order],
        "photo_set_tie_break":"once_per_photo_uniform_random_priority_bits_not_assignment_multiplicity",
        "safe_slot_tie_break":"preferred_layout_then_uniform_reservoir_within_selected_photo_set",
        "scene_weight_rule":"not_used_diagnostic_only","fit_sharpness_role":"diagnostic_only",
        "distribution_unit":"usage_balanced_photo_set_then_safe_slot_assignment",
        "usage_history_written_by_solver":False,"stages_checked":stages,"shortlist_limit":None,"finite_retries":0}
    metrics={"algorithm":diagnostics["algorithm"],"partial_states_peak":max([item["partial_states_peak"] for item in searches] or [1]),
             "transitions_considered":sum(item["transitions_considered"] for item in searches),
             "unique_candidates_considered":len(candidates),"layout_searches":len(cache),"optimization_passes":len(optimization)}
    return count,key,value,metrics,edges,bad,layout,diagnostics


def choose_ranked_plan(candidates,policy,ranks,masks,layouts,make_edges):
    edges,infeasible = make_edges(layouts.get(15,masks))
    count,key,value,metrics = joint_dp(candidates,edges,policy,ranks)
    searches = [metrics]
    selected_layout = 15 if count == 4 else None
    if layouts and (count < 4 or (not key[4] and any(photo["owner_single_anchor"] for photo in candidates))):
        # Hidden frames can reveal pixels. Recompute each smaller layout from the
        # whole candidate pool, rather than applying the full-layout mask forever.
        for target in (3,2,1):
            best = None
            for layout in range(1,16):
                if bin(layout).count("1") != target:
                    continue
                local_edges,local_bad = make_edges(layouts[layout],layout)
                n,k,v,m = joint_dp(candidates,local_edges,policy,ranks)
                searches.append(m)
                if n != target:
                    continue
                objective = (int(bool(k[4])),int(target==2 and k[1]>=2),k[2] if policy["prefer_frontal"] else 0,-ranks[target][k[0]],
                             bin(k[3]).count("1") if policy["prefer_scene_diversity"] else 0,v[1],v[2])
                stable = tuple(candidates[index]["id"] for index in v[0] if index >= 0)
                if best is None or objective > best[0] or (objective == best[0] and stable < best[1]):
                    best = (objective,stable,n,k,v,m,local_edges,local_bad,layout)
            if best is not None:
                # Keep searching smaller layouts for an anchor before accepting
                # an ownerless preview, including when the full layout had four.
                current_score = (int(bool(key[4])),count,int(count==2 and key[1]>=2),key[2] if policy["prefer_frontal"] else 0,
                                 -ranks[count][key[0]] if count in ranks else 0,
                                 bin(key[3]).count("1") if policy["prefer_scene_diversity"] else 0,value[1],value[2])
                candidate_score = (best[0][0],best[2])+best[0][1:]
                current_stable = tuple(candidates[index]["id"] for index in value[0] if index >= 0)
                if (candidate_score > current_score or (candidate_score == current_score and
                        (best[1] < current_stable or (best[1] == current_stable and selected_layout is None)))):
                    _,_,count,key,value,metrics,edges,infeasible,selected_layout = best
                if best[3][4]:
                    break
        if count == 0:
            selected_layout = 0
    metrics = dict(metrics,transitions_considered=sum(item["transitions_considered"] for item in searches),
                   partial_states_peak=max(item["partial_states_peak"] for item in searches),
                   layout_searches=len(searches))
    return count,key,value,metrics,edges,infeasible,selected_layout


def cycle_rotation_base(snapshot, history_generation, usage_counts, support_sha256):
    """Propose an immutable cycle base; only the caller commits real exposure.

    A failed render can persist this base without marking any selected source
    seen: seen is derived solely from actual usage > base, never from a plan.
    """
    require(isinstance(snapshot,dict),"invalid_rotation_state")
    require(type(history_generation) is int and history_generation>=0,"history_generation_required_for_cycle_rotation")
    keys={"schema","template_id","cycle_id","base_history_generation","base_counts"}
    if snapshot:
        require(set(snapshot)==keys and snapshot.get("schema")=="echoo-daily-rotation-cycle-v1"
                and snapshot.get("template_id")=="daily.life","invalid_rotation_state_schema")
        require(type(snapshot["cycle_id"]) is int and snapshot["cycle_id"]>=1,"invalid_rotation_cycle_id")
        require(type(snapshot["base_history_generation"]) is int and 0<=snapshot["base_history_generation"]<=history_generation,
                "rotation_base_history_generation_ahead_or_invalid")
        try:base=validate_usage_counts(snapshot["base_counts"])
        except SolverError:raise SolverError("invalid_rotation_base_counts")
        require(all(usage_counts.get(sha,0)>=count for sha,count in base.items()),"rotation_base_counts_ahead_of_history")
        cycle_id=snapshot["cycle_id"];base_generation=snapshot["base_history_generation"]
    else:
        base={};cycle_id=1;base_generation=history_generation
    base=dict(base);new_sources=sorted(sha for sha in support_sha256 if sha not in base)
    for sha in new_sources:base[sha]=usage_counts.get(sha,0)
    reset=bool(support_sha256) and all(usage_counts.get(sha,0)>base[sha] for sha in support_sha256)
    if reset:
        cycle_id+=1;base_generation=history_generation
        base={sha:usage_counts.get(sha,0) for sha in base}
    proposal={"schema":"echoo-daily-rotation-cycle-v1","template_id":"daily.life","cycle_id":cycle_id,
              "base_history_generation":base_generation,"base_counts":dict(sorted(base.items()))}
    seen={sha:usage_counts.get(sha,0)>base[sha] for sha in support_sha256}
    return {"enabled":True,"cycle_id":cycle_id,"history_generation":history_generation,
        "persistent_state_supplied":bool(snapshot),"explicit_empty_state_initialization":not bool(snapshot),
        "input_state_sha256":canonical_hash(snapshot),"proposed_state":proposal,"state_changed":proposal!=snapshot,
        "cycle_started":not bool(snapshot),"cycle_reset":reset,
        "cycle_reset_reason":"all_current_hard_stage_support_seen" if reset else None,
        "new_base_sha256":new_sources,"support_sha256":list(support_sha256),
        "seen_support_sha256":[sha for sha in support_sha256 if seen[sha]],
        "unseen_support_sha256":[sha for sha in support_sha256 if not seen[sha]],
        "seen_before_by_sha256":seen,"base_is_not_updated_for_selected_plans":True,
        "history_counts_unchanged_by_solver":True,"state_written_by_solver":False}


def choose_full_front_plan(candidates,policy,ranks,masks,layouts,make_edges,rng,usage_counts,
                           rotation_state=None,history_generation=None):
    """Full safe cardinality, conditional known face, then exact usage-profile fairness.

    The first pass counts all paths/support without optimal-representative
    pruning. The second pass minimizes an additive base-five rank cost, exactly
    equivalent to the selected usage vector sorted descending at fixed count.
    Photo priority selects a member set, never votes for its slot multiplicity.
    """
    zero=[0]*len(candidates);order=list(range(len(candidates)));rng.shuffle(order)
    priorities=[0]*len(candidates)
    for rank,index in enumerate(order):priorities[index]=1<<rank
    cache={};records=[];searches=[];geometry_support=0
    for layout in range(1,16):
        edges,bad=make_edges(layouts[layout] if layouts else masks,layout)
        dp,metrics=balanced_joint_dp(candidates,edges,policy,rng,zero,zero,zero)
        searches.append(metrics);cache[layout]=(edges,bad)
        for key,state in dp.items():
            if key[0]==layout:
                geometry_support|=state.support_bits
                records.append({"layout":layout,"key":key,"state":state,"edges":edges,"infeasible":bad})
    count=max((bin(record["key"][0]).count("1") for record in records),default=0)
    records=[record for record in records if bin(record["key"][0]).count("1")==count]
    before_front=sum(record["state"].all_count for record in records)
    same_count_front=any(record["key"][2] for record in records)
    if same_count_front:records=[record for record in records if record["key"][2]]
    support=0
    for record in records:support|=record["state"].support_bits
    supported=[i for i in range(len(candidates)) if support&(1<<i)]
    geometry_supported=[i for i in range(len(candidates)) if geometry_support&(1<<i)]
    usages=[usage_counts.get(row["sha256"],0) for row in candidates]
    cycle=(cycle_rotation_base(rotation_state,history_generation,usage_counts,[candidates[i]["sha256"] for i in supported])
           if rotation_state is not None else None)
    objective_usages=([int(cycle["seen_before_by_sha256"].get(row["sha256"],False)) for row in candidates]
                      if cycle is not None else usages)
    levels=sorted({objective_usages[i] for i in supported});rank={usage:i for i,usage in enumerate(levels)}
    costs=[5**rank[objective_usages[i]] if i in supported else 0 for i in range(len(candidates))]
    optimized={};terminals=[]
    for record in records:
        layout=record["layout"]
        if layout not in optimized:
            dp,metrics=balanced_joint_dp(candidates,record["edges"],policy,rng,zero,costs,priorities,prefer_center=True)
            optimized[layout]=dp;searches.append(metrics)
        state=optimized[layout][record["key"]]
        require((state.all_count,state.support_bits,state.mandatory_bits)==
                (record["state"].all_count,record["state"].support_bits,record["state"].mandatory_bits),
                "full_front_count_pass_mismatch")
        terminals.append((record,state))
    people_preferred=False;scene_preferred=False;best_scene_count=None
    if terminals:
        best_cost=min(state.profile_cost for record,state in terminals)
        winners=[item for item in terminals if item[1].profile_cost==best_cost]
        people_preferred=any(record["key"][1]>=2 for record,state in winners)
        if people_preferred:winners=[item for item in winners if item[0]["key"][1]>=2]
        if cycle is not None and policy["prefer_scene_diversity"]:
            best_scene_count=max(bin(record["key"][3]).count("1") for record,state in winners)
            winners=[item for item in winners if bin(item[0]["key"][3]).count("1")==best_scene_count]
            scene_preferred=True
        best_priority=max(state.priority_bits for record,state in winners)
        winners=[item for item in winners if item[1].priority_bits==best_priority]
        center_cost=min(state.placement_cost for record,state in winners)
        winners=[item for item in winners if item[1].placement_cost==center_cost]
        before_placement=sum(state.optimal_count for record,state in winners)
        if count in ranks:
            placement_rank=min(ranks[count][record["layout"]] for record,state in winners)
            winners=[item for item in winners if ranks[count][item[0]["layout"]]==placement_rank]
        safe_count=sum(state.optimal_count for record,state in winners);ticket=rng.randrange(safe_count)
        for record,state in winners:
            if ticket<state.optimal_count:break
            ticket-=state.optimal_count
        key,value,layout,edges,bad=record["key"],state.value,record["layout"],record["edges"],record["infeasible"]
    else:
        key,value,layout=(0,0,0,0,0,0),((-1,-1,-1,-1),0,0),0
        edges,bad=[{} for row in candidates],[];best_cost=center_cost=before_placement=safe_count=0
    chosen=[i for i in value[0] if i>=0]
    require(len(chosen)==count and (not same_count_front or key[2]),"full_front_hard_priority_violation")
    selected_before={candidates[i]["sha256"]:usages[i] for i in chosen}
    diagnostics={"algorithm":"two_pass_exact_group_max_cardinality_conditional_front_usage_profile_v1",
        "objective":"max_safe_count_then_required_same_count_clear_frontal_then_min_descending_usage_vector_then_two_people_then_photo_priority_then_safe_focus_center",
        "profile":DEFAULT_PROFILE,"owner_requirement_applied":False,"group_requires_owner":False,
        "max_feasible_photo_count":count,"same_count_front_feasible":bool(same_count_front),
        "conditional_front_required":bool(same_count_front),"front_selected":bool(key[2]),
        "front_required_cannot_be_disabled_by_prefer_frontal_false":True,
        "clear_front_definition":"people=true AND frontal=true AND portrait_quality.clear_person=true",
        "front_scope":"complete_joint_safe_plans_at_maximum_cardinality_only",
        "support_sha256":[candidates[i]["sha256"] for i in supported],
        "supported_candidate_sha256":[candidates[i]["sha256"] for i in supported],"supported_candidate_count":len(supported),
        "geometry_support_sha256":[candidates[i]["sha256"] for i in geometry_supported],
        "geometry_supported_candidate_count":len(geometry_supported),
        "eligible_candidate_sha256":[row["sha256"] for row in candidates],
        "eligible_but_unsupported_sha256":[row["sha256"] for i,row in enumerate(candidates) if i not in geometry_supported],
        "support_scope":"maximum_cardinality_after_conditional_clear_front_before_fairness",
        "scope":"all_complete_admitted_candidates_and_all_actual_layouts_no_shortlist",
        "selected_usage_before":selected_before,"usage_before_selected":selected_before,
        "usage_after_selected":{sha:usage+1 for sha,usage in selected_before.items()},
        "usage_before_supported":{candidates[i]["sha256"]:usages[i] for i in supported},
        "usage_vector_desc":sorted(selected_before.values(),reverse=True),
        "fairness_cost":best_cost,"fairness_cost_base":5,"fairness_rank_values_low_to_high":levels,
        "fairness_proof":"At fixed count <=4, base 5 exceeds the number of selected sources; the highest differing usage-rank digit dominates all lower digits, exactly ordering descending usage vectors.",
        "minimum_usage_not_a_cardinality_or_front_gate":True,"selected_tier_blocked":False,
        "lowest_usage":min((usages[i] for i in geometry_supported),default=None),
        "lowest_usage_candidate_sha256":[candidates[i]["sha256"] for i in geometry_supported if usages[i]==min((usages[j] for j in geometry_supported),default=None)],
        "two_people_soft_preference_applied_after_fairness":people_preferred,
        "selected_layout_mask":layout,"selected_photo_count":count,
        "feasible_assignment_count_before_front":before_front,
        "feasible_assignment_count":sum(record["state"].all_count for record in records),
        "weighted_assignment_total":None,"selected_photo_set_safe_assignment_count":safe_count,
        "selected_photo_set_safe_assignment_count_before_placement_preferences":before_placement,
        "selected_focus_distance_units":center_cost,
        "cover_compatible_unique_candidate_count":len(geometry_supported),"any_safe_slot_scope":"all_complete_actual_layout_plans",
        "photo_priority_sha256_low_to_high":[candidates[i]["sha256"] for i in order],
        "photo_set_tie_break":"once_per_source_random_priority_bits_no_quality_or_slot_votes",
        "safe_slot_tie_break":"minimum_focus_center_error_then_preferred_layout_then_uniform_safe_assignment",
        "scene_weight_rule":"not_used_diagnostic_only","fit_sharpness_role":"diagnostic_only",
        "usage_history_written_by_solver":False,"shortlist_limit":None,"finite_retries":0,
        "coverage_limit":"Maximal frame count and feasible same-count clear frontal have priority over usage balancing; source frequencies need not be equal, and no lowest-tier-only coverage guarantee is claimed."}
    if cycle is not None:
        selected_seen={candidates[i]["sha256"]:bool(objective_usages[i]) for i in chosen}
        cycle.update(selected_seen_before=selected_seen,selected_seen_count=sum(selected_seen.values()),
                     selected_unseen_count=sum(not value for value in selected_seen.values()),
                     scene_diversity_preference_applied=scene_preferred,
                     maximum_scene_count_at_preference_stage=best_scene_count)
        diagnostics.update(algorithm="two_pass_exact_group_max_count_front_cycle_unseen_then_scene_photo_priority_v1",
            objective="max_safe_count_then_required_same_count_clear_frontal_then_min_cycle_seen_count_then_two_people_then_scene_diversity_then_photo_priority_then_safe_focus_center",
            fairness_proof="At fixed maximal count, binary seen values with base-five rank costs exactly minimize the number already exposed in this cycle. Actual lifetime usage is diagnostic and is never reset or used to chase old debt.",
            fairness_uses_lifetime_count=False,cycle_rotation=cycle,
            scene_weight_rule="maximum_known_scene_union_after_cycle_seen_cost_and_two_people_no_quality_or_slot_votes",
            coverage_limit="Each turn maximizes feasible unseen members in the current maximum-count/front support. Mandatory front/geometry constraints may force within-cycle repeats; a cycle resets only after every current support source has real usage above its base. No strict equal exposure or universal semantic deduplication guarantee.")
    else:
        diagnostics.update(fairness_uses_lifetime_count=True,cycle_rotation={"enabled":False,
            "reason":"rotation_state_not_supplied_legacy_lifetime_diagnostic","persistent_state_supplied":False,
            "proposed_state":None,"state_changed":False})
    metrics={"algorithm":diagnostics["algorithm"],"partial_states_peak":max([m["partial_states_peak"] for m in searches] or [1]),
             "transitions_considered":sum(m["transitions_considered"] for m in searches),
             "unique_candidates_considered":len(candidates),"layout_searches":15,"optimization_passes":len(optimized)}
    return count,key,value,metrics,edges,bad,layout,diagnostics


def choose_rotation_plan(candidates,policy,ranks,masks,layouts,make_edges,rng,usage_counts):
    """Whole-pool support first; then ONLY its globally least-used SHA tier.

    Owner/group composition and quality scores never restrict or rank a plan.
    Visual-similarity groups and layout-specific safe cover remain hard. An
    unsupported photo is not called qualified; a blocked lowest tier is never
    filled using higher-usage companions or mislabeled confirmed-empty.
    """
    zero=[0]*len(candidates);order=list(range(len(candidates)));rng.shuffle(order)
    priority=[0]*len(candidates)
    for rank,index in enumerate(order):priority[index]=1<<rank
    cache={};full_records=[];searches=[]
    for layout in range(1,16):
        edges,bad=make_edges(layouts[layout] if layouts else masks,layout)
        dp,metrics=balanced_joint_dp(candidates,edges,policy,rng,zero,zero,zero)
        cache[layout]=(edges,bad);searches.append(metrics)
        for key,state in dp.items():
            if key[0]==layout:
                full_records.append((layout,key,state))
    support=0
    for layout,key,state in full_records:support|=state.support_bits
    supported=[i for i in range(len(candidates)) if support&(1<<i)]
    usages=[usage_counts.get(row["sha256"],0) for row in candidates]
    lowest=min((usages[i] for i in supported),default=None)
    tier={i for i in supported if usages[i]==lowest}
    records=[]
    for layout,(full_edges,bad) in cache.items():
        edges=[options if i in tier else {} for i,options in enumerate(full_edges)]
        dp,metrics=balanced_joint_dp(candidates,edges,policy,rng,zero,zero,priority)
        searches.append(metrics)
        for key,state in dp.items():
            if key[0]==layout:
                records.append({"layout":layout,"key":key,"state":state,"edges":edges,"infeasible":bad})
    count=max((bin(record["key"][0]).count("1") for record in records),default=0)
    records=[record for record in records if bin(record["key"][0]).count("1")==count]
    people_preferred=any(record["key"][1]>=2 for record in records)
    if people_preferred:records=[record for record in records if record["key"][1]>=2]
    front_preferred=policy["prefer_frontal"] and any(record["key"][2] for record in records)
    if front_preferred:records=[record for record in records if record["key"][2]]
    stage_count=sum(record["state"].all_count for record in records)
    if records:
        best_priority=max(record["state"].priority_bits for record in records)
        winners=[record for record in records if record["state"].priority_bits==best_priority]
        before_placement=sum(record["state"].optimal_count for record in winners)
        if count in ranks:
            placement_rank=min(ranks[count][record["layout"]] for record in winners)
            winners=[record for record in winners if ranks[count][record["layout"]]==placement_rank]
        optimal_count=sum(record["state"].optimal_count for record in winners)
        ticket=rng.randrange(optimal_count)
        for record in winners:
            if ticket<record["state"].optimal_count:break
            ticket-=record["state"].optimal_count
        key,value,layout=record["key"],record["state"].value,record["layout"]
        edges,bad=record["edges"],record["infeasible"]
    else:
        key,value,layout=(0,0,0,0,0,0),((-1,-1,-1,-1),0,0),0
        edges,bad=[{} for _ in candidates],[]
        before_placement=optimal_count=0
    chosen=[i for i in value[0] if i>=0]
    require(all(i in tier and usages[i]==lowest for i in chosen),"rotation_selected_above_lowest_usage")
    selected_before={candidates[i]["sha256"]:usages[i] for i in chosen}
    blocked=bool(supported) and not count
    diagnostics={
        "algorithm":"whole_pool_exact_layout_support_then_lowest_usage_group_mask_dp_v1",
        "objective":"global_lowest_prior_usage_only_then_max_photo_count_then_two_people_then_frontal_then_photo_priority",
        "profile":ROTATION_PROFILE,"owner_requirement_applied":False,"group_requires_owner":False,
        "scope":"all_complete_admitted_geometry_supported_source_sha256_before_person_or_face_preferences",
        "support_sha256":[candidates[i]["sha256"] for i in supported],
        "supported_candidate_sha256":[candidates[i]["sha256"] for i in supported],
        "supported_candidate_count":len(supported),
        "eligible_candidate_sha256":[row["sha256"] for row in candidates],
        "eligible_but_unsupported_sha256":[row["sha256"] for i,row in enumerate(candidates) if i not in supported],
        "lowest_usage":lowest,
        "lowest_usage_candidate_sha256":[candidates[i]["sha256"] for i in sorted(tier)],
        "lowest_usage_candidate_count":len(tier),
        "deferred_higher_usage_sha256":[candidates[i]["sha256"] for i in supported if i not in tier],
        "selected_usage_before":selected_before,"usage_before_selected":selected_before,
        "usage_after_selected":{sha:usage+1 for sha,usage in selected_before.items()},
        "usage_before_supported":{candidates[i]["sha256"]:usages[i] for i in supported},
        "selected_tier_blocked":blocked,
        "selected_only_global_lowest_usage":True,
        "used_once_before_reuse":not (any(usages[i]==0 for i in supported) and any(usages[i]>0 for i in chosen)),
        "used_once_before_reuse_scope":"current_supported_sources_S_not_unchecked_or_unsupported_original_files",
        "unseen_supported_count":sum(usages[i]==0 for i in supported),
        "selected_layout_mask":layout,"selected_photo_count":count,
        "two_people_soft_preference_applied":people_preferred,
        "clear_frontal_soft_preference_applied":bool(front_preferred),
        "full_support_feasible_assignment_count":sum(state.all_count for layout,key,state in full_records),
        "feasible_assignment_count":stage_count,"weighted_assignment_total":None,
        "selected_photo_set_safe_assignment_count":optimal_count,
        "selected_photo_set_safe_assignment_count_before_placement_preferences":before_placement,
        "cover_compatible_unique_candidate_count":len(supported),
        "any_safe_slot_scope":"participates_in_at_least_one_complete_actual_layout_plan",
        "photo_priority_sha256_low_to_high":[candidates[i]["sha256"] for i in order],
        "photo_set_tie_break":"once_per_photo_random_priority_bits_no_quality_or_slot_multiplicity_weight",
        "safe_slot_tie_break":"preferred_layout_then_uniform_reservoir_within_selected_photo_set",
        "scene_weight_rule":"not_used_diagnostic_only","fit_sharpness_role":"diagnostic_only",
        "usage_history_written_by_solver":False,"shortlist_limit":None,"finite_retries":0,
        "coverage_limit":"Fixed support is covered before reuse only when its current lowest tier has an independently safe actual layout; layout-dependent blockage is explicit. Dynamic evidence, new sources, rejected/unknown originals and failed uncommitted renders are outside that conditional coverage guarantee."}
    metrics={"algorithm":diagnostics["algorithm"],"partial_states_peak":max([m["partial_states_peak"] for m in searches] or [1]),
             "transitions_considered":sum(m["transitions_considered"] for m in searches),
             "unique_candidates_considered":len(candidates),"layout_searches":15,"optimization_passes":15}
    return count,key,value,metrics,edges,bad,layout,diagnostics


def rotation_result(evidence,candidates,skipped,similarity_check,policy,visibility,
                    count,key,value,metrics,edges,infeasible,layout,sampling,began,profile=ROTATION_PROFILE):
    assignments={}
    fields=("id","sha256","path","people","frontal","width","height","sharpness","scene_labels","protected_boxes",
            "unknown_scene_preference","scene_analysis_status","life_photo_admission","portrait_quality",
            "person_presentation_admission","scene_presentation_admission","capture_metadata_evidence","scene_source_facts","subject_focus","focus_regions","clear_frontal_confirmed","selection_front_eligible","subject_composition","composition","single_person_candidate",
            "group_candidate","owner_present","owner_single_anchor","visual_similarity_group")
    for slot,index in enumerate(value[0]):
        if index<0:continue
        assignments[SLOTS[slot]]={field:candidates[index][field] for field in fields}
        assignments[SLOTS[slot]].update({field:data for field,data in edges[index][slot].items() if field!="fit_units"})
        assignments[SLOTS[slot]]["slot_local_size"]=list(SIZES[slot])
    selected=list(assignments.values());group_ids=[row["visual_similarity_group"] for row in selected]
    require(len(group_ids)==len(set(group_ids)),"selected_visual_similarity_group_conflict")
    similarity_check.update(selected_group_ids=group_ids,selected_groups_unique=True,selected_group_count=len(group_ids))
    pending=sum(row["status"]=="pending" for row in skipped);errors=sum(row["status"]=="error" for row in skipped)
    blocked=sampling["selected_tier_blocked"]
    ready=bool(count) or (not blocked and not pending and not errors)
    status=("ready_standard" if count==4 else "ready_fallback") if count else (
        "provisional_rotation_tier_blocked" if blocked else ("provisional_fallback_pending_evidence" if pending else
        ("provisional_fallback_analysis_error" if errors else "ready_background")))
    reason=("rotation_tier_blocked_by_layout_dependency" if blocked else
            (("maximum_safe_count_conditional_front_usage_balanced" if profile==DEFAULT_PROFILE else "strict_lowest_usage_tier_selected")
             if count else ("confirmed_no_safely_composable_photos" if ready else "unresolved_candidate_evidence")))
    people_count=sum(row["people"] is True for row in selected)
    owner_count=sum(row["owner_present"] is True for row in selected)
    labels=sorted({label for row in selected for label in row["scene_labels"]})
    summary={"input_count":len(evidence["candidates"]),"unique_complete_candidates":len(candidates),
             "pending_count":pending,"error_count":errors,"rejected_count":sum(row["status"]=="rejected" for row in skipped),
             "owner_status":"not_required_"+profile,"owner_single_count":0,
             "owner_labelled_selected_count":owner_count,"group_count":sum(row["group_candidate"] is True for row in selected),
             "owner_single_candidates_with_any_slot":0,"known_front_candidates_with_any_slot":sum(
                 selection_front(row) and row["sha256"] in sampling["support_sha256"] for row in candidates),
             "unknown_scene_preference_count":sum(row["unknown_scene_preference"] for row in candidates),
             "fully_incompatible_count":len(sampling["eligible_but_unsupported_sha256"]),
             "unknown_people_selected_count":sum(row["people"] is None for row in selected),
             "unmapped_scene_labels":sorted({label for row in candidates for label in row["unmapped_scene_labels"]})}
    metrics.update(solver_seconds=time.perf_counter()-began,model_calls=0,photo_reads=0)
    result={"schema":"echoo-daily-joint-selection-v1","status":status,"decision_ready":ready,
        "selection_profile":profile,"selection_mode":"balanced","owner_status":"not_required_"+profile,
        "owner_requirement_applied":False,"tier_reason":reason,"intentional_three_with_feasible_four":False,
        "random_sampling":copy.deepcopy(sampling),"balanced_sampling":copy.deepcopy(sampling),
        "rotation_sampling":copy.deepcopy(sampling) if profile==ROTATION_PROFILE else None,
        "fairness_sampling":copy.deepcopy(sampling) if profile==DEFAULT_PROFILE else None,
        "visual_similarity_check":similarity_check,"policy":policy,"policy_sha256":canonical_hash(policy),
        "evidence_sha256":canonical_hash(evidence),"evidence_summary":summary,"skipped_candidates":skipped,
        "infeasible_edges":infeasible,"selected_visibility_layout":layout,
        "visibility_sha256":canonical_hash(visibility) if visibility is not None else None,
        "head_safety":copy.deepcopy(HEAD_SAFETY),"metrics":metrics,
        "automatic_identity_matching":False,"photos_read":False,"model_api_calls":0,
        "head_safety_guard":copy.deepcopy(HEAD_SAFETY),"static_visibility_checked":visibility is not None,
        "plan":{"tier":"standard" if count==4 else ("fallback" if count else "background"),
            "owner_requirement_applied":False,"owner_requirement_satisfied":True,
            "standard_requirements_satisfied":count==4 and ready,"photo_count":count,"show_slots":list(assignments),
            "hide_empty_frames":True,"assignments":assignments,"contains_only_cover":True,
            "comparison":{"people_count":people_count,"owner_single_count":0,"owner_labelled_selected_count":owner_count,
                "group_count":summary["group_count"],"owner_status":summary["owner_status"],
                "has_clear_frontal":any(selection_front(row) for row in selected),
                "scene_labels":labels,"scene_count":len(labels),
                "unknown_scene_preference_selected_count":sum(row["unknown_scene_preference"] for row in selected),
                "retained_source_fit_sum":value[1]/FIT_PRECISION,"technical_sharpness_sum":value[2]/SHARPNESS_PRECISION,
                "a3_semantic_score":"not_provided_not_invented","stable_ids_in_slot_order":[row["id"] for row in selected]},
            "ranking_order":["global_lowest_usage_supported_sources_only","maximum_joint_photo_count_in_this_tier",
                             "at_least_two_known_people_if_feasible","known_clear_frontal_if_feasible",
                             "photo_level_random_priority","preferred_layout_within_chosen_set","uniform_safe_slot_assignment"]},
        "limitations":["Only supplied complete admitted evidence and protected geometry determine support; unchecked, unknown, rejected and unsupported originals are not called qualified.",
            "Owner labels are diagnostic only; person composition and frontal unknowns are preserved and do not silently become confirmed facts.",
            "Whole-image similarity components conservatively prohibit all co-members, including transitive chains.",
            "Protected-region safety does not establish universally complete human/animal segmentation; inferred head geometry remains dependent on native evidence.",sampling["coverage_limit"]]}
    if profile==DEFAULT_PROFILE:
        result["plan"]["ranking_order"]=["maximum_complete_safe_photo_count","required_known_clear_front_if_same_count_feasible",
            "minimum_selected_usage_vector_sorted_descending","two_known_people_if_same_fairness_cost_feasible",
            "once_per_photo_random_priority","nearest_safe_subject_focus_assignment","preferred_layout_then_uniform_safe_tie"]
        result["rotation_state_proposal"]=copy.deepcopy(sampling["cycle_rotation"]["proposed_state"])
        if sampling["cycle_rotation"]["enabled"]:
            result["plan"]["ranking_order"]=["maximum_complete_safe_photo_count","required_known_clear_front_if_same_count_feasible",
                "minimum_sources_already_seen_in_current_cycle","two_known_people_if_same_cycle_cost_feasible",
                "maximum_known_scene_diversity_if_enabled","once_per_photo_random_priority",
                "nearest_safe_subject_focus_assignment","preferred_layout_then_uniform_safe_tie"]
    return result


def solve(evidence, config=None, visibility=None, mode="balanced", seed=None, usage_counts=None, profile=DEFAULT_PROFILE,
          rotation_state=None,history_generation=None):
    began = time.perf_counter()
    require(profile in PROFILES,"invalid_selection_profile")
    require(rotation_state is None or profile==DEFAULT_PROFILE,"rotation_state_only_supported_in_full_profile")
    require(profile == "legacy_owner" or mode == "balanced",profile+"_requires_balanced_mode")
    require(mode in ("balanced","random","ranked"),"invalid_selection_mode")
    require(mode == "balanced" or usage_counts is None,"usage_counts_only_supported_in_balanced_mode")
    usage_counts = validate_usage_counts(usage_counts if usage_counts is not None else {})
    require(seed is None or (type(seed) is int and 0 <= seed < 2**128),"seed_must_be_unsigned_128_bit_integer")
    require(mode != "ranked" or seed is None,"ranked_mode_does_not_use_seed")
    effective_seed = (secrets.randbits(128) if seed is None else seed) if mode in ("balanced","random") else None
    seed_source = ("system_entropy" if seed is None else "caller") if mode in ("balanced","random") else "not_applicable"
    policy,ranks = policy_from(config)
    masks = visibility_slots(visibility)
    candidates,skipped = prepare(evidence,policy,profile=profile)
    similarity_check = bind_visual_similarity(evidence,candidates)
    if mode in ("balanced","random"):
        candidates.sort(key=lambda row:row["sha256"])
    layouts = {}
    if visibility is not None and "layouts" in visibility:
        require(isinstance(visibility["layouts"],dict) and set(visibility["layouts"]) == {str(i) for i in range(1,16)},
                "invalid_visibility_layouts")
        for key,data in visibility["layouts"].items():
            require(isinstance(data,dict), "invalid_visibility_layout")
            active = tuple(alias for i,alias in enumerate(SLOTS) if int(key) & (1 << i))
            layouts[int(key)] = visibility_slots({"schema":visibility["schema"],"slots":data.get("slots")},active)

    def make_edges(current_masks, allowed=15):
        output,failures = [],[]
        for photo in candidates:
            options = {}
            for slot in range(4):
                if not allowed & (1 << slot):
                    continue
                edge = cover_edge(photo,slot,current_masks[SLOTS[slot]] if current_masks is not None else None)
                if edge is None:
                    failures.append({"id":photo["id"],"slot":SLOTS[slot],"reason":"protected_regions_cannot_fit_safe_visible_cover" if current_masks is not None else "protected_union_cannot_fit_cover_window"})
                else:
                    options[slot] = edge
            output.append(options)
        return output,failures

    if profile != "legacy_owner":
        chooser=choose_full_front_plan if profile==DEFAULT_PROFILE else choose_rotation_plan
        extra=({"rotation_state":rotation_state,"history_generation":history_generation} if profile==DEFAULT_PROFILE else {})
        count,key,value,metrics,edges,infeasible,selected_layout,sampling = chooser(
            candidates,policy,ranks,masks,layouts,make_edges,random.Random(effective_seed),usage_counts,**extra)
        sampling.update(mode=mode,seed=effective_seed,effective_seed=effective_seed,seed_decimal=str(effective_seed),seed_source=seed_source,
                        input_candidate_count=len(evidence["candidates"]),input_unique_count=len({row["sha256"] for row in evidence["candidates"]}),
                        eligible_unique_candidate_count=len(candidates),admitted_candidate_count=len(candidates),
                        any_safe_slot_candidate_count=sampling["supported_candidate_count"],uniform_over_photos=False)
        return rotation_result(evidence,candidates,skipped,similarity_check,policy,visibility,
            count,key,value,metrics,edges,infeasible,selected_layout,sampling,began,profile=profile)
    if mode == "balanced":
        count,key,value,metrics,edges,infeasible,selected_layout,sampling = choose_balanced_plan(
            candidates,policy,ranks,masks,layouts,make_edges,random.Random(effective_seed),usage_counts)
    elif mode == "random":
        count,key,value,metrics,edges,infeasible,selected_layout,sampling = choose_random_plan(
            candidates,policy,ranks,masks,layouts,make_edges,random.Random(effective_seed))
    else:
        count,key,value,metrics,edges,infeasible,selected_layout = choose_ranked_plan(
            candidates,policy,ranks,masks,layouts,make_edges)
        sampling = {"algorithm":"ranked_visual_similarity_group_slot_mask_dp","feasible_assignment_count":None,
                    "weighted_assignment_total":None,"terminal_state_count":None,
                    "supported_candidate_count":None,"supported_candidate_sha256":None,
                    "selected_tier":"ranked_plan","selected_layout_mask":selected_layout or key[0],
                    "cover_compatible_unique_candidate_count":sum(bool(edge) for edge in edges),
                    "scene_weight_rule":"ranked_scene_diversity_preference",
                    "fit_sharpness_role":"ranked_tiebreak"}
    sampling.update({"mode":mode,"seed":effective_seed,"seed_decimal":str(effective_seed) if effective_seed is not None else None,
                     "seed_source":seed_source,"input_candidate_count":len(evidence["candidates"]),
                     "input_unique_count":len({row["sha256"] for row in evidence["candidates"]}),
                     "eligible_unique_candidate_count":len(candidates),
                     "admitted_candidate_count":len(candidates),
                     "any_safe_slot_candidate_count":sampling["cover_compatible_unique_candidate_count"],
                     "scope":"all_eligible_unique_source_sha256_joint_candidate_slot_assignments",
                     "uniform_over_photos":False})
    assignments = {}
    for slot,index in enumerate(value[0]):
        if index < 0:
            continue
        photo,edge = candidates[index],edges[index][slot]
        assignments[SLOTS[slot]] = {k:photo[k] for k in ("id","sha256","path","people","frontal","width","height","sharpness","scene_labels","protected_boxes","unknown_scene_preference","scene_analysis_status",
            "life_photo_admission","portrait_quality","subject_composition","composition","single_person_candidate","group_candidate","owner_present","owner_single_anchor","visual_similarity_group")}
        assignments[SLOTS[slot]].update({k:v for k,v in edge.items() if k != "fit_units"})
        assignments[SLOTS[slot]]["slot_local_size"] = list(SIZES[slot])
    pending = sum(row["status"] == "pending" for row in skipped)
    errors = sum(row["status"] == "error" for row in skipped)
    selected = list(assignments.values())
    selected_group_ids = [row["visual_similarity_group"] for row in selected]
    require(len(set(selected_group_ids)) == len(selected_group_ids), "selected_visual_similarity_group_conflict")
    similarity_check.update(selected_group_ids=selected_group_ids,selected_groups_unique=True,
                            selected_group_count=len(selected_group_ids))
    anchor_count = sum(row["owner_single_anchor"] for row in selected)
    group_count = sum(row["group_candidate"] for row in selected)
    confirmed_zero = count == 0 and not (pending or errors) and not any(edges)
    # A caller's confirmed owner tag remains known even when that photo was
    # excluded by admission, incomplete analysis or crop geometry.
    owner_evidence = [row.get("owner_present") for row in evidence["candidates"]]
    owner_known_unavailable = any(value is True for value in owner_evidence) or all(value is False for value in owner_evidence)
    owner_status = ("owner_anchor_selected" if anchor_count else ("not_applicable_zero" if confirmed_zero else
                    ("owner_anchor_unavailable" if owner_known_unavailable else "owner_unknown")))
    intentional_three = (mode == "balanced" and count == 3 and bool(anchor_count)
                         and sampling.get("balance_band") == "owner_four_or_three_fairness_band"
                         and any(stage.get("owner_anchor_required") is True and stage.get("photo_count") == 4
                                 and stage.get("feasible_assignment_count",0)>0
                                 for stage in sampling.get("stages_checked",[])))
    # A user-authorized three-photo choice from a known feasible four-photo band
    # is not a capacity failure. Unselected unknowns stay in the evidence report.
    # Actual capacity fallbacks and any analysis error retain their prior state.
    ready = (bool(anchor_count) and (count == 4 or (intentional_three and errors == 0)
                                    or not (pending or errors))) or confirmed_zero
    tier_reason = ("intentional_balanced_three_with_known_feasible_four" if intentional_three else
                   ("standard_four" if count == 4 and anchor_count else ("capacity_fallback" if anchor_count else
                    ("ownerless_preview" if count else ("confirmed_no_usable_photos" if confirmed_zero else "pending_background_preview")))))
    sampling.update({"intentional_three_with_feasible_four":intentional_three,"tier_reason":tier_reason})
    status = ("ready_standard" if count == 4 else ("ready_background" if count == 0 else "ready_fallback"))
    if not ready:
        if not anchor_count and (count > 0 or (not pending and not errors)):
            status = "provisional_owner_requirement"
        else:
            status = "provisional_fallback_pending_evidence" if pending else "provisional_fallback_analysis_error"
    selected_scene_bits = key[3]
    labels = [label for i,label in enumerate(policy["scene_vocabulary"]) if selected_scene_bits & (1 << i)]
    result = {
        "schema":"echoo-daily-joint-selection-v1","status":status,"decision_ready":ready,"owner_status":owner_status,
        "tier_reason":tier_reason,"intentional_three_with_feasible_four":intentional_three,
        "selection_mode":mode,"selection_profile":profile,"random_sampling":sampling,
        "visual_similarity_check":similarity_check,
        "balanced_sampling":copy.deepcopy(sampling) if mode == "balanced" else None,
        "policy":policy,"policy_sha256":canonical_hash(policy),"evidence_sha256":canonical_hash(evidence),
        "plan":{"tier":("standard" if anchor_count else "provisional_standard") if count == 4 else ("background" if count == 0 else "fallback"),
                "owner_requirement_satisfied":bool(anchor_count) or confirmed_zero,
                "standard_requirements_satisfied":count == 4 and bool(anchor_count),
                "photo_count":count,"show_slots":list(assignments),"hide_empty_frames":True,
                "assignments":assignments,"contains_only_cover":True,
                "comparison":{"people_count":sum(row["people"] for row in selected),
                              "owner_single_count":anchor_count,"group_count":group_count,"owner_status":owner_status,
                              "has_clear_frontal":any(row["frontal"] for row in selected),
                              "scene_labels":labels,"scene_count":len(labels),
                              "unknown_scene_preference_selected_count":sum(row["unknown_scene_preference"] for row in selected),
                              "retained_source_fit_sum":value[1]/FIT_PRECISION,
                              "technical_sharpness_sum":value[2]/SHARPNESS_PRECISION,
                              "a3_semantic_score":"not_provided_not_invented",
                              "stable_ids_in_slot_order":[row["id"] for row in selected]},
                "ranking_order":["owner_single_anchor_before_ownerless_preview",
                                 "largest_feasible_tier_with_standard_people_hard_condition",
                                 "known_clear_frontal_if_feasible","preferred_fallback_slot_subset",
                                 "scene_union_diversity","protected_cover_retained_source_fit",
                                 "technical_sharpness_tie","stable_id_in_slot_order"]},
        "evidence_summary":{"input_count":len(evidence["candidates"]),"unique_complete_candidates":len(candidates),
                            "owner_single_count":anchor_count,"group_count":group_count,"owner_status":owner_status,
                            "owner_single_candidates_with_any_slot":sum(photo["owner_single_anchor"] and bool(option) for photo,option in zip(candidates,edges)),
                            "pending_count":pending,"error_count":errors,
                            "unknown_scene_preference_count":sum(row["unknown_scene_preference"] for row in candidates),
                            "fully_incompatible_count":sum(not option for option in edges),
                            "known_front_candidates_with_any_slot":sum(photo["frontal"] and bool(option) for photo,option in zip(candidates,edges)),
                            "unmapped_scene_labels":sorted({label for row in candidates for label in row["unmapped_scene_labels"]})},
        "skipped_candidates":skipped,"infeasible_edges":infeasible,
        "metrics":dict(metrics,solver_seconds=time.perf_counter()-began),
        "automatic_identity_matching":False,"photos_read":False,"model_api_calls":0,
        "head_safety_guard":HEAD_SAFETY,
        "static_visibility_checked":masks is not None,
        "visibility_sha256":canonical_hash(visibility) if visibility is not None else None,
        "selected_visibility_layout":selected_layout,
        "limitations":["Decisions depend on supplied automatic evidence; the solver does not infer facts from photos.",
                       "Scene taxonomy and cover retention are explicit proxies; no user A3 semantic score is invented."]}
    if mode == "balanced":
        result["plan"]["ranking_order"]=["owner_anchor_tier_before_ownerless_preview",
            "owner_four_or_three_band_with_standard_people_hard_condition",
            "known_clear_frontal_across_band_if_feasible",
            "minimum_mean_prior_usage_of_nonforced_selected",
            "larger_tier_on_equal_mean","minimum_descending_nonforced_usage_profile",
            "photo_level_random_priority","preferred_layout_within_chosen_set",
            "uniform_safe_slots_within_chosen_photo_set"]
        result["limitations"].append("Usage balancing minimizes current mean prior usage of nonforced members over the owner four/three comparison band, then prefers the larger tier. It does not promise globally optimal long-term balance or cross-tier variance. Common mandatory photos still recur. Scene/fit/sharpness and slot multiplicity do not weight photo-set choice.")
    elif mode == "random":
        result["plan"]["ranking_order"]=["owner_anchor_tier_before_ownerless_preview",
            "largest_feasible_photo_count_with_standard_people_hard_condition",
            "known_clear_frontal_if_feasible","preferred_fallback_slot_subset",
            "positive_scene_weighted_random_over_all_remaining_joint_assignments"]
        result["limitations"].append("Randomness is over feasible set-plus-slot assignments with positive scene weights; photos are not equiprobable. Fit and sharpness are reported diagnostics, not winner rankings.")
    return result


def unique_json(pairs):
    result = {}
    for key,value in pairs:
        require(key not in result,"duplicate_json_key")
        result[key] = value
    return result


def main():
    parser = argparse.ArgumentParser(description="Daily 全池联合选图/槽位/安全cover；只读JSON证据，不读照片")
    parser.add_argument("--input",required=True,help="echoo-daily-candidate-evidence-v1 JSON")
    parser.add_argument("--config",help="策略JSON；新默认先最大安全张数/同张数正脸强保，再均衡，cover-only")
    parser.add_argument("--visibility",help="从归档实际静态层导出的保守可见区域JSON")
    parser.add_argument("--mode",choices=("balanced","random","ranked"),default="balanced",help="非legacy profile仅balanced；random/ranked需显式legacy_owner")
    parser.add_argument("--profile",choices=PROFILES,default=DEFAULT_PROFILE,
                        help="缺省满框/同张数正脸/均衡；whole_album_rotation可回放旧最低层轮转，legacy_owner回放旧owner约束")
    parser.add_argument("--seed",type=int,help="balanced/random：可复现的0..2**128-1整数；缺省系统熵新seed")
    parser.add_argument("--usage-input",help="仅balanced：只读usage快照JSON，顶层counts以SHA记录非负整数")
    parser.add_argument("--rotation-input",help="生产fullprofile：只读周期base JSON；{}初始化，真实usage不清零")
    parser.add_argument("--history-generation",type=int,help="与周期base同锁读取的真实usage generation_count")
    parser.add_argument("--output",help="可选新JSON路径；拒绝覆盖已有文件，缺省stdout")
    args = parser.parse_args()
    evidence = json.loads(Path(args.input).read_text(encoding="utf-8"),object_pairs_hook=unique_json)
    config = (json.loads(Path(args.config).read_text(encoding="utf-8"),object_pairs_hook=unique_json) if args.config else None)
    visibility = json.loads(Path(args.visibility).read_text(encoding="utf-8"),object_pairs_hook=unique_json) if args.visibility else None
    usage = load_usage_snapshot(json.loads(Path(args.usage_input).read_text(encoding="utf-8"),object_pairs_hook=unique_json)) if args.usage_input else None
    rotation=json.loads(Path(args.rotation_input).read_text(encoding="utf-8"),object_pairs_hook=unique_json) if args.rotation_input else None
    result = solve(evidence,config,visibility,mode=args.mode,seed=args.seed,usage_counts=usage,profile=args.profile,
                   rotation_state=rotation,history_generation=args.history_generation)
    rendered = json.dumps(result,ensure_ascii=False,indent=2,allow_nan=False)+"\n"
    if args.output:
        with Path(args.output).open("x",encoding="utf-8") as stream:
            stream.write(rendered)
    else:
        sys.stdout.write(rendered)
    return 0 if result["decision_ready"] else 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (SolverError,OSError,ValueError,TypeError,KeyError,OverflowError) as error:
        category = str(error) if isinstance(error,SolverError) else type(error).__name__
        print(json.dumps({"status":"error","decision_ready":False,"error":{"category":category}},ensure_ascii=False),file=sys.stderr)
        sys.exit(1)
