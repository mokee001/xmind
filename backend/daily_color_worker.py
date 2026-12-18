"""Run the supplied Colorwalk engine on Linux with iPhone-produced evidence."""

import json
from pathlib import Path
import sys


def main(job_dir, package_dir):
    job_dir, package_dir = Path(job_dir).resolve(), Path(package_dir).resolve()
    # The delivered modules use local absolute imports. Isolate them in this
    # process so their `engine` cannot replace the server's legacy engine.
    sys.path.insert(0, str(package_dir))
    from photo_engine import run_engine, compose_current_run
    from color_reference import match_color

    records = json.loads((job_dir / "color-records.json").read_text())
    layout = json.loads((package_dir / "design/layout.json").read_text())
    layout["asset_root"] = str(package_dir)
    options = json.loads((package_dir / "config.json").read_text())
    # Supply a Linux CJK font for the delivered Chinese empty-state label.
    # macOS keeps the package's own native font discovery.
    cjk_font = Path("/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc")
    if cjk_font.is_file():
        options["font_path"] = str(cjk_font)
    options.update(run_id=job_dir.name, input_has_pending=False)
    report = run_engine(records, layout, job_dir / "render", theme="auto", options=options)
    if report["status"] not in ("rendered", "background", "empty", "fallback"):
        # Delivered fallback revisions use their own successful status names.
        if not (job_dir / "render/selection.json").is_file():
            raise RuntimeError("color_selection_incomplete")
        if report.get("pending") or str(report["status"]).startswith(("pending", "incomplete", "failed")):
            raise RuntimeError("color_selection_incomplete")
    reference = match_color(report["representative_hex"], package_dir / "data") if report.get("representative_hex") else None
    result = compose_current_run(job_dir / "render", pantone_reference=reference)
    source = Path(result.get("composition_path", result.get("path", job_dir / "render/composition.png")))
    if not source.is_absolute():
        source = job_dir / "render" / source
    (job_dir / "artwork.png").write_bytes(source.read_bytes())


if __name__ == "__main__":
    main(*sys.argv[1:])
