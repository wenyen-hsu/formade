"""Check what the launcher's window self-test left behind."""

from __future__ import annotations

import json
import sys
from pathlib import Path


def problems(folder: Path) -> list[str]:
    try:
        result = json.loads((folder / "result.json").read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        return [f"no readable result.json: {exc}"]
    found = []
    if result.get("probe_error"):
        found.append(f"window probe failed: {result['probe_error']}")
    if not result.get("webgl"):
        found.append("the 3D canvas has no WebGL context")
    if result.get("errors"):
        found.append(f"page errors: {result['errors']}")
    if not (result.get("custom") or {}).get("box"):
        found.append("the Box command was not found")
    for name in ("download-Untitled.cadworkbench.json", "download-Untitled.step"):
        saved = folder / name
        if not saved.is_file() or saved.stat().st_size == 0:
            found.append(f"{name} was not saved")
    return found


def main() -> int:
    found = problems(Path(sys.argv[1]))
    for line in found:
        print(f"FAIL window smoke: {line}")
    if not found:
        print("PASS native window: page loaded, WebGL canvas, document save and STEP export written to disk")
    return 1 if found else 0


if __name__ == "__main__":
    raise SystemExit(main())
