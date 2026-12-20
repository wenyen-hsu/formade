import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers
import WebKit

final class ModelingToolLauncher: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var backend: Process?
    private var outputPipe: Pipe?
    private var readinessFile: URL?
    private var appURL: URL?
    private var backendOutput = ""
    private var shouldOpenWhenReady = false
    private var isStopping = false
    private var startupFailed = false
    private var startTime: Date?
    private let startupTimeout: TimeInterval = 30
    private var window: NSWindow?
    private var webView: WKWebView?
    private var statusLabel: NSTextField?
    private var spinner: NSProgressIndicator?
    private var titleObservation: NSKeyValueObservation?
    private struct PendingSave {
        let staging: URL
        let stagingFolder: URL?
        let target: URL
        /// Whether a file was there when the destination was chosen, the only case in which replacing it was agreed to.
        let replacesExisting: Bool
    }
    private var pendingSaves: [ObjectIdentifier: PendingSave] = [:]
    private let selfTestRealPanels = ProcessInfo.processInfo.environment["FORMADE_UI_SELFTEST_PANELS"] == "real"
    private var selfTestOpenFiles: [URL] = []
    private var selfTestDialogs: [[String: String]] = []
    private var selfTestPromptAnswers: [String] = []
    private var selfTestRefuseNextConfirm = false
    private var selfTestEscapeNextConfirm = false
    private var selfTestFreeSpace: Int?
    private var selfTestFailNextSave = false
    private var selfTestHoldNextSave = false
    private var selfTestHeldSave: PendingSave?
    private var selfTestNextSaveName: String?
    /// The workbench language, "en" or "zh-TW". The page reports it when it loads and whenever it is changed there.
    private var locale = "en"
    private var selfTestStarted = false
    private var selfTestPasteboard: [[NSPasteboard.PasteboardType: Data]] = []
    private let selfTestDirectory: URL? = ProcessInfo.processInfo.environment["FORMADE_UI_SELFTEST"]
        .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        locale = storedLocale()
        installMenu()
        showWindow()
        startBackend(openWhenReady: true)
        if let selfTestDirectory {
            let limit = Double(ProcessInfo.processInfo.environment["FORMADE_UI_SELFTEST_TIMEOUT"] ?? "") ?? 90
            DispatchQueue.main.asyncAfter(deadline: .now() + limit) {
                try? Data("{\"probe_error\": \"the window did not finish loading\"}\n".utf8)
                    .write(to: selfTestDirectory.appendingPathComponent("result.json"))
                NSApp.terminate(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        shouldOpenWhenReady = true
        if let backend, backend.isRunning {
            showWindow()
        } else {
            startBackend(openWhenReady: true)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        stopBackend()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let readinessFile {
            try? FileManager.default.removeItem(at: readinessFile)
        }
    }

    private static let strings: [String: (en: String, zh: String)] = [
        "menu.file": ("File", "檔案"), "menu.edit": ("Edit", "編輯"), "menu.view": ("View", "顯示方式"),
        "menu.window": ("Window", "視窗"), "menu.help": ("Help", "輔助說明"),
        "app.about": ("About Formade", "關於 Formade"), "app.hide": ("Hide Formade", "隱藏 Formade"),
        "app.hideOthers": ("Hide Others", "隱藏其他"), "app.showAll": ("Show All", "顯示全部"),
        "app.quit": ("Quit Formade", "結束 Formade"),
        "file.open": ("Open…", "開啟…"), "file.openStep": ("Open STEP…", "開啟 STEP…"),
        "file.importMesh": ("Import Mesh…", "插入網格…"), "file.save": ("Save…", "儲存…"),
        "file.exportStep": ("Export STEP…", "匯出 STEP…"), "file.exportStl": ("Export STL", "匯出 STL"),
        "file.exportUsd": ("Export USD", "匯出 USD"),
        "edit.undo": ("Undo", "復原"), "edit.redo": ("Redo", "重做"), "edit.cut": ("Cut", "剪下"),
        "edit.copy": ("Copy", "拷貝"), "edit.paste": ("Paste", "貼上"), "edit.selectAll": ("Select All", "全選"),
        "view.reload": ("Reload", "重新載入"), "view.actualSize": ("Actual Size", "實際大小"),
        "view.zoomIn": ("Zoom In", "放大"), "view.zoomOut": ("Zoom Out", "縮小"),
        "view.enterFullScreen": ("Enter Full Screen", "進入全螢幕"), "view.exitFullScreen": ("Exit Full Screen", "離開全螢幕"),
        "view.openInBrowser": ("Open in Browser", "在瀏覽器中開啟"),
        "window.minimize": ("Minimize", "縮到最小"), "window.zoom": ("Zoom", "縮放"), "window.close": ("Close", "關閉"),
        "help.help": ("Formade Help", "Formade 輔助說明"), "help.showLog": ("Show Log in Finder", "在 Finder 中顯示記錄檔"),
        "button.ok": ("OK", "好"), "button.cancel": ("Cancel", "取消"),
        "start.starting": ("Starting Formade…", "正在啟動 Formade…"),
        "start.loadFailed": ("Formade could not load its window. Use View > Reload, or View > Open in Browser.",
                             "Formade 無法載入視窗。請用「顯示方式 > 重新載入」或「顯示方式 > 在瀏覽器中開啟」。"),
        "start.failed": ("Formade could not start", "Formade 無法啟動"),
        "start.log": ("Log", "記錄檔"),
        "start.noResources": ("The application resource folder is missing.", "找不到 App 的資源檔案夾。"),
        "start.noBackend": ("The bundled ModelingBackend executable is missing.", "找不到 App 內建的 ModelingBackend 執行檔。"),
        "start.exitedEarly": ("The backend exited before it became ready.", "後端在就緒之前就結束了。"),
        "start.stopped": ("The backend stopped unexpectedly. Click the app in the Dock to restart it.",
                          "後端意外停止。請按 Dock 上的 App 圖像重新啟動。"),
        "start.couldNotRun": ("Could not start the bundled backend:", "無法啟動內建的後端："),
        "start.badReadiness": ("The backend wrote an invalid readiness file:", "後端寫出的就緒檔案無效："),
        "start.timeout": ("The backend did not become ready in time.", "後端沒有在時限內就緒。"),
        "save.failed": ("The file could not be saved", "無法儲存檔案"),
        "save.existingKept": ("The existing file with that name was left as it was.", "原本同名的檔案沒有被更動。"),
        "save.folderGone": ("The folder is no longer available. A drive may have been disconnected.",
                            "找不到目的檔案夾，磁碟可能已中斷連線。"),
        "save.nameTaken": ("A file with that name appeared while saving. It was not replaced; save again under another name.",
                           "儲存期間出現了同名的檔案。該檔案沒有被取代，請用其他檔名再存一次。"),
        "save.noPermission": ("You do not have permission to write in that folder.", "你沒有在該檔案夾寫入的權限。"),
        "save.diskFull": ("The disk is full or almost full. Free some space and save again.",
                          "磁碟已滿或即將用完。請清出空間後再存一次。"),
        "save.unknown": ("The file could not be written. The disk may be full, read-only or disconnected.",
                         "無法寫入檔案。磁碟可能已滿、唯讀或已中斷連線。"),
    ]

    private func t(_ key: String) -> String {
        guard let pair = Self.strings[key] else { return key }
        return locale == "zh-TW" ? pair.zh : pair.en
    }

    /// The language to use before the page has loaded: the saved choice, or else the same guess the page makes.
    private func storedLocale() -> String {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Formade/preferences.json")
        if let data = try? Data(contentsOf: file),
           let saved = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["locale"] as? String,
           saved == "en" || saved == "zh-TW" {
            return saved
        }
        return (Locale.preferredLanguages.first ?? "").lowercased().hasPrefix("zh") ? "zh-TW" : "en"
    }

    private func setLocale(_ value: String) {
        guard value == "en" || value == "zh-TW", value != locale else { return }
        locale = value
        installMenu()
        if spinner?.superview?.isHidden == false, !startupFailed { statusLabel?.stringValue = t("start.starting") }
    }

    private func installMenu() {
        let menu = NSMenu()
        func submenu(_ title: String, _ build: (NSMenu) -> Void) {
            let item = NSMenuItem()
            let sub = NSMenu(title: title)
            build(sub)
            item.submenu = sub
            menu.addItem(item)
        }
        @discardableResult
        func add(_ sub: NSMenu, _ title: String, _ action: Selector, _ key: String,
                 _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let item = sub.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            return item
        }
        submenu("Formade") { sub in
            add(sub, t("app.about"), #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "")
            sub.addItem(.separator())
            add(sub, t("app.hide"), #selector(NSApplication.hide(_:)), "h")
            add(sub, t("app.hideOthers"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            add(sub, t("app.showAll"), #selector(NSApplication.unhideAllApplications(_:)), "")
            sub.addItem(.separator())
            add(sub, t("app.quit"), #selector(NSApplication.terminate(_:)), "q")
        }
        submenu(t("menu.file")) { sub in
            add(sub, t("file.open"), #selector(pageCommand(_:)), "o", target: self).representedObject = "open-document"
            add(sub, t("file.openStep"), #selector(pageCommand(_:)), "o", [.command, .shift], target: self).representedObject = "open-step"
            add(sub, t("file.importMesh"), #selector(pageCommand(_:)), "", target: self).representedObject = "insert-mesh"
            sub.addItem(.separator())
            add(sub, t("file.save"), #selector(pageCommand(_:)), "s", target: self).representedObject = "save-document"
            sub.addItem(.separator())
            add(sub, t("file.exportStep"), #selector(pageCommand(_:)), "e", [.command, .shift], target: self).representedObject = "export-step"
            add(sub, t("file.exportStl"), #selector(pageCommand(_:)), "", target: self).representedObject = "export-stl"
            add(sub, t("file.exportUsd"), #selector(pageCommand(_:)), "", target: self).representedObject = "export-usd"
        }
        submenu(t("menu.edit")) { sub in
            add(sub, t("edit.undo"), #selector(pageCommand(_:)), "z", target: self).representedObject = "undo"
            add(sub, t("edit.redo"), #selector(pageCommand(_:)), "z", [.command, .shift], target: self).representedObject = "redo"
            sub.addItem(.separator())
            add(sub, t("edit.cut"), #selector(NSText.cut(_:)), "x")
            add(sub, t("edit.copy"), #selector(NSText.copy(_:)), "c")
            add(sub, t("edit.paste"), #selector(NSText.paste(_:)), "v")
            add(sub, t("edit.selectAll"), #selector(NSText.selectAll(_:)), "a")
        }
        submenu(t("menu.view")) { sub in
            add(sub, t("view.reload"), #selector(reloadPage(_:)), "r", target: self)
            sub.addItem(.separator())
            add(sub, t("view.actualSize"), #selector(zoomReset(_:)), "0", target: self)
            add(sub, t("view.zoomIn"), #selector(zoomIn(_:)), "+", target: self)
            add(sub, t("view.zoomOut"), #selector(zoomOut(_:)), "-", target: self)
            sub.addItem(.separator())
            // Its own action, so the title stays in the workbench language; AppKit renames a plain toggleFullScreen item itself.
            add(sub, t("view.enterFullScreen"), #selector(toggleFullScreen(_:)), "f", [.command, .control], target: self)
            sub.addItem(.separator())
            add(sub, t("view.openInBrowser"), #selector(openInBrowser(_:)), "b", [.command, .option], target: self)
        }
        submenu(t("menu.window")) { sub in
            add(sub, t("window.minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
            add(sub, t("window.zoom"), #selector(NSWindow.performZoom(_:)), "")
            add(sub, t("window.close"), #selector(NSWindow.performClose(_:)), "w")
            NSApp.windowsMenu = sub
        }
        submenu(t("menu.help")) { sub in
            add(sub, t("help.help"), #selector(openHelp(_:)), "?", target: self)
            add(sub, t("help.showLog"), #selector(showLog(_:)), "", target: self)
            NSApp.helpMenu = sub
        }
        NSApp.mainMenu = menu
    }

    // Menu items that stand for a control in the page. Undo and Redo act on the text being typed when the
    // focus is in a field, and on the model otherwise, the same split the page makes for the keyboard.
    @objc private func pageCommand(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let webView else { return }
        if selfTestDirectory != nil { selfTestDialogs.append(["kind": "menu command", "message": id, "shown": ""]) }
        let script: String
        if id == "undo" || id == "redo" {
            script = """
            (() => { const a = document.activeElement; const tag = a ? a.tagName : "";
              if (tag === "INPUT" || tag === "TEXTAREA" || (a && a.isContentEditable)) { document.execCommand("\(id)"); return; }
              const button = document.getElementById("\(id)"); if (button && !button.disabled) button.click(); })()
            """
        } else {
            script = "(() => { const control = document.getElementById(\"\(id)\"); if (control && !control.disabled) control.click(); })()"
        }
        webView.evaluateJavaScript(script) { [weak self] _, error in
            if let error { self?.record("Menu command \(id) failed: \(error.localizedDescription)\n") }
        }
    }

    @objc private func openHelp(_ sender: Any?) {
        if let url = URL(string: "https://github.com/wenyen-hsu/formade#readme") { NSWorkspace.shared.open(url) }
    }

    @objc private func showLog(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([logFileURL])
    }

    @objc private func toggleFullScreen(_ sender: Any?) { window?.toggleFullScreen(sender) }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleFullScreen(_:)) {
            item.title = t(window?.styleMask.contains(.fullScreen) == true ? "view.exitFullScreen" : "view.enterFullScreen")
        }
        return true
    }
    @objc private func reloadPage(_ sender: Any?) { webView?.reload() }
    @objc private func zoomReset(_ sender: Any?) { webView?.pageZoom = 1 }
    @objc private func zoomIn(_ sender: Any?) { if let webView { webView.pageZoom = min(webView.pageZoom * 1.1, 3) } }
    @objc private func zoomOut(_ sender: Any?) { if let webView { webView.pageZoom = max(webView.pageZoom / 1.1, 0.5) } }
    @objc private func openInBrowser(_ sender: Any?) {
        guard let appURL else { return }
        if !NSWorkspace.shared.open(appURL) {
            record("Could not open the default browser for \(appURL.absoluteString).\n")
        }
    }

    private func showWindow() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let configuration = WKWebViewConfiguration()
        // The backend picks a new port every launch, so nothing the page stores would be found again anyway.
        configuration.websiteDataStore = .nonPersistent()
        // The page tells the launcher its language, at load and on every change, so the menus and alerts follow it.
        let reportLocale = """
        (() => { const send = () => { try { const value = window.WorkbenchUI && window.WorkbenchUI.getLocale();
          if (value) window.webkit.messageHandlers.formadeLocale.postMessage(value); } catch (_) {} };
          window.addEventListener("workbench:languagechange", send); send(); })();
        """
        configuration.userContentController.addUserScript(
            WKUserScript(source: reportLocale, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "formadeLocale")
        if selfTestDirectory != nil {
            let capture = "window.__formadeErrors = []; window.addEventListener('error', e => window.__formadeErrors.push(String(e.message || e)));"
            configuration.userContentController.addUserScript(
                WKUserScript(source: capture, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "formadeSelfTest")
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = false
        view.allowsMagnification = false
        view.isHidden = true
        view.autoresizingMask = [.width, .height]

        let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let created = NSWindow(contentRect: frame,
                               styleMask: [.titled, .closable, .miniaturizable, .resizable],
                               backing: .buffered, defer: false)
        created.title = "Formade"
        created.minSize = NSSize(width: 960, height: 600)
        created.isReleasedWhenClosed = false
        created.tabbingMode = .disallowed
        created.backgroundColor = NSColor(srgbRed: 0x2f / 255, green: 0x33 / 255, blue: 0x38 / 255, alpha: 1)
        let content = NSView(frame: frame)
        view.frame = content.bounds
        content.addSubview(view)

        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .regular
        indicator.appearance = NSAppearance(named: .darkAqua)
        indicator.startAnimation(nil)
        let label = NSTextField(labelWithString: t("start.starting"))
        label.textColor = NSColor(white: 0.85, alpha: 1)
        label.font = .systemFont(ofSize: 13)
        let stack = NSStackView(views: [indicator, label])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
        created.contentView = content
        created.center()
        created.setFrameAutosaveName("FormadeMainWindow")
        titleObservation = view.observe(\.title, options: [.new]) { [weak created] webView, _ in
            let title = webView.title ?? ""
            created?.title = title.isEmpty ? "Formade" : title
        }
        window = created
        webView = view
        statusLabel = label
        spinner = indicator
        if selfTestDirectory == nil {
            created.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            created.orderFront(nil)
        }
        if let appURL {
            view.load(URLRequest(url: appURL))
        }
    }

    private func isAppURL(_ url: URL?) -> Bool {
        guard let url, let appURL else { return false }
        if url.scheme == "blob" || url.scheme == "about" || url.scheme == "data" { return true }
        return url.scheme == appURL.scheme && url.host == appURL.host && url.port == appURL.port
    }

    private func runSelfTest() {
        guard let selfTestDirectory, let webView, !selfTestStarted else { return }
        selfTestStarted = true
        let script = (try? String(contentsOf: selfTestDirectory.appendingPathComponent("script.js"), encoding: .utf8)) ?? "return null;"
        let probe = """
        const canvas = document.querySelector('canvas');
        let webgl = false;
        try { webgl = !!(canvas && (canvas.getContext('webgl2') || canvas.getContext('webgl'))); } catch (_) {}
        const custom = await (async () => { \(script) })();
        await new Promise(resolve => setTimeout(resolve, 1500));
        return JSON.stringify({ title: document.title, userAgent: navigator.userAgent, canvas: !!canvas, webgl,
          secureContext: window.isSecureContext, errors: window.__formadeErrors || [], custom });
        """
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            webView.callAsyncJavaScript(probe, arguments: [:], in: nil, in: .page) { result in
                var text: String
                switch result {
                case .success(let value): text = (value as? String) ?? "{}"
                case .failure(let error): text = "{\"probe_error\": \"\(String(describing: error).replacingOccurrences(of: "\"", with: "'"))\"}"
                }
                try? Data((text + "\n").utf8).write(to: selfTestDirectory.appendingPathComponent("result.json"))
                webView.takeSnapshot(with: nil) { image, _ in
                    if let tiff = image?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                       let png = bitmap.representation(using: .png, properties: [:]) {
                        try? png.write(to: selfTestDirectory.appendingPathComponent("window.png"))
                    }
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func startBackend(openWhenReady: Bool) {
        shouldOpenWhenReady = shouldOpenWhenReady || openWhenReady
        if let backend, backend.isRunning {
            return
        }
        startupFailed = false
        appURL = nil
        backendOutput = ""

        guard let resources = Bundle.main.resourceURL else {
            showFailure(t("start.noResources"))
            return
        }
        let executable = resources.appendingPathComponent("Backend/ModelingBackend")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            showFailure(t("start.noBackend"))
            return
        }

        let readyFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("modeling-tool-\(UUID().uuidString).json")
        readinessFile = readyFile
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--ready-file", readyFile.path]
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONUNBUFFERED"] = "1"
        process.environment = environment

        let pipe = Pipe()
        outputPipe = pipe
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let output = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                self?.record(output)
            }
        }
        process.terminationHandler = { [weak self] process in
            DispatchQueue.main.async {
                guard let self, !self.isStopping else { return }
                self.record("Backend exited with status \(process.terminationStatus).\n")
                if self.appURL == nil && !self.startupFailed {
                    self.showFailure(self.t("start.exitedEarly"))
                } else if self.appURL != nil {
                    self.showFailure(self.t("start.stopped"))
                }
            }
        }

        do {
            try process.run()
            backend = process
            startTime = Date()
            record("Started backend process \(process.processIdentifier).\n")
            pollForReadiness()
        } catch {
            showFailure("\(t("start.couldNotRun")) \(error.localizedDescription)")
        }
    }

    private func pollForReadiness() {
        guard !isStopping, !startupFailed, let process = backend, let readinessFile else { return }
        if FileManager.default.fileExists(atPath: readinessFile.path) {
            do {
                let data = try Data(contentsOf: readinessFile)
                let response = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                guard let host = response?["host"] as? String,
                      host == "127.0.0.1",
                      let port = response?["port"] as? Int,
                      (1...65535).contains(port) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                appURL = URL(string: "http://\(host):\(port)/")
                try? FileManager.default.removeItem(at: readinessFile)
                record("Backend ready at http://\(host):\(port)/\n")
                if shouldOpenWhenReady {
                    openBrowser()
                }
                return
            } catch {
                showFailure("\(t("start.badReadiness")) \(error.localizedDescription)")
                return
            }
        }
        if !process.isRunning {
            showFailure(self.t("start.exitedEarly"))
            return
        }
        if let startTime, Date().timeIntervalSince(startTime) > startupTimeout {
            showFailure(t("start.timeout"))
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.pollForReadiness()
        }
    }

    private func openBrowser() {
        guard let appURL else {
            shouldOpenWhenReady = true
            return
        }
        shouldOpenWhenReady = false
        showWindow()
        if webView?.url == nil || !isAppURL(webView?.url) {
            webView?.load(URLRequest(url: appURL))
        }
    }

    private func showFailure(_ reason: String) {
        guard !startupFailed else { return }
        startupFailed = true
        record("ERROR: \(reason)\n")
        if let backend, backend.isRunning {
            backend.terminate()
        }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = t("start.failed")
        alert.informativeText = "\(reason)\n\n\(t("start.log")): \(logFileURL.path)\n\n\(backendOutput.suffix(6000))"
        alert.addButton(withTitle: t("button.ok"))
        alert.runModal()
    }

    private var logFileURL: URL {
        // A self-test run keeps its log with its other results, out of the person's own log.
        if let selfTestDirectory { return selfTestDirectory.appendingPathComponent("launcher.log") }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Formade/launcher.log")
    }

    private func record(_ text: String) {
        backendOutput = String((backendOutput + text).suffix(12000))
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(text)"
        let logURL = logFileURL
        do {
            try FileManager.default.createDirectory(
                at: logURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: logURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(line.utf8))
            try handle.close()
        } catch {
            fputs("Could not write launcher log: \(error.localizedDescription)\n", stderr)
        }
    }

    private func stopBackend() {
        guard !isStopping else { return }
        isStopping = true
        if let backend, backend.isRunning {
            backend.terminate()
            let deadline = Date().addingTimeInterval(3)
            while backend.isRunning && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
            if backend.isRunning {
                kill(backend.processIdentifier, SIGKILL)
                backend.waitUntilExit()
            }
        }
        if let readinessFile {
            try? FileManager.default.removeItem(at: readinessFile)
        }
    }
}

// Native actions the self-test script can ask for, so it exercises the same AppKit paths a person does:
// real key and mouse events sent through NSApp, menu items, the file chooser and the page dialogs.
extension ModelingToolLauncher: WKScriptMessageHandlerWithReply {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        if message.name == "formadeLocale" {
            if let value = message.body as? String { setLocale(value) }
            replyHandler(nil, nil)
            return
        }
        guard selfTestDirectory != nil, let body = message.body as? [String: Any],
              let command = body["cmd"] as? String, let window, let webView else {
            replyHandler(nil, "unsupported self-test message")
            return
        }
        func flags(_ names: [String]) -> NSEvent.ModifierFlags {
            var result: NSEvent.ModifierFlags = []
            for name in names {
                switch name {
                case "command": result.insert(.command)
                case "shift": result.insert(.shift)
                case "option": result.insert(.option)
                case "control": result.insert(.control)
                default: break
                }
            }
            return result
        }
        // Page coordinates (CSS px from the top-left of the viewport) to window coordinates.
        func point(_ x: Double, _ y: Double) -> NSPoint {
            let zoom = Double(webView.pageZoom)
            let local = NSPoint(x: x * zoom, y: webView.isFlipped ? y * zoom : Double(webView.bounds.height) - y * zoom)
            return webView.convert(local, to: nil)
        }
        let modifiers = flags(body["modifiers"] as? [String] ?? [])
        switch command {
        case "key":
            let characters = body["key"] as? String ?? ""
            let code = UInt16(body["code"] as? Int ?? 0)
            var handled = false
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                // Built the way the system builds it, so the menus see the same characters as from a keyboard
                // (Shift-Command-Z arrives as "z" with "Z" as its unmodified form). A hand-made event that says
                // "z" for both is taken for Command-Z by the menu bar.
                var event: NSEvent?
                if let made = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: type == .keyDown) {
                    made.flags = CGEventFlags(rawValue: UInt64(modifiers.rawValue))
                    if let translated = NSEvent(cgEvent: made), translated.charactersIgnoringModifiers?.lowercased() == characters.lowercased() {
                        event = translated
                    }
                }
                // Another keyboard layout may put a different letter on that key; then the event is written out by hand.
                event = event ?? NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil,
                                                  characters: characters,
                                                  charactersIgnoringModifiers: (body["plain"] as? String)
                                                      ?? (modifiers.contains(.shift) ? characters.uppercased() : characters),
                                                  isARepeat: false, keyCode: code)
                if let event {
                    NSApp.sendEvent(event)
                    handled = true
                }
            }
            replyHandler(handled, nil)
        case "mouse":
            let kinds: [String: NSEvent.EventType] = [
                "move": .mouseMoved, "down": .leftMouseDown, "drag": .leftMouseDragged, "up": .leftMouseUp,
                "rightdown": .rightMouseDown, "rightdrag": .rightMouseDragged, "rightup": .rightMouseUp,
                "otherdown": .otherMouseDown, "otherdrag": .otherMouseDragged, "otherup": .otherMouseUp,
            ]
            guard let type = kinds[body["type"] as? String ?? ""] else { replyHandler(nil, "unknown mouse type"); return }
            let where_ = point(body["x"] as? Double ?? 0, body["y"] as? Double ?? 0)
            if let event = NSEvent.mouseEvent(with: type, location: where_, modifierFlags: modifiers,
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                              clickCount: body["clicks"] as? Int ?? 1,
                                              pressure: type == .leftMouseUp ? 0 : 1) {
                NSApp.sendEvent(event)
            }
            replyHandler(true, nil)
        case "scroll":
            let where_ = point(body["x"] as? Double ?? 0, body["y"] as? Double ?? 0)
            if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                wheel1: Int32(body["dy"] as? Int ?? 0), wheel2: Int32(body["dx"] as? Int ?? 0), wheel3: 0) {
                cg.flags = CGEventFlags(rawValue: UInt64(modifiers.rawValue))
                if let event = NSEvent(cgEvent: cg) {
                    // Deliver straight to the web view: a CGEvent carries a screen position, not a window one.
                    _ = where_
                    webView.scrollWheel(with: event)
                }
            }
            replyHandler(true, nil)
        case "menu":
            let path = body["path"] as? [String] ?? []
            var menu = NSApp.mainMenu
            var item: NSMenuItem?
            for title in path {
                item = menu?.items.first { $0.title == title || $0.submenu?.title == title }
                menu = item?.submenu
            }
            guard let item, let parent = item.menu else { replyHandler(nil, "no menu item \(path)"); return }
            parent.update()
            let enabled = item.isEnabled
            if enabled, body["perform"] as? Bool ?? true { parent.performActionForItem(at: parent.index(of: item)) }
            replyHandler(["enabled": enabled, "key": item.keyEquivalent], nil)
        case "menus":
            replyHandler((NSApp.mainMenu?.items ?? []).map { top in
                ["title": top.submenu?.title ?? "", "items": (top.submenu?.items ?? []).filter { !$0.isSeparatorItem }.map { ($0.isHidden || $0.isAlternate ? "(hidden) " : "") + $0.title + ($0.keyEquivalent.isEmpty ? "" : " [" + $0.keyEquivalent + "]") }]
            }, nil)
        case "openFiles":
            selfTestOpenFiles = (body["paths"] as? [String] ?? []).map { URL(fileURLWithPath: $0) }
            replyHandler(true, nil)
        case "prompts":
            selfTestPromptAnswers = body["answers"] as? [String] ?? []
            replyHandler(true, nil)
        case "refuseNextConfirm":
            selfTestRefuseNextConfirm = true
            replyHandler(true, nil)
        case "escapeNextConfirm":
            // The next confirm is shown as a real sheet and answered with the Escape key.
            selfTestEscapeNextConfirm = true
            replyHandler(true, nil)
        case "pretendFreeSpace":
            // The next failed save is judged as if the disk had this many bytes left.
            selfTestFreeSpace = body["bytes"] as? Int
            replyHandler(true, nil)
        case "failNextSave":
            selfTestFailNextSave = true
            replyHandler(true, nil)
        case "holdNextSave":
            selfTestHoldNextSave = true
            replyHandler(true, nil)
        case "heldSave":
            replyHandler(selfTestHeldSave != nil, nil)
        case "dropHeldStaging":
            // As if the place the new file was written to went away before it could be moved into place.
            if let held = selfTestHeldSave { try? FileManager.default.removeItem(at: held.staging) }
            replyHandler(selfTestHeldSave != nil, nil)
        case "releaseSave":
            let held = selfTestHeldSave
            selfTestHeldSave = nil
            if let held { finishSave(held) }
            replyHandler(held != nil, nil)
        case "nextSaveName":
            selfTestNextSaveName = (body["name"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
            replyHandler(true, nil)
        case "writeFile":
            // Only inside the self-test folder.
            let target = selfTestDirectory!.appendingPathComponent(URL(fileURLWithPath: body["name"] as? String ?? "").lastPathComponent)
            replyHandler((try? Data((body["text"] as? String ?? "").utf8).write(to: target, options: .withoutOverwriting)) != nil, nil)
        case "fileInfo":
            let attributes = try? FileManager.default.attributesOfItem(atPath: body["path"] as? String ?? "")
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            replyHandler(["exists": attributes != nil, "size": (attributes?[.size] as? NSNumber)?.intValue ?? 0, "modified": Int(modified * 1000)], nil)
        case "directory":
            replyHandler(selfTestDirectory?.path ?? "", nil)
        case "activate":
            // Left clicks, typing and the clipboard only reach the page while this window is the key window.
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(webView)
            replyHandler(true, nil)
        case "dialogs":
            replyHandler(selfTestDialogs, nil)
        case "snapshot":
            let target = selfTestDirectory!.appendingPathComponent("shot-" + (body["name"] as? String ?? "window") + ".png")
            webView.takeSnapshot(with: nil) { image, _ in
                if let tiff = image?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                   let png = bitmap.representation(using: .png, properties: [:]) {
                    try? png.write(to: target)
                }
                replyHandler(true, nil)
            }
        case "resize":
            window.setContentSize(NSSize(width: body["width"] as? Double ?? 1440, height: body["height"] as? Double ?? 900))
            replyHandler(true, nil)
        case "state":
            replyHandler([
                "keyWindow": window.isKeyWindow, "active": NSApp.isActive, "title": window.title,
                "firstResponderIsWebView": window.firstResponder === webView || (window.firstResponder as? NSView)?.isDescendant(of: webView) == true,
                "width": Double(webView.bounds.width), "height": Double(webView.bounds.height),
                "backendRunning": backend?.isRunning ?? false,
            ], nil)
        case "pasteboardSave":
            selfTestPasteboard = (NSPasteboard.general.pasteboardItems ?? []).map { item in
                var copy: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types { if let data = item.data(forType: type) { copy[type] = data } }
                return copy
            }
            replyHandler(selfTestPasteboard.count, nil)
        case "pasteboardRestore":
            NSPasteboard.general.clearContents()
            let items = selfTestPasteboard.map { saved -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in saved { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { NSPasteboard.general.writeObjects(items) }
            replyHandler(true, nil)
        case "zoom":
            replyHandler(Double(webView.pageZoom), nil)
        case "pasteboard":
            if let text = body["set"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            replyHandler(NSPasteboard.general.string(forType: .string) ?? "", nil)
        default:
            replyHandler(nil, "unknown self-test command \(command)")
        }
    }
}

extension ModelingToolLauncher: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.isHidden = false
        spinner?.stopAnimation(nil)
        spinner?.superview?.isHidden = true
        window?.makeFirstResponder(webView)
        runSelfTest()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        record("Page load failed: \(error.localizedDescription)\n")
        statusLabel?.stringValue = t("start.loadFailed")
        spinner?.stopAnimation(nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        record("The window's web content process stopped; reloading.\n")
        webView.reload()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
        } else if isAppURL(navigationAction.request.url) {
            decisionHandler(.allow)
        } else {
            if let url = navigationAction.request.url, url.scheme == "http" || url.scheme == "https" {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        var name = suggestedFilename.isEmpty ? "Formade export" : suggestedFilename
        if let forced = selfTestNextSaveName {
            name = forced
            selfTestNextSaveName = nil
        }
        if let selfTestDirectory, !selfTestRealPanels {
            completionHandler(beginSave(download, to: selfTestDirectory.appendingPathComponent("download-" + name)))
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        if let selfTestDirectory {
            panel.directoryURL = selfTestDirectory
            panel.nameFieldStringValue = "panel-" + name
            try? FileManager.default.removeItem(at: selfTestDirectory.appendingPathComponent("panel-" + name))
            selfTestDialogs.append(["kind": "save panel", "message": name, "shown": "sheet"])
            // A system save panel cannot be confirmed from code, so this path shows it and then dismisses it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.window?.endSheet(panel, returnCode: .cancel) }
        }
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else {
                completionHandler(nil)
                return
            }
            // The save panel has already asked before replacing an existing file.
            completionHandler(self.beginSave(download, to: url))
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// Returns where the download should write. It is never the chosen file itself: an existing file
    /// stays untouched until the new one is complete, and is swapped in by `downloadDidFinish`.
    private func beginSave(_ download: WKDownload, to target: URL) -> URL {
        let manager = FileManager.default
        let folder = target.deletingLastPathComponent()
        var staging: URL
        var stagingFolder: URL?
        if let made = try? manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true) {
            staging = made.appendingPathComponent(target.lastPathComponent)
            stagingFolder = made
        } else {
            staging = folder.appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).partial")
        }
        if selfTestFailNextSave, stagingFolder != nil {
            // The self-test asks for a write that cannot succeed, to check that the existing file survives it:
            // the folder the download writes into is made read-only.
            selfTestFailNextSave = false
            try? manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: staging.deletingLastPathComponent().path)
        }
        pendingSaves[ObjectIdentifier(download)] = PendingSave(staging: staging, stagingFolder: stagingFolder, target: target,
                                                                 replacesExisting: manager.fileExists(atPath: target.path))
        return staging
    }

    private func discardStaging(_ save: PendingSave) {
        try? FileManager.default.removeItem(at: save.staging)
        if let folder = save.stagingFolder { try? FileManager.default.removeItem(at: folder) }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let save = pendingSaves.removeValue(forKey: ObjectIdentifier(download)) else { return }
        if selfTestHoldNextSave {
            // The self-test stops here, with the new file written but not yet in place, to change things
            // underneath the save before it lets it go on.
            selfTestHoldNextSave = false
            selfTestHeldSave = save
            return
        }
        finishSave(save)
    }

    private func finishSave(_ save: PendingSave) {
        defer { discardStaging(save) }
        let manager = FileManager.default
        do {
            if save.replacesExisting, manager.fileExists(atPath: save.target.path) {
                _ = try manager.replaceItemAt(save.target, withItemAt: save.staging)
            } else {
                // Moving fails when a file has appeared under that name in the meantime, which nobody agreed to replace.
                try manager.moveItem(at: save.staging, to: save.target)
            }
            record("Saved \(save.target.lastPathComponent).\n")
        } catch {
            saveFailed(error, save)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let save = pendingSaves.removeValue(forKey: ObjectIdentifier(download))
        // Looked at before the partial file is removed, while a full disk still shows as full.
        let reason = saveFailureReason(error, save)
        if let save { discardStaging(save) }
        saveFailed(error, save, reason)
    }

    /// Why a save failed, in words a person can act on. The error WebKit hands over for a failed write says
    /// only that the download was cancelled, so the destination is looked at instead.
    private func saveFailureReason(_ error: Error, _ save: PendingSave?) -> String {
        let manager = FileManager.default
        let pretendedFree = selfTestFreeSpace
        selfTestFreeSpace = nil
        if let save {
            let folder = save.target.deletingLastPathComponent()
            var isDirectory: ObjCBool = false
            if !manager.fileExists(atPath: folder.path, isDirectory: &isDirectory) || !isDirectory.boolValue { return "save.folderGone" }
            if !save.replacesExisting, manager.fileExists(atPath: save.target.path) { return "save.nameTaken" }
            if !manager.isWritableFile(atPath: folder.path) { return "save.noPermission" }
            if let free = pretendedFree ?? (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity,
               free < 1_048_576 {
                return "save.diskFull"
            }
        }
        return "save.unknown"
    }

    private func saveFailed(_ error: Error, _ save: PendingSave?, _ known: String? = nil) {
        let reason = known ?? saveFailureReason(error, save)
        record("Saving a file failed (\(reason)): \(error.localizedDescription)\n")
        if selfTestDirectory != nil {
            selfTestDialogs.append(["kind": "save failed", "message": t(reason), "shown": reason])
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("save.failed")
        alert.informativeText = t(reason) + (save?.replacesExisting == true ? "\n\n" + t("save.existingKept") : "")
        alert.addButton(withTitle: t("button.ok"))
        alert.runModal()
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        if selfTestDirectory != nil, !selfTestRealPanels {
            let chosen = selfTestOpenFiles
            selfTestOpenFiles = []
            completionHandler(chosen.isEmpty ? nil : chosen)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        if selfTestDirectory != nil {
            // A file cannot be picked in a real open panel from code, so this path only shows it and cancels it.
            selfTestDialogs.append(["kind": "open panel", "message": "", "shown": "sheet"])
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.window?.endSheet(panel, returnCode: .cancel) }
        }
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, url.scheme == "http" || url.scheme == "https" {
            NSWorkspace.shared.open(url)
        }
        return nil
    }

    private func pageAlert(_ message: String, buttons: [String], field: NSTextField? = nil,
                           completion: @escaping (Bool) -> Void) {
        var selfTestRefuses = false
        var selfTestEscapes = false
        if selfTestDirectory != nil {
            let kind = field != nil ? "prompt" : (buttons.count == 1 ? "alert" : "confirm")
            selfTestEscapes = kind == "confirm" && selfTestEscapeNextConfirm
            selfTestDialogs.append(["kind": kind, "message": message, "shown": selfTestRealPanels || selfTestEscapes ? "sheet" : "skipped"])
            if let field, !selfTestPromptAnswers.isEmpty { field.stringValue = selfTestPromptAnswers.removeFirst() }
            selfTestRefuses = kind == "confirm" && selfTestRefuseNextConfirm
            if kind == "confirm" {
                selfTestRefuseNextConfirm = false
                selfTestEscapeNextConfirm = false
            }
            if !selfTestRealPanels && !selfTestEscapes {
                completion(!selfTestRefuses)
                return
            }
        }
        let alert = NSAlert()
        alert.messageText = "Formade"
        alert.informativeText = message
        buttons.forEach { alert.addButton(withTitle: $0) }
        // AppKit gives Escape to a button titled "Cancel" only; the second button cancels in every language.
        if alert.buttons.count > 1 { alert.buttons[1].keyEquivalent = "\u{1b}" }
        alert.accessoryView = field
        let finish: (NSApplication.ModalResponse) -> Void = { completion($0 == .alertFirstButtonReturn) }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: finish)
            if let field { alert.window.initialFirstResponder = field }
            if selfTestDirectory != nil {
                // Press the sheet's own button, the way a person would, once it is on screen.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    guard selfTestEscapes else {
                        alert.buttons[selfTestRefuses && alert.buttons.count > 1 ? 1 : 0].performClick(nil)
                        return
                    }
                    let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: alert.window.windowNumber, context: nil,
                                                  characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                  isARepeat: false, keyCode: 53)
                    // A sheet in which nothing takes Escape is accepted instead, which the self-test reports.
                    if escape.map({ alert.window.performKeyEquivalent(with: $0) }) != true {
                        window.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
                    }
                }
            }
        } else {
            finish(alert.runModal())
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        pageAlert(message, buttons: [t("button.ok")]) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        pageAlert(message, buttons: [t("button.ok"), t("button.cancel")], completion: completionHandler)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.stringValue = defaultText ?? ""
        pageAlert(prompt, buttons: [t("button.ok"), t("button.cancel")], field: field) { accepted in
            completionHandler(accepted ? field.stringValue : nil)
        }
    }
}

@main
enum LauncherMain {
    static func main() {
        let application = NSApplication.shared
        let delegate = ModelingToolLauncher()
        application.delegate = delegate
        application.run()
    }
}
