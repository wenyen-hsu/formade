# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.3] - 2026-12-21

### Changed

- The window check in `validate_bundle.sh` also fails a save with next to no room left and expects the alert to name the full disk, and presses Escape on a confirm sheet while the buttons are in Chinese and expects it to cancel.
- A window self-test run writes its launcher log into its own results folder instead of `~/Library/Logs/Formade/launcher.log`.

## [0.2.2] - 2026-12-15

### Added

- The macOS app's menu bar, its alerts and the text shown while it starts now follow the workbench language (English or Traditional Chinese). They switch as soon as the language is changed in the workbench, and use the saved language from the start on the next launch. Panels that macOS itself provides, such as the save and open dialogs, keep following the system language.

### Changed

- When saving or exporting fails, the alert now says what went wrong in plain words: the disk is full, the folder is no longer available, there is no permission to write there, or a file with the same name appeared during the save. Before, it showed the system's error code (`NSURLErrorDomain error -999`).
- The window check in `validate_bundle.sh` also stops a save between writing and putting the file in place, twice: once a file is put under the newly chosen name, which must survive, and once the written file is removed, where the existing file must stay unchanged. It also switches the language and checks that the menu bar follows.
- The released disk image now carries a notarization ticket on the app inside it as well as on the disk image, so the app can be verified without a network connection wherever it is copied from.

## [0.2.1] - 2026-12-14

### Fixed

- Saving or exporting over an existing file from the macOS app window no longer deletes the old file first. The new file is written to a temporary place and swapped in only after the write succeeds, so a failed save (disk full, a disconnected drive) leaves the existing file as it was. A file that another program puts under a newly chosen name while the save is still being written is not overwritten either; the save reports an error instead. In 0.2.0 the old file was removed before the write began and was not restored when the write failed.

### Changed

- The window check in `validate_bundle.sh` also saves over an existing file twice: once with a write that is made to fail, where the old file must stay unchanged, and once normally, where it must be replaced.
- The window check sends its key presses as the system would build them. Before, its Shift-Command-Z was taken for Command-Z by the menu bar whenever the app window was not in front, which made the check fail now and then; real key presses were never affected.

## [0.2.0] - 2026-12-13

### Changed

- The macOS app now shows the workbench in its own window instead of opening the default browser. The window has the usual Mac menus (File, Edit, View, Window, Help), full screen, and remembers its size and position.
- Saving a document or exporting a file from the app window asks where to put it with the standard save dialog; opening a file uses the standard open dialog.
- Closing the window quits the app and stops its backend.

### Added

- File menu with Open (Command-O), Open STEP (Shift-Command-O), Import Mesh, Save (Command-S), Export STEP (Shift-Command-E), Export STL and Export USD. Each does what the matching button in the workbench does.
- Edit > Undo and Redo act on the model, or on the text being typed when a field has the focus. Command-Z and Shift-Command-Z keep working as before.
- Help menu with a link to the project page and Show Log in Finder.
- View > Open in Browser opens the same workbench in the default browser.
- `validate_bundle.sh` starts the built app window once and checks that the page loads with a WebGL canvas, that the menu bar is complete, that undo and redo work from the keyboard and from the Edit menu, that page dialogs answer, that a document save and a STEP export reach the disk, that Command-O hands the chosen file to the page, and that the page follows the window size. The run takes about half a minute. Set `FORMADE_SKIP_WINDOW_SMOKE=1` to skip it on a machine without a display.

## [0.1.1] - 2026-12-12

### Added

- App icon for the macOS app: a low-poly schnauzer head, the Formade mascot.
- Browser tab icon for the workbench page, served at `/favicon.ico` and under `/static/`.

## [0.1.0] - 2026-12-12

First public build of the macOS app, published on the Releases page.

### Changed

- The macOS app is now named Formade. This covers the app and disk image, its bundle identifier (`com.wenyenhsu.formade`), its folders under `~/Library/Application Support` and `~/Library/Logs`, and the MCP server name in the connection guide (`formade`).
- On first start the app moves an existing `~/Library/Application Support/3D Modeling Tool` folder to `Formade`, so preferences and the last saved document carry over. An existing `Formade` folder is never overwritten.
- Document and session files keep their existing format identifiers and the `.cadworkbench.json` extension, so earlier files still open.

First changelog entry. It records the design-modeling v3 state already on `main` (tested 2026-11-24). It does not add modeling features.

### Added

- Script solids through `scripts/phase0/safe.py`, on pinned `usd-brep` 1.0.0, with OCCT when that kernel cannot do the operation. Covered operations include primitives, extrude, revolve, sweep presets, loft, booleans, mirror, fillet, chamfer, shell, planar cut, move, press/pull, hole, rectangular and circular patterns, and STEP/STL round-trip.
- Browser viewer in `scripts/phase1/viewer.py`: sketch and 2D constraints, timeline replay, document parameters, work planes, axes, and points, and open-chain joints (UsdPhysics prims, Pinocchio forward kinematics).
- Checks: `scripts/phase0/harness.py` and `scripts/phase1/viewer.py --check`.
- Hands-on notes and stills in `docs/v3-test-report.md` and `media/v3-test/`.

### Also in 0.1.0 (merged 2026-12-11)

#### Added

- Cylinder button in the Create toolbar, next to Box and Sphere (#81).
- CI now runs the 27 browserless UI test files (#82) and the six browser-driven test files, one job per file (#83, #84).

#### Fixed

- Resetting a session now clears the filtered selection; the enabled selection filters are kept (#85).
- The browser-driven tests pass on macOS as well as Linux. The fixes are in the test drivers only (#86).
- Twelve UI unit tests that had been failing unnoticed because CI did not run them (#82).

#### Changed

- `requirements.txt` pins `cadquery-ocp-novtk==7.9.3.1.1` and `ezdxf==1.4.3`, so one install command covers the kernel fallback and DXF (#80).

### Not in this tree

Contact, PhysX, FEA, sheet metal, CAM, drawings, and Fusion `.f3d`. See `docs/next-plan.md`.
