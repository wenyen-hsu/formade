import copy
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_window_smoke  # noqa: E402

CAN_UNDO = {"undo": True, "redo": False}
CAN_REDO = {"undo": False, "redo": True}
FILES = ("download-Untitled.cadworkbench.json", "download-Untitled.step")
GOOD = {
    "webgl": True,
    "errors": [],
    "custom": {"menus": ["Formade", "File", "Edit", "View", "Window", "Help"], "box": True,
        "afterBox": CAN_UNDO, "afterUndoKey": CAN_REDO, "afterRedoKey": CAN_UNDO,
        "afterUndoMenu": CAN_REDO, "afterRedoMenu": CAN_UNDO,
        "textUndo": {"value": "Untitled", "model": CAN_UNDO},
        "dialogs": {"prompt": "typed", "refused": False, "accepted": True},
        "replace": {"saved": True, "keptAfterFailure": True, "failures": 1, "replaced": True},
        "race": {"held": True, "placed": True, "size": 5, "reasons": ["save.nameTaken"]},
        "lostWrite": {"held": True, "kept": True, "reasons": ["save.unknown"]},
        "fullDisk": {"kept": True, "reasons": ["save.diskFull"]},
        "escape": {"cancelled": True},
        "language": {"chinese": ["Formade", "檔案", "編輯", "顯示方式", "視窗", "輔助說明"],
                     "edit": ["復原 [z]", "重做 [z]"],
                     "english": ["Formade", "File", "Edit", "View", "Window", "Help"]},
        "opened": {"picked": "download-Untitled.cadworkbench.json"},
        "resized": {"window": 1000, "canvas": 752}},
}


class WindowSmokeCheckTests(unittest.TestCase):
    def problems(self, result: dict, files: tuple[str, ...] = FILES, racer: str | None = "RACER",
                 log: str | None = "Saved download-Untitled.cadworkbench.json.\n") -> list[str]:
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "result.json").write_text(json.dumps(result), encoding="utf-8")
            for name in files:
                (folder / name).write_text("data", encoding="utf-8")
            if log is not None:
                (folder / "launcher.log").write_text(log, encoding="utf-8")
            if racer is not None:
                (folder / "download-race.cadworkbench.json").write_text(racer, encoding="utf-8")
            return check_window_smoke.problems(folder)

    def test_complete_run_has_no_problems(self):
        self.assertEqual(self.problems(GOOD), [])

    def test_missing_export_and_page_error_are_reported(self):
        result = copy.deepcopy(GOOD)
        result["errors"] = ["boom"]
        found = self.problems(result, FILES[:1])
        self.assertEqual(len(found), 2)
        self.assertIn("download-Untitled.step was not saved", found)

    def test_each_broken_native_path_is_reported(self):
        broken = {
            "menus": ["Formade", "Edit", "View", "Window"],
            "afterUndoKey": CAN_UNDO,
            "afterRedoMenu": CAN_REDO,
            "textUndo": {"value": "Smoke", "model": CAN_UNDO},
            "dialogs": {"prompt": "default", "refused": True, "accepted": True},
            "replace": {"saved": True, "keptAfterFailure": False, "failures": 1, "replaced": True},
            "race": {"held": True, "placed": True, "size": 900, "reasons": []},
            "lostWrite": {"held": True, "kept": False, "reasons": ["save.unknown"]},
            "fullDisk": {"kept": True, "reasons": ["save.unknown"]},
            "escape": {"cancelled": False},
            "language": {"chinese": ["Formade", "File", "Edit", "View", "Window", "Help"], "edit": [], "english": []},
            "opened": {"picked": None},
            "resized": {"window": 1440, "canvas": 1192},
        }
        for key, value in broken.items():
            with self.subTest(key=key):
                result = copy.deepcopy(GOOD)
                result["custom"][key] = value
                self.assertEqual(len(self.problems(result)), 1)

    def test_overwritten_racer_file_is_reported(self):
        self.assertEqual(len(self.problems(GOOD, racer="{}")), 1)
        self.assertEqual(len(self.problems(GOOD, racer=None)), 1)

    def test_log_outside_the_results_is_reported(self):
        self.assertEqual(len(self.problems(GOOD, log=None)), 1)
        self.assertEqual(len(self.problems(GOOD, log="Formade started.\n")), 1)

    def test_missing_result_is_reported(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(len(check_window_smoke.problems(Path(tmp))), 1)


if __name__ == "__main__":
    unittest.main()
