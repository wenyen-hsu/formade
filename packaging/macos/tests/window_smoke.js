// Runs inside the app window when the launcher is started with FORMADE_UI_SELFTEST.
// Adds a box, then saves the document and exports STEP; both files land in the self-test folder.
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const box = document.querySelector('button[data-op="box"]');
if (box) box.click();
await wait(2500);
document.getElementById("save-document").click();
await wait(2500);
document.getElementById("export-step").click();
await wait(4000);
return { box: !!box, clipboard: !!(navigator.clipboard && navigator.clipboard.writeText) };
