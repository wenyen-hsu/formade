// Runs inside the app window when the launcher is started with FORMADE_UI_SELFTEST.
// It drives the window the way a person does where that works without the window being in front:
// real key events and menu items go through AppKit, and saved files land in the self-test folder.
const native = (message) => window.webkit.messageHandlers.formadeSelfTest.postMessage(message);
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const byId = (id) => document.getElementById(id);
const history = () => ({ undo: !byId("undo").disabled, redo: !byId("redo").disabled });
// Waits until the undo and redo buttons reach the given state, at most ten seconds, then lets the page settle.
const settled = async (undo, redo) => {
  const deadline = Date.now() + 10000;
  while (Date.now() < deadline && !(history().undo === undo && history().redo === redo)) await wait(100);
  await wait(400);
  return history();
};
const key = (character, code, modifiers) => native({ cmd: "key", key: character, code, modifiers });
const folder = await native({ cmd: "directory" });
// The menu bar follows the workbench language; waits until its second menu carries the given title.
const menuTitles = async (second) => {
  const deadline = Date.now() + 5000;
  let menus = await native({ cmd: "menus" });
  while (Date.now() < deadline && menus[1].title !== second) {
    await wait(100);
    menus = await native({ cmd: "menus" });
  }
  return menus;
};
window.WorkbenchUI.setLocale("en");
const result = { menus: (await menuTitles("File")).map((menu) => menu.title) };

const box = document.querySelector('button[data-op="box"]');
if (box) box.click();
result.box = !!box;
result.afterBox = await settled(true, false);

// Command-Z and Shift-Command-Z must reach the page even though the Edit menu owns the same shortcuts.
await key("z", 6, ["command"]);
result.afterUndoKey = await settled(false, true);
await key("z", 6, ["command", "shift"]);
result.afterRedoKey = await settled(true, false);
await native({ cmd: "menu", path: ["Edit", "Undo"] });
result.afterUndoMenu = await settled(false, true);
await native({ cmd: "menu", path: ["Edit", "Redo"] });
result.afterRedoMenu = await settled(true, false);

// In a text field the same menu items undo the typing and leave the model alone.
const name = byId("document-name");
name.focus();
name.select();
document.execCommand("insertText", false, "Smoke");
await native({ cmd: "menu", path: ["Edit", "Undo"] });
await wait(600);
result.textUndo = { value: name.value, model: history() };
name.blur();

await native({ cmd: "prompts", answers: ["typed"] });
const prompted = window.prompt("prompt", "default");
await native({ cmd: "refuseNextConfirm" });
result.dialogs = { prompt: prompted, refused: window.confirm("refuse"), accepted: window.confirm("accept") };

await native({ cmd: "menu", path: ["File", "Save…"] });
await wait(2500);
await key("e", 14, ["command", "shift"]);
await wait(4000);

// Saving over an existing file: a write that fails must leave the old file alone, and a good one replaces it.
const savedInfo = () => native({ cmd: "fileInfo", path: folder + "/download-Untitled.cadworkbench.json" });
const firstSave = await savedInfo();
await native({ cmd: "failNextSave" });
await native({ cmd: "menu", path: ["File", "Save…"] });
await wait(2500);
const afterFailedSave = await savedInfo();
const failedSaves = (await native({ cmd: "dialogs" })).filter((dialog) => dialog.kind === "save failed").length;
await native({ cmd: "menu", path: ["File", "Save…"] });
await wait(2500);
const secondSave = await savedInfo();
result.replace = {
  saved: firstSave.size > 0,
  keptAfterFailure: afterFailedSave.size === firstSave.size && afterFailedSave.modified === firstSave.modified,
  failures: failedSaves,
  replaced: secondSave.size > 0 && secondSave.modified > firstSave.modified,
};

// A save is stopped with the new file written but not yet in place, and the ground is changed under it.
const saveFailures = async () => (await native({ cmd: "dialogs" }))
  .filter((dialog) => dialog.kind === "save failed").map((dialog) => dialog.shown);
const heldSave = async () => {
  const deadline = Date.now() + 8000;
  while (Date.now() < deadline && !(await native({ cmd: "heldSave" }))) await wait(100);
  return native({ cmd: "heldSave" });
};
// Another program puts a file under the newly chosen name: it must survive and the save must say so.
await native({ cmd: "nextSaveName", name: "race.cadworkbench.json" });
await native({ cmd: "holdNextSave" });
await native({ cmd: "menu", path: ["File", "Save…"] });
const raceHeld = await heldSave();
const racerPlaced = await native({ cmd: "writeFile", name: "download-race.cadworkbench.json", text: "RACER" });
await native({ cmd: "releaseSave" });
await wait(500);
const racer = await native({ cmd: "fileInfo", path: folder + "/download-race.cadworkbench.json" });
result.race = { held: raceHeld, placed: racerPlaced, size: racer.size, reasons: (await saveFailures()).slice(1) };
// The place the new file was written to goes away before the swap: the existing file must stay as it was.
const beforeLostWrite = await savedInfo();
await native({ cmd: "holdNextSave" });
await native({ cmd: "menu", path: ["File", "Save…"] });
const lostHeld = await heldSave();
await native({ cmd: "dropHeldStaging" });
await native({ cmd: "releaseSave" });
await wait(500);
const afterLostWrite = await savedInfo();
result.lostWrite = {
  held: lostHeld,
  kept: afterLostWrite.size === beforeLostWrite.size && afterLostWrite.modified === beforeLostWrite.modified,
  reasons: (await saveFailures()).slice(2),
};

// A save that fails with next to no room left on the disk says the disk is full.
const beforeFullDisk = await savedInfo();
await native({ cmd: "pretendFreeSpace", bytes: 4096 });
await native({ cmd: "failNextSave" });
await native({ cmd: "menu", path: ["File", "Save…"] });
await wait(2500);
const afterFullDisk = await savedInfo();
result.fullDisk = {
  kept: afterFullDisk.size === beforeFullDisk.size && afterFullDisk.modified === beforeFullDisk.modified,
  reasons: (await saveFailures()).slice(3),
};

// Switching the workbench language switches the menu bar with it, and back.
window.WorkbenchUI.setLocale("zh-TW");
const chineseMenus = await menuTitles("檔案");
// With the buttons in Chinese, Escape still cancels a confirm sheet.
await native({ cmd: "escapeNextConfirm" });
result.escape = { cancelled: window.confirm("escape") === false };
window.WorkbenchUI.setLocale("en");
result.language = {
  chinese: chineseMenus.map((menu) => menu.title),
  edit: chineseMenus[2].items.slice(0, 2),
  english: (await menuTitles("File")).map((menu) => menu.title),
};

// Command-O opens the file chooser; the self-test answers it with the document saved a moment ago.
let picked = null;
byId("open-document").addEventListener("change", (event) => {
  const file = event.target.files && event.target.files[0];
  picked = file ? file.name : null;
}, true);
await native({ cmd: "openFiles", paths: [folder + "/download-Untitled.cadworkbench.json"] });
await key("o", 31, ["command"]);
await wait(4000);
result.opened = { picked, status: (byId("status-text") || {}).textContent };

const canvas = document.querySelector("canvas");
await native({ cmd: "resize", width: 1000, height: 660 });
await wait(900);
result.resized = { window: window.innerWidth, canvas: canvas ? canvas.clientWidth : 0 };
result.clipboard = !!(navigator.clipboard && navigator.clipboard.writeText);
return result;
