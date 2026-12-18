import AppKit
import WebKit
import UniformTypeIdentifiers
import OpenPadCore

/// WKWebView that takes Finder drops (many sound files and folders) and asks the page what is under the mouse.
final class DropWebView: WKWebView {
    var onDrop: (([URL], NSPoint) -> Void)?
    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration); registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }
    static func isAudio(_ u: URL) -> Bool { Library.exts.contains(u.pathExtension.lowercased()) }   // same list the inbox / library accept
    static func isOpenpad(_ u: URL) -> Bool { u.pathExtension.lowercased() == "openpad" && !isFolder(u) }   // v0.8: shared setups import
    static func isFolder(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    /// Audio files + folders on the drag (other files ignored). Read once per drag (pasteboard + stat), reused while hovering.
    private var dragList: [URL]?
    private func urls(_ s: NSDraggingInfo) -> [URL] {
        if let l = dragList { return l }
        let all = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let l = all.filter { DropWebView.isAudio($0) || DropWebView.isFolder($0) || DropWebView.isOpenpad($0) }; dragList = l; return l
    }
    /// What the page is told: 1 = one sound file; a folder or several files = "many" (at least 2).
    static func count(_ l: [URL]) -> Int { l.count == 1 && isAudio(l[0]) && !isFolder(l[0]) ? 1 : max(l.count, 2) }
    /// The lime ring + "drop to load" card while Finder files hover (page: openpad.dropHover(x, y, name, count)).
    private var lastHover = ""
    private func hover(_ s: NSDraggingInfo?) {
        guard let s, let first = urls(s).first, !urls(s).contains(where: DropWebView.isOpenpad) else { lastHover = ""; evaluateJavaScript("window.openpad && window.openpad.dropHover && window.openpad.dropHover(null)"); return }
        let list = urls(s), p = convert(s.draggingLocation, from: nil)
        let k = "\(Int(p.x) / 4),\(Int(p.y) / 4),\(list.count)"; guard k != lastHover else { return }; lastHover = k   // only when it moved
        let count = DropWebView.count(list)
        let name = (try? JSONSerialization.data(withJSONObject: [first.deletingPathExtension().lastPathComponent]))
            .flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        evaluateJavaScript("window.openpad && window.openpad.dropHover && window.openpad.dropHover(\(p.x), \(bounds.height - p.y), \(name), \(count))")
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { dragList = nil; lastHover = ""; hover(s); return urls(s).isEmpty ? [] : .copy }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { hover(s); return urls(s).isEmpty ? [] : .copy }
    override func draggingExited(_ s: NSDraggingInfo?) { hover(nil); dragList = nil }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let list = urls(s); hover(nil); dragList = nil
        guard !list.isEmpty else { return false }
        let p = convert(s.draggingLocation, from: nil)
        onDrop?(list, NSPoint(x: p.x, y: bounds.height - p.y)); return true
    }
}

/// The main window: one web page, talking to the Engine over `openpad` messages.
final class WebUI: NSObject, EngineView, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate {
    let window: NSWindow
    let web: DropWebView
    weak var engine: Engine?
    private var loaded = false
    private var pending: [String] = []

    init(engine: Engine) {
        self.engine = engine
        let cfg = WKWebViewConfiguration()
        let uc = WKUserContentController()
        // Real traffic lights sit where the page drew fake ones: hide the fake dots, keep the space.
        uc.addUserScript(WKUserScript(source: "document.documentElement.classList.add('in-app');var s=document.createElement('style');s.textContent='.top .lights i{visibility:hidden}';document.documentElement.appendChild(s);", injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        cfg.userContentController = uc
        // v0.9 Lights: the light show runs in the page and drives the controller's LEDs, so keep its timers
        // running at full speed when the window is in the background or minimized.
        if #available(macOS 14.0, *) { cfg.preferences.inactiveSchedulingPolicy = .none }
        web = DropWebView(frame: .zero, configuration: cfg)
        web.setValue(false, forKey: "drawsBackground")
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        uc.add(WeakHandler(self), name: "openpad")
        web.navigationDelegate = self
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "OpenPad"
        window.backgroundColor = NSColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1)
        window.minSize = NSSize(width: 1100, height: 700)
        window.contentView = web
        window.delegate = self
        window.setFrameAutosaveName("OpenPadMain")
        if !window.setFrameUsingName("OpenPadMain") { window.center() }
        web.onDrop = { [weak self] urls, pt in self?.dropped(urls, at: pt) }
        if #available(macOS 13.3, *), ProcessInfo.processInfo.environment["OPENPAD_DEBUG"] != nil { web.isInspectable = true }
        let dir = Paths.ui
        web.loadFileURL(dir.appendingPathComponent("index.html"), allowingReadAccessTo: dir)
        log("ui: loading \(dir.path)")
    }

    func show() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }

