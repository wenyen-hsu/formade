[English](README.md)｜繁體中文

# Formade

[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

這是一套可在本機執行的開源實體建模軟體：畫零件草圖、重播時間軸、驅動開鏈組裝，並匯出 STEP、STL 或 USD，讓更多人不必綁在封閉的 CAD 帳號下就能建模。

仍在開發中。下面的指令是 `main` 目前實際跑得起來的路徑。這個 repo 不呼叫 Grok 或 xAI API。

## 使命

做出一個人人都能更方便使用的開源建模軟體。

## 怎麼做出來的

以 Grok Build 與 Devin 共同開發。Grok Build 是這個專案的主要夥伴，Devin 是另一位。

Commit 與 pull request 裡沒有出現「Grok Build」這幾個字。Repo 裡看得到的紀錄如下：

- `main` 上不含合併的 commit 共 391 個（`git shortlog -sn --no-merges main`，2026-12-10）：Devin AI 353 個、wenyen-hsu 31 個、Cursor Agent 1 個，另外兩位貢獻者共 6 個。
- Cursor Agent 的那個 commit 是 [8a7c418](https://github.com/wenyen-hsu/formade/commit/8a7c418ee81bb722a731b7d76476ac8faf6a864b)，加入倒角、Pin-Slot、Planar 關節，以及 `docs/fusion-design-composition.md`。
- Devin AI 撰寫 `devin/*` 分支上的 commit。這些 commit 在 2026-12-10 透過 [#75](https://github.com/wenyen-hsu/formade/pull/75) 一次合進 `main`。
- 初始 commit [119e0d9](https://github.com/wenyen-hsu/formade/commit/119e0d9ccd755956bfb40a1c334d797067cf4b55) 記錄 Claude 為共同作者，之後另有 7 個 commit 也是。這與 Grok Build、Devin 是分開的紀錄。

## 安裝

Python 3.12。CI 執行的就是下面這一行：

```bash
python3 -m pip install -r requirements.txt
```

`requirements.txt` 釘住 `usd-brep==1.0.0`、`pin==4.1.0`、`scipy==1.16.3`、`usd-core==26.8`、`cadquery-ocp-novtk==7.9.3.1.1` 與 `ezdxf==1.4.3`。旋轉、布林、倒圓，以及 STEP／STL 匯出會 `import OCP`，由 `cadquery-ocp-novtk` 提供。STEP 與 DXF 匯出另外會 `import ezdxf`。`usd-brep` 1.0.0 沒有 macOS 的 wheel；在 Mac 上請改用 `packaging/macos/requirements-macos.txt`。

## 快速開始

```bash
python3 scripts/phase0/harness.py
python3 scripts/phase1/viewer.py --check
python3 scripts/phase1/viewer.py --host 127.0.0.1 --port 8765 --no-open
```

開啟 http://127.0.0.1:8765/ 。前兩行是檢查。第三行提供頁面，不會打開瀏覽器。用 Ctrl-C 停止。`--host` 與 `--port` 可改位址。若要由指令開啟瀏覽器，拿掉 `--no-open`。

操作細節在 [`usage.md`](usage.md)。

## 功能

只列 `main` 上的程式做得到的事。這份程式的重點是一套可以在本機執行、也可以讀原始碼的建模器，常見步驟是工具列按鈕，而不是直接呼叫幾何核。

- **本機、可檢查。** `scripts/phase1/viewer.py` 提供 `scripts/phase1/static/index.html`。實體只經 `scripts/phase0/safe.py` 建立（釘住 `usd-brep` 1.0.0；該核做不到的操作改走 OCCT）。不需要帳號。
- **工具列。** Sketch、Create、Modify、Planes、Axes、Points、Joints。
- **在目前工作平面上畫草圖。** 線、圓、弧、矩形、多邊形、封閉曲線、投影實體邊，以及建構幾何。約束：coincident、horizontal、vertical、parallel、tangent、concentric、equal、distance、radius。欠約束的點可以拖曳。過約束時會點名互相衝突的約束。編輯工具：trim、extend、offset、角落倒圓、mirror。封閉迴路可以擠出或旋轉。
- **建立與修改。** 工具列：box、extrude、revolve、sweep（預設路徑 `L`、`U`、`straight`、`zigzag`、`round_elbow`）、loft、輪廓擠出、boolean、mirror、fillet、chamfer、shell、planar cut、move、press/pull、hole、矩形陣列、圓形陣列，以及辨識後的 unfillet。`safe.py` 的腳本 API 也能做圓柱與球。原始的 `remove_fillet` 維持拒絕。
- **改一個數字再重播。** 左側時間軸可改特徵參數（數字，或像 `d1*2` 這樣的運算式），並從根重建。參數表驅動整條時間軸。重播失敗會停在失敗的那一步，並保留上一個成功的實體。Save 與 Open 把指令紀錄存成 JSON，放在 `scripts/phase1/sessions/`，不是 `.f3d`。
- **工作特徵。** 世界 XY／XZ／YZ 平面、偏移平面、三點平面、軸加點平面、中間平面、世界軸、兩點軸、兩平面軸、邊上的軸、原點、XYZ 點、中點，以及軸與平面的交點。
- **可驅動的開鏈關節。** Rigid、revolute、slider、cylindrical、pin-slot、planar、ball。檔案寫入 UsdPhysics 關節。運動是 Pinocchio 正向運動學，不是 PhysX，也沒有接觸。關節限制會讓驅動停下。齒輪式的 motion link 套用一個比例。閉環會被拒絕。Multi 把目前的實體存成具名零件。Arm 加上 Sequence 會跑 `arm_reach` 運動研究。
- **匯出。** STEP 與 STL 走 OCCT，並做體積往返（`POST /api/export`）。USD 寫出帶 UsdPhysics 關節的開鏈組裝。

以下是 2026-12-10 那次合併帶進來的。每一塊在 `scripts/` 下都有自己的測試模組；操作細節在 `usage.md`。

- **孔與螺紋。** 在選取的面上打一般孔、沉頭孔、錐孔，可攻牙，也可建出實體螺紋。
- **更多實體特徵。** 線圈、管、肋、腹板、沿路徑陣列、拔模、分割，以及實體合併（join、cut、intersect）。
- **3D 草圖、曲面與 Form。** 3D 草圖曲線、曲面補面與修改指令，以及可編輯、可轉成 B-rep 的 T-spline 形體。
- **鈑金。** 規則、凸緣、摺疊與展開、裂口、轉角釋放。
- **網格實體。** 插入網格、對它執行網格指令，並用選取過濾器選實體或面。
- **組態。** 參數欄與特徵欄、抑制、可見性、材質，以及可重複使用的主題表。
- **組裝的其他功能。** 接觸組、靜態干涉檢查，以及把型錄扣件放到主體的孔上。
- **文件。** 存檔帶完整性檢查，開檔時驗證。復原與重做會保存，也能救回上次存檔的備份。
- **開啟其他格式。** STEP、IGES、STL、OBJ、Rhino `.3dm`、DXF、DWG，以及 ACIS `.sat` 的平面子集。FBX 需要 Assimp 執行檔；DWG 需要 LibreDWG 0.14。專有 CAD 格式依副檔名拒絕，清單在 [`docs/legal-sample-import.md`](docs/legal-sample-import.md)。
- **更多匯出格式。** 除了 STEP、STL、USD，還有 OBJ、3MF、IGES、USDZ、FBX、SAT 與 DXF。
- **macOS App。** `packaging/macos/build.sh` 可建出 Apple Silicon、macOS 14 以上的 App。已簽章並通過 Apple 公證的版本放在 [Releases](https://github.com/wenyen-hsu/formade/releases) 頁面。見 [`packaging/macos/README.md`](packaging/macos/README.md)。
- **本機 MCP 伺服器。** 四個唯讀工具，讓 AI 用戶端查詢目前開啟的模型。見 [`docs/local-mcp.md`](docs/local-mcp.md)。

`scripts/phase0/harness.py` 與 `python3 scripts/phase1/viewer.py --check` 是 CI 執行的兩項檢查。

## 架構

```mermaid
flowchart LR
  browser["Browser toolbar<br/>scripts/phase1/static/index.html"]
  viewer["viewer.py<br/>HTTP :8765"]
  history["history.py<br/>timeline and parameters"]
  sketch["sketch.py + solver.py"]
  safe["safe.py"]
  joints["joints.py"]
  usd["usd-brep 1.0.0"]
  occt["OCCT via OCP"]
  pin["Pinocchio + UsdPhysics"]
  browser --> viewer --> history
  history --> sketch
  history --> safe
  viewer --> joints
  safe --> usd
  safe --> occt
  joints --> pin
```

## 示範

2026-11-24 親手檢查留下的靜態圖。說明在 [`docs/v3-test-report.md`](docs/v3-test-report.md)。

![檢視器裡的方塊](media/v3-test/01-box.png)

![參數驅動的方塊](media/v3-test/02-params-box.png)

![草圖偏移後擠出](media/v3-test/03-sketch-offset-extrude.png)

![多零件驅動停在關節限制](media/v3-test/04-multi-drive-limit.png)

![齒輪運動連動](media/v3-test/05-gears-link.png)

![USD 匯出狀態](media/v3-test/06-export-usd-status.png)

![STEP 匯出狀態](media/v3-test/07-export-step-status.png)

![工具列操作示範](media/formade-demo.gif)

## 路線圖

`main` 上已經比較好上手的本機建模，列在功能一節。程式裡還沒有的項目：

| 項目 | 狀態 |
|---|---|
| Grok 整合，讓人可以用日常語句要求一個建模步驟。這個 repo 目前不呼叫 Grok 或 xAI API。 | 規劃中 |

這份程式沒有的：接觸物理、PhysX、FEA、CAM、工程圖，以及開啟 Fusion `.f3d` 這類專有 CAD 檔案。

## 授權

Apache License, Version 2.0。全文在 [LICENSE](LICENSE)。

Copyright 2026 Wen-Yen Hsu

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
