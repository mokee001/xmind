"""Verify and install daily templates. Real display acceptance is a separate check."""

from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import struct
import subprocess
import tempfile
import time
import urllib.request
from zoneinfo import ZoneInfo

if __package__:
    from . import install_daily_extension as native, install_daily_three as daily, install_go_102 as go, install_petplanet as planet
else:
    import install_daily_extension as native, install_daily_three as daily, install_go_102 as go, install_petplanet as planet


COLOR = "colorwalk_model_1"
ABSTRACT = "cool_model_1"
TEMPLATES = {**native.OLD, **native.EXTENSIONS, **daily.TEMPLATES,
             go.ID: ("abstract", "ios-go"), planet.ID: ("pets", "ios-pet-planet")}
CONTRACT = native.CONTRACT
MODULES = {"backend/daily_abstract.py", "backend/daily_color_worker.py",
           "backend/daily_model.py", *native.MODULES, *daily.MODULES}
SELECTION = "http://127.0.0.1:8001"
CJK_FONT = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
REGISTRATION = ("# daily-templates-v1\n"
                "from .daily_template_routes import register as register_daily_templates\n"
                "register_daily_templates(sys.modules[__name__])\n").encode()


# Only migrate the known legacy assignment. The operator supplies the account
# and matching endpoint together, shared by all selection-service templates.
LEGACY_BASE_SHA256 = "dd081532dbab6fc53f892c50533bbba2203e7f1202342bac1cb7fa97c76c00df"
CONFIGURED_BASE = b'os.environ["ECHOO_QWEN_BASE_URL"] = os.getenv("QWEN_DECISION_BASE_URL") or "https://dashscope.aliyuncs.com/compatible-mode/v1"'


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def check_dependencies():
    # Exercise the lazy imports and native libraries without opening any photos.
    import numpy
    from fontTools.pens.boundsPen import BoundsPen
    from fontTools.pens.svgPathPen import SVGPathPen
    from fontTools.pens.transformPen import TransformPen
    from fontTools.svgLib.path import parse_path
    from PIL import Image, ImageCms, ImageFont

    numpy.asarray(Image.new("RGB", (1, 1)))
    ImageCms.createProfile("sRGB")
    parse_path("M0 0L1 1", TransformPen(BoundsPen(None), (1, 0, 0, 1, 0, 0)))
    SVGPathPen(None)
    ZoneInfo("Asia/Shanghai")
    if not Path(CJK_FONT).is_file():
        raise RuntimeError("Install Ubuntu fonts-noto-cjk before deploying daily templates")
    ImageFont.truetype(CJK_FONT, 16)


def checked_path(root, name):
    relative = Path(name)
    require(bool(relative.parts) and not relative.is_absolute() and ".." not in relative.parts
            and str(relative) == name, "invalid_bundle_path")
    path = root / relative
    require(path.resolve() == path, "symlink_in_release_path")
    return path


def check_native_packages(sources, app):
    # Use the same pinned ZIPs, full file inventories and service modules as
    # the incremental installer. Only inspect bytes already verified above.
    prefixes = tuple(native.base(t) + "/" for t in native.EXTENSIONS)
    files = {}
    for path, data in sources.items():
        name = path.relative_to(app).as_posix()
        if name in native.MODULES or name.startswith(prefixes):
            files[name] = data
    try:
        expected = native.validate(files, include_daily_album=True)
        for template, info in expected.items():
            prefix = native.base(template) + "/package/"
            if template == native.CHRISTMAS:
                design = native.christmas_release().DESIGN
                layout = json.loads(files[design + "layout.json"])
                require(layout["templateID"] == template and layout["version"] == info["packageVersion"]
                        and [layout["canvasWidth"], layout["canvasHeight"]] == info["canvas"]
                        and all(design + layout[key] in files
                                for key in ("calendarAsset", "yearAsset", "foregroundAsset")),
                        "christmas_source_mismatch")
                continue
            if template == native.PET:
                spec = json.loads(files[prefix + "manifest.json"])
                config = json.loads(files[prefix + "config/template.json"])
                require(spec["templateId"] == config["templateId"] == "pet-stare"
                        and spec["version"] == config["version"] == info["packageVersion"]
                        and config["canvas"] == {"width": 750, "height": 1334, "exportScale": 2, "overflow": "clip"},
                        "petshare_source_mismatch")
                continue
            config = json.loads(files[prefix + "config.json"])
            if template == native.STICKER:
                # This original handoff names the design people.sticker
                # and defines its canvas in the fixed background PNG.
                spec = json.loads(files[prefix + "交付清单.json"])["template"]
                require(spec["id"] == "people.sticker" and config["template"] == "sticker",
                        "sticker_source_mismatch")
                png = files[prefix + "assets/background.png"]
                require(png[:8] == b"\x89PNG\r\n\x1a\n" and png[12:16] == b"IHDR"
                        and len(png) >= 24, "invalid_sticker_background")
                canvas = list(struct.unpack(">II", png[16:24]))
            else:
                spec = json.loads(files[prefix + "package-manifest.json"])["template"]
                require(spec["id"] == config["id"] == template
                        and spec["theme"] == config["theme"] == info["theme"]
                        and info.get("title") == "颜色验证码", "grid_source_mismatch")
                canvas = config["canvas"]
            require(spec["version"] == config["version"] == info["packageVersion"]
                    and canvas == info["canvas"], "source_package_mismatch")
        return expected
    except (KeyError, TypeError) as exc:
        raise ValueError("incomplete_native_package") from exc