    // page → native
    func userContentController(_ uc: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let body = m.body as? JSON else { return }
        if body["cmd"] as? String == "ready" { loaded = true; pending.forEach { web.evaluateJavaScript($0) }; pending.removeAll() }
        engine?.command(body)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { log("ui: page loaded") }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { log("ui: load FAILED \(e)") }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { log("ui: web process died, reloading"); loaded = false; w.reload() }

    // native → page
    func update(_ state: JSON) { call("window.openpad && window.openpad.update", state) }
    func live(_ l: JSON) { call("window.openpad && window.openpad.live", l) }
    func library(_ lib: JSON) { call("window.openpad && window.openpad.library", lib) }
    func event(_ ev: JSON) { call("window.openpad && window.openpad.event", ev) }

    private func call(_ fn: String, _ arg: JSON) {
        guard JSONSerialization.isValidJSONObject(arg), let d = try? JSONSerialization.data(withJSONObject: arg), let s = String(data: d, encoding: .utf8) else { log("ui: state not JSON-safe, skipped"); return }
        let js = "\(fn)(\(s))"
        if loaded { web.evaluateJavaScript(js) { _, err in if let err { log("ui: js error \(err.localizedDescription)") } } }
        else if fn.hasSuffix("update") || fn.hasSuffix("library") { pending.removeAll { $0.hasPrefix(fn) }; pending.append(js) }   // newest state + library before load
    }

    /// v0.3 §4: ask the page what's under the mouse. 1 audio file on a pad → loadToPad (as v0.2);
    /// several files / folders / the inbox → inboxAdd; anywhere else → inboxAdd + toast "Added N to the Inbox".
    /// dropTarget gets the file count (count > 1 never returns a pad). Old pages without dropTarget: padAt(x, y).
    private func dropped(_ urls: [URL], at pt: NSPoint) {
        if let pkg = urls.first(where: DropWebView.isOpenpad) {   // a .openpad file anywhere = import it (one at a time)
            engine?.command(["cmd": "importFile", "path": pkg.path])
            if urls.count > 1 { event(["kind": "toast", "text": "Opened \(pkg.lastPathComponent) · drop other files one at a time"]) }
            return
        }
        let n = DropWebView.count(urls)
        let js = "(function(){var m=window.openpad;if(!m)return null;if(m.dropTarget)return m.dropTarget(\(pt.x),\(pt.y),\(n));" +
                 "if(m.padAt){var i=m.padAt(\(pt.x),\(pt.y));return i>=0?{kind:'pad',pad:i}:null}return null})()"
        web.evaluateJavaScript(js) { [weak self] r, _ in
            guard let self, let e = self.engine else { return }
            let t = r as? [String: Any], kind = t?["kind"] as? String
            if kind == "pad", n == 1, let i = (t?["pad"] as? NSNumber)?.intValue, i >= 0 {
                e.command(["cmd": "loadToPad", "device": e.cfg.viewId, "bank": e.viewBank, "pad": i, "path": urls[0].path])
                self.event(["kind": "select", "device": e.cfg.viewId, "bank": e.viewBank, "pad": i])
                return
            }
            e.command(["cmd": "inboxAdd", "paths": urls.map(\.path), "toast": kind != "inbox"])
        }
    }

    func chooseFile(_ done: @escaping (String?) -> Void) {
        let p = NSOpenPanel(); p.allowedContentTypes = [.audio]; p.allowsMultipleSelection = false; p.message = "Pick a sound for this pad"
        p.beginSheetModal(for: window) { r in done(r == .OK ? p.url?.path : nil) }
    }

    func chooseSavePath(_ suggested: String, _ done: @escaping (String?) -> Void) {
        let p = NSSavePanel(); p.nameFieldStringValue = suggested; p.message = "Save the .openpad file"
        if let t = UTType(filenameExtension: "openpad") { p.allowedContentTypes = [t] }
        p.beginSheetModal(for: window) { r in done(r == .OK ? p.url?.path : nil) }
    }

    func chooseOpenpad(_ done: @escaping (String?) -> Void) {
        let p = NSOpenPanel(); p.allowsMultipleSelection = false; p.message = "Pick a .openpad file"
        if let t = UTType(filenameExtension: "openpad") { p.allowedContentTypes = [t] }
        p.beginSheetModal(for: window) { r in done(r == .OK ? p.url?.path : nil) }
    }

    func openURL(_ url: URL) {
        guard url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }

    func chooseFolder(_ done: @escaping (String?) -> Void) {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.message = "Pick your sounds folder"
        p.beginSheetModal(for: window) { r in done(r == .OK ? p.url?.path : nil) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { engine?.cfg.saveNow(); Library.saveMeta(); NSApp.terminate(nil); return true }
}

/// WKUserContentController keeps a strong ref to its handler; break the cycle.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ uc: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(uc, didReceive: m) }
}
