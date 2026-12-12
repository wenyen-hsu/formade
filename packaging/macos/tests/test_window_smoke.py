import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_window_smoke  # noqa: E402


class WindowSmokeCheckTests(unittest.TestCase):
    def write(self, folder: Path, result: dict, files: tuple[str, ...]) -> None:
        (folder / "result.json").write_text(json.dumps(result), encoding="utf-8")
        for name in files:
            (folder / name).write_text("data", encoding="utf-8")

    def test_complete_run_has_no_problems(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            self.write(folder, {"webgl": True, "errors": [], "custom": {"box": True}},
                       ("download-Untitled.cadworkbench.json", "download-Untitled.step"))
            self.assertEqual(check_window_smoke.problems(folder), [])

    def test_missing_export_and_page_error_are_reported(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            self.write(folder, {"webgl": True, "errors": ["boom"], "custom": {"box": True}},
                       ("download-Untitled.cadworkbench.json",))
            found = check_window_smoke.problems(folder)
            self.assertEqual(len(found), 2)
            self.assertIn("download-Untitled.step was not saved", found)

    def test_missing_result_is_reported(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(len(check_window_smoke.problems(Path(tmp))), 1)


if __name__ == "__main__":
    unittest.main()