def read_bundle(bundle, app):
    bundle = Path(bundle).resolve()
    manifest = json.loads(checked_path(bundle, "daily-template-files.json").read_bytes())
    require(isinstance(manifest, dict) and MODULES <= manifest.keys(), "missing_daily_module")
    sources = {}
    for name, digest in manifest.items():
        require(name in MODULES or any(name.startswith(f"assets/templates/{t}/") for t in TEMPLATES),
                "invalid_bundle_path")
        data = checked_path(bundle, name).read_bytes()
        require(data and hashlib.sha256(data).hexdigest() == digest, "bundle_hash_mismatch")
        if name.endswith(".py"):
            compile(data, name, "exec")
        sources[checked_path(app, name)] = data

    expected = {}
    for template, (category, renderer) in native.OLD.items():
        base = Path("assets/templates") / template
        package = base / "package"
        info = json.loads(sources[app / base / "template.json"])
        descriptor = "MANIFEST.json" if template == COLOR else "Template/manifest.json"
        original = json.loads(sources[app / package / descriptor])
        version = original.get("version")
        require(isinstance(version, str) and version.strip() and info.get("packageVersion") == version
                and original.get("template" if template == COLOR else "id") == template
                and info.get("id") == template and info.get("contract") == CONTRACT
                and info.get("theme") == "daily" and info.get("category") == category
                and info.get("renderer") == renderer and info.get("canvas") == [1800, 2400]
                and re.fullmatch("[a-f0-9]{64}", info.get("sha256", "")), "source_package_mismatch")
        if template == COLOR:
            files = original["files"]
            require(isinstance(files, list) and files, "empty_color_manifest")
            for file in files:
                name = str(package / file["path"])
                require(name in manifest and manifest[name] == file["sha256"], "color_file_mismatch")
            layout = json.loads(sources[app / package / "design/layout.json"])
            require([layout["canvas"]["width"], layout["canvas"]["height"]] == info["canvas"],
                    "color_canvas_mismatch")
        else:
            require(original.get("canvas") == info["canvas"], "abstract_canvas_mismatch")
            for key in ("layout", "geometry", "selection", "analysisPrompt", "refinementPrompt",
                        "dateArt", "shoeFallback", "cloudProcessingRules"):
                name = original[key]
                require(Path(name).name == name and app / package / "Template" / name in sources,
                        "missing_abstract_asset")
        expected[template] = info
    expected.update(check_native_packages(sources, app))
    # Only descriptors and content hashes ship to the server. Artwork and fonts
    # are installed with PhotoReview in the signed App.
    prefixes = tuple(native.base(t) + "/" for t in daily.TEMPLATES)
    files = {path.relative_to(app).as_posix(): data for path, data in sources.items()}
    expected.update(daily.validate({k: v for k, v in files.items()
                                    if k in daily.MODULES or k.startswith(prefixes)}))
    # GO retains both pinned assets. The shared album module now belongs to
    # the newest release and must never be replaced with the GO-era module.
    go_assets = {k: v for k, v in files.items() if k.startswith(go.BASE)}
    require(set(go_assets) == {go.DESCRIPTOR, go.MANIFEST}, "unexpected_release_files")
    for name, data in go_assets.items():
        require(go.digest(data) == go.PINS[name], "unexpected_release_content:" + name)
    expected[go.ID] = json.loads(go_assets[go.DESCRIPTOR])
    expected[planet.ID] = planet.validate({k: v for k, v in files.items()
                                          if k == planet.ALBUM or k.startswith(planet.BASE)})
    return sources, expected


