import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers
import WebKit

final class ModelingToolLauncher: NSObject, NSApplicationDelegate {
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
    private var downloadTargets: [ObjectIdentifier: URL] = [:]
    private let selfTestDirectory: URL? = ProcessInfo.processInfo.environment["FORMADE_UI_SELFTEST"]
        .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        installMenu()
        showWindow()
        startBackend(openWhenReady: true)
        if let selfTestDirectory {
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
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

    private func installMenu() {
        let menu = NSMenu()
        func submenu(_ title: String, _ build: (NSMenu) -> Void) {
            let item = NSMenuItem()
            let sub = NSMenu(title: title)
            build(sub)
            item.submenu = sub
            menu.addItem(item)
        }
        func add(_ sub: NSMenu, _ title: String, _ action: Selector, _ key: String,
                 _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let item = sub.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
        }
        submenu("Formade") { sub in
            add(sub, "About Formade", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "")
            sub.addItem(.separator())
            add(sub, "Hide Formade", #selector(NSApplication.hide(_:)), "h")
            add(sub, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            add(sub, "Show All", #selector(NSApplication.unhideAllApplications(_:)), "")
            sub.addItem(.separator())
            add(sub, "Quit Formade", #selector(NSApplication.terminate(_:)), "q")
        }
        submenu("Edit") { sub in
            add(sub, "Undo", Selector(("undo:")), "z")
            add(sub, "Redo", Selector(("redo:")), "z", [.command, .shift])
            sub.addItem(.separator())
            add(sub, "Cut", #selector(NSText.cut(_:)), "x")
            add(sub, "Copy", #selector(NSText.copy(_:)), "c")
            add(sub, "Paste", #selector(NSText.paste(_:)), "v")
            add(sub, "Select All", #selector(NSText.selectAll(_:)), "a")
        }
        submenu("View") { sub in
            add(sub, "Reload", #selector(reloadPage(_:)), "r", target: self)
            sub.addItem(.separator())
            add(sub, "Actual Size", #selector(zoomReset(_:)), "0", target: self)
            add(sub, "Zoom In", #selector(zoomIn(_:)), "+", target: self)
            add(sub, "Zoom Out", #selector(zoomOut(_:)), "-", target: self)
            sub.addItem(.separator())
            add(sub, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
            sub.addItem(.separator())
            add(sub, "Open in Browser", #selector(openInBrowser(_:)), "b", [.command, .option], target: self)
        }
        submenu("Window") { sub in
            add(sub, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
            add(sub, "Zoom", #selector(NSWindow.performZoom(_:)), "")
            add(sub, "Close", #selector(NSWindow.performClose(_:)), "w")
            NSApp.windowsMenu = sub
        }
        NSApp.mainMenu = menu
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
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        if selfTestDirectory != nil {
            let capture = "window.__formadeErrors = []; window.addEventListener('error', e => window.__formadeErrors.push(String(e.message || e)));"
            configuration.userContentController.addUserScript(
                WKUserScript(source: capture, injectionTime: .atDocumentStart, forMainFrameOnly: true))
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
        let label = NSTextField(labelWithString: "Starting Formade…")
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
        guard let selfTestDirectory, let webView else { return }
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
            showFailure("The application resource folder is missing.")
            return
        }
        let executable = resources.appendingPathComponent("Backend/ModelingBackend")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            showFailure("The bundled ModelingBackend executable is missing.")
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
                    self.showFailure("The backend exited before it became ready.")
                } else if self.appURL != nil {
                    self.showFailure("The backend stopped unexpectedly. Click the app in the Dock to restart it.")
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
            showFailure("Could not start the bundled backend: \(error.localizedDescription)")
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
                showFailure("The backend wrote an invalid readiness file: \(error.localizedDescription)")
                return
            }
        }
        if !process.isRunning {
            showFailure("The backend exited before it became ready.")
            return
        }
        if let startTime, Date().timeIntervalSince(startTime) > startupTimeout {
            showFailure("The backend did not become ready within \(Int(startupTimeout)) seconds.")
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
        alert.messageText = "Formade could not start"
        alert.informativeText = "\(reason)\n\nLog: \(logFileURL.path)\n\n\(backendOutput.suffix(6000))"
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private var logFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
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
        statusLabel?.stringValue = "Formade could not load its window. Use View > Reload, or View > Open in Browser."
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
        let name = suggestedFilename.isEmpty ? "Formade export" : suggestedFilename
        if let selfTestDirectory {
            let target = selfTestDirectory.appendingPathComponent("download-" + name)
            try? FileManager.default.removeItem(at: target)
            downloadTargets[ObjectIdentifier(download)] = target
            completionHandler(target)
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else {
                completionHandler(nil)
                return
            }
            // The save panel has already asked before replacing an existing file.
            try? FileManager.default.removeItem(at: url)
            self?.downloadTargets[ObjectIdentifier(download)] = url
            completionHandler(url)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let url = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) {
            record("Saved \(url.lastPathComponent).\n")
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadTargets.removeValue(forKey: ObjectIdentifier(download))
        record("Saving a file failed: \(error.localizedDescription)\n")
        guard selfTestDirectory == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The file could not be saved"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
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
        if selfTestDirectory != nil {
            completion(true)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Formade"
        alert.informativeText = message
        buttons.forEach { alert.addButton(withTitle: $0) }
        alert.accessoryView = field
        let finish: (NSApplication.ModalResponse) -> Void = { completion($0 == .alertFirstButtonReturn) }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: finish)
            if let field { alert.window.initialFirstResponder = field }
        } else {
            finish(alert.runModal())
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        pageAlert(message, buttons: ["OK"]) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        pageAlert(message, buttons: ["OK", "Cancel"], completion: completionHandler)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.stringValue = defaultText ?? ""
        pageAlert(prompt, buttons: ["OK", "Cancel"], field: field) { accepted in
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
