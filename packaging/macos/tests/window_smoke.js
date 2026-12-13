// Runs inside the app window when the launcher is started with FORMADE_UI_SELFTEST.
// It drives the window the way a person does where that works without the window being in front:
// real key events and menu items go through AppKit, and saved files land in the self-test folder.
const native = (message) => window.webkit.messageHandlers.formadeSelfTest.postMessage(message);
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const byId = (id) => document.getElementById(id);
const history = () => ({ undo: !byId("undo").disabled, redo: !byId("redo").disabled });
const key = (character, code, modifiers) => native({ cmd: "key", key: character, code, modifiers });
const folder = await native({ cmd: "directory" });
const result = { menus: (await native({ cmd: "menus" })).map((menu) => menu.title) };

const box = document.querySelector('button[data-op="box"]');
if (box) box.click();
await wait(2500);
result.box = !!box;
result.afterBox = history();

// Command-Z and Shift-Command-Z must reach the page even though the Edit menu owns the same shortcuts.
await key("z", 6, ["command"]);
await wait(2500);
result.afterUndoKey = history();
await key("z", 6, ["command", "shift"]);
await wait(2500);
result.afterRedoKey = history();
await native({ cmd: "menu", path: ["Edit", "Undo"] });
await wait(2500);
result.afterUndoMenu = history();
await native({ cmd: "menu", path: ["Edit", "Redo"] });
await wait(2500);
result.afterRedoMenu = history();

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