def check_catalog(catalog, expected):
    require(isinstance(catalog, dict) and catalog.get("contract") == CONTRACT, "catalog_contract")
    rows = catalog.get("templates")
    require(isinstance(rows, list) and len(rows) == len(TEMPLATES), "catalog_count")
    seen = set()
    for row in rows:
        template = row.get("id") if isinstance(row, dict) else None
        require(isinstance(template, str) and template in TEMPLATES and template not in seen, "catalog_id")
        seen.add(template)
        require(row.get("qualified") is True and row.get("readiness") == "ready"
                and row.get("available", True) is True, "template_not_ready: " + template)
        require((template not in (native.CHRISTMAS, native.GRID, go.ID, planet.ID, *daily.TEMPLATES)
                 or row.get("title") == expected[template]["title"])
                and (template not in (go.ID, planet.ID)
                     or row.get("assetManifestSHA256") == expected[template]["assetManifestSHA256"])
                and all(row.get(k) == expected[template][k] for k in
                    ("packageVersion", "sha256", "contract", "theme", "category", "renderer", "canvas"))
                and [row.get("width"), row.get("height")] == expected[template]["canvas"],
                "catalog_package_mismatch: " + template)


def fetch(path):
    url = SELECTION + path
    with urllib.request.urlopen(url, timeout=3) as response:
        require(response.status == 200 and response.geturl() == url, "unexpected_service_response")
        return json.load(response)


def health():
    status = fetch("/healthz")
    require(isinstance(status, dict) and status.get("status") == "ok", "selection_unhealthy")


def restart_and_wait(expected=None):
    subprocess.run(["systemctl", "restart", "photowall-selection"], check=True, timeout=90)
    for attempt in range(20):
        try:
            health()
            if expected is not None:
                check_catalog(fetch("/api/selection/daily-template/catalog"), expected)
            return
        except (OSError, ValueError):
            if attempt == 19:
                raise
            time.sleep(1)


# Model listing may succeed even when the workspace refuses completions.
# One synthetic batch per installation, never on a catalog read or health poll.
MODEL_PROBE = """
import json, os, sys, tempfile
from datetime import datetime, timezone
sys.path.insert(0, '/opt/photowall/pet-engine')
from backend import daily_model, daily_template_routes as routes
from echoo_gateway.models import QWEN_MODEL
from PIL import Image, ImageDraw
os.environ['DASHSCOPE_API_KEY'] = os.getenv('QWEN_DECISION_API_KEY', '')
os.environ['ECHOO_QWEN_BASE_URL'] = os.getenv('QWEN_DECISION_BASE_URL') or daily_model.CLASSIC
try:
    if daily_model.unavailable() is not None:
        raise RuntimeError('model_not_ready')
    folder = routes.ROOT / 'cool_model_1/package/Template'
    # Check the assembled output, not the designer's source SVG. The existing
    # iOS renderer rejects script and foreignObject before it starts WebKit.
    with tempfile.TemporaryDirectory() as job:
        svg = routes.abstract.compose(folder, job, {}, datetime.now(timezone.utc).isoformat())
        if '<svg' not in svg or '<script' in svg.lower() or '<foreignobject' in svg.lower():
            raise RuntimeError('incompatible_ios_composition')
    config = json.loads((folder / 'selection.json').read_text())
    if QWEN_MODEL != config['model']:
        raise RuntimeError('model_version_mismatch')
    images = []
    for i, color in enumerate(['orange', 'green', 'blue', 'red']):
        image = Image.new('RGB', (500, 500), '#efeff3')
        ImageDraw.Draw(image).ellipse((80, 30 + i*20, 420, 375), fill=color)
        images.append(image)
    facts = routes.indexed_analyses(images, (folder / 'analyze.txt').read_text())
    for fact in facts:
        routes.abstract.validate_analysis(fact)
except Exception as exc:
    print('MODEL_PROBE_FAILED', daily_model.reason(exc))
    sys.exit(1)
print('MODEL_PROBE_OK')
"""


