"""Check what the launcher's window self-test left behind."""

from __future__ import annotations

import json
import sys
from pathlib import Path

MENUS = ["Formade", "File", "Edit", "View", "Window", "Help"]
CAN_UNDO = {"undo": True, "redo": False}
CAN_REDO = {"undo": False, "redo": True}
REPLACE = {"saved": True, "keptAfterFailure": True, "failures": 1, "replaced": True}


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
    custom = result.get("custom") or {}
    if not custom.get("box"):
        found.append("the Box command was not found")
    if custom.get("menus") != MENUS:
        found.append(f"menu bar is {custom.get('menus')}, expected {MENUS}")
    for step, expected in (
        ("afterBox", CAN_UNDO),
        ("afterUndoKey", CAN_REDO),
        ("afterRedoKey", CAN_UNDO),
        ("afterUndoMenu", CAN_REDO),
        ("afterRedoMenu", CAN_UNDO),
    ):
        if custom.get(step) != expected:
            found.append(f"undo/redo state {step} is {custom.get(step)}, expected {expected}")
    if custom.get("textUndo") != {"value": "Untitled", "model": CAN_UNDO}:
        found.append(f"Edit > Undo in a text field gave {custom.get('textUndo')}")
    if custom.get("dialogs") != {"prompt": "typed", "refused": False, "accepted": True}:
        found.append(f"page dialogs gave {custom.get('dialogs')}")
    if custom.get("replace") != REPLACE:
        found.append(f"saving over an existing file gave {custom.get('replace')}, expected {REPLACE}")
    opened = custom.get("opened") or {}
    if opened.get("picked") != "download-Untitled.cadworkbench.json":
        found.append(f"Command-O did not hand the chosen file to the page: {opened}")
    resized = custom.get("resized") or {}
    if resized.get("window") != 1000 or not 0 < resized.get("canvas", 0) < 1000:
        found.append(f"the page did not follow the window size: {resized}")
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
        print(
            "PASS native window: page loaded, WebGL canvas, menu bar, undo/redo by keys and menu, "
            "page dialogs, save and STEP export written to disk, an existing file kept when a save fails "
            "and replaced when it succeeds, Command-O file chooser, window resize"
        )
    return 1 if found else 0


if __name__ == "__main__":
    raise SystemExit(main())
