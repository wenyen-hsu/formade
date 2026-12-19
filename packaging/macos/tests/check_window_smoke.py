"""Check what the launcher's window self-test left behind."""

from __future__ import annotations

import json
import sys
from pathlib import Path

MENUS = ["Formade", "File", "Edit", "View", "Window", "Help"]
CAN_UNDO = {"undo": True, "redo": False}
CAN_REDO = {"undo": False, "redo": True}
REPLACE = {"saved": True, "keptAfterFailure": True, "failures": 1, "replaced": True}
RACE = {"held": True, "placed": True, "size": 5, "reasons": ["save.nameTaken"]}
LOST_WRITE = {"held": True, "kept": True, "reasons": ["save.unknown"]}
LANGUAGE = {
    "chinese": ["Formade", "檔案", "編輯", "顯示方式", "視窗", "輔助說明"],
    "edit": ["復原 [z]", "重做 [z]"],
    "english": MENUS,
}
FULL_DISK = {"kept": True, "reasons": ["save.diskFull"]}
RACER_FILE = "download-race.cadworkbench.json"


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
    if custom.get("race") != RACE:
        found.append(f"a file appearing under the new name during a save gave {custom.get('race')}, expected {RACE}")
    try:
        racer = (folder / RACER_FILE).read_text(encoding="utf-8")
    except OSError as exc:
        racer = f"unreadable: {exc}"
    if racer != "RACER":
        found.append(f"the file that appeared during the save was not kept: {racer[:80]!r}")
    if custom.get("lostWrite") != LOST_WRITE:
        found.append(f"losing the written file before the swap gave {custom.get('lostWrite')}, expected {LOST_WRITE}")
    if custom.get("fullDisk") != FULL_DISK:
        found.append(f"a save failing on a full disk gave {custom.get('fullDisk')}, expected {FULL_DISK}")
    if custom.get("escape") != {"cancelled": True}:
        found.append(f"Escape on a confirm sheet with Chinese buttons gave {custom.get('escape')}")
    try:
        log = (folder / "launcher.log").read_text(encoding="utf-8")
    except OSError as exc:
        log = f"unreadable: {exc}"
    if "Saved download-Untitled.cadworkbench.json" not in log:
        found.append(f"the self-test's own launcher.log does not record the save: {log[-120:]!r}")
    if custom.get("language") != LANGUAGE:
        found.append(f"switching the language gave menus {custom.get('language')}, expected {LANGUAGE}")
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
            "and replaced when it succeeds, a file appearing under a new name kept, a lost write reported, "
            "a full disk named, Escape cancelling in Chinese, the log kept with the results, "
            "menus following the language, Command-O file chooser, window resize"
        )
    return 1 if found else 0


if __name__ == "__main__":
    raise SystemExit(main())