def check_live_model(app):
    # Use the same environment files, in the same order, as the running unit.
    # Keep credentials out of the command line and the installer process.
    output = subprocess.run(["systemctl", "show", "photowall-selection", "--property=EnvironmentFiles",
                             "--value", "--no-pager"], capture_output=True, check=True, text=True, timeout=10).stdout
    files = re.findall(r"(/etc/[A-Za-z0-9_.-]+)\s+\(ignore_errors=(?:yes|no)\)", output)
    require(files == ["/etc/photowall-staging.env", "/etc/photowall-selection-model.env"],
            "unexpected_selection_environment")
    command = ["systemd-run", "--quiet", "--collect", "--pipe", "--wait", "-p", "User=photowall",
               "--working-directory=" + str(app)]
    for path in files:
        command.extend(["-p", "EnvironmentFile=" + path])
    command.extend([str(app.parent / "venv/bin/python"), "-B", "-c", MODEL_PROBE])
    result = subprocess.run(command, capture_output=True, text=True, timeout=185)
    require(result.returncode == 0 and result.stdout.strip() == "MODEL_PROBE_OK", "template_model_call_failed")


def replace_file(path, data, metadata=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temporary:
        temp = Path(temporary.name)
        try:
            temporary.write(data)
            temporary.flush()
            if metadata is not None:
                os.fchown(temporary.fileno(), metadata.st_uid, metadata.st_gid)
            os.fchmod(temporary.fileno(), stat.S_IMODE(metadata.st_mode) if metadata else 0o644)
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)


def install(bundle, app=Path("/opt/photowall/app")):
    app = Path(app).resolve()
    sources, expected = read_bundle(bundle, app)
    # This archive has the standalone route. On a scheduled host the
    # incremental release leaves the live scheduling hooks untouched.
    route = checked_path(app, native.ROUTES)
    require(not route.is_file() or planet.digest(route.read_bytes()) != planet.SCHEDULED_ROUTE,
            "scheduled_host_requires_incremental_release")
    check_dependencies()
    gateway = checked_path(app, "backend/selection_gateway.py")
    original = gateway.read_bytes()
    updated = original
    legacy = [line for line in original.splitlines() if hashlib.sha256(line).hexdigest() == LEGACY_BASE_SHA256]
    if legacy:
        require(len(legacy) == 1 and original.count(legacy[0]) == 1, "ambiguous_model_endpoint")
        updated = original.replace(legacy[0], CONFIGURED_BASE)
    if b"# daily-templates-v1" not in updated:
        updated += b"\n" + REGISTRATION
    require(updated.count(REGISTRATION) == 1, "unexpected_daily_registration")
    if updated != original:
        compile(updated, str(gateway), "exec")
        sources[gateway] = updated
    health()
    # Back up every overwritten file before the first live change.
    backup = app.parent / "releases" / ("daily-templates-" + datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ"))
    backup.mkdir(parents=True, mode=0o700)
    previous = {}
    for path in sources:
        previous[path] = path.stat() if path.exists() else None
        if previous[path] is not None:
            saved = backup / path.relative_to(app)
            saved.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, saved)
    (backup / "new-files.json").write_text(json.dumps([str(p.relative_to(app)) for p in sources if previous[p] is None]))
    replaced = []
    try:
        # Stage assets and dependencies first, then enable the native handlers
        # and finally any new daily route or gateway registration.
        last = {app / native.NATIVE: 1, app / native.ROUTES: 2, gateway: 3}
        for path in sorted(sources, key=lambda path: last.get(path, 0)):
            data = sources[path]
            replace_file(path, data, previous[path])
            replaced.append(path)
        require(all(path.read_bytes() == data for path, data in sources.items()), "post_write_mismatch")
        restart_and_wait(expected)
        check_live_model(app)
    except BaseException:
        print("DAILY_TEMPLATES_ROLLBACK", backup)
        for path in reversed(replaced):
            if previous[path] is None:
                path.unlink(missing_ok=True)
            else:
                replace_file(path, (backup / path.relative_to(app)).read_bytes(), previous[path])
        if replaced:
            restart_and_wait()
        raise
    print("DAILY_TEMPLATES_CATALOG_READY", backup)
    print("DISPLAY_ACCEPTANCE_PENDING: run verify_daily_displays.py with fresh device evidence")
    return backup


if __name__ == "__main__":
    import sys
    install(Path(sys.argv[1]))
