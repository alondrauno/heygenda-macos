import HeyGendaKit
import SwiftUI
import WebKit

/// Hosts the shared notes editor (heygenda-backend contract/notes-editor, the same bundle as Windows and Android) in
/// WKWebView, following its host bridge (docs/HOST-BRIDGE.md). The bundle is served from the app through a private
/// scheme; pictures come from local content-addressed files; every other request and every navigation is blocked.
@MainActor
public final class EditorController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let scheme = "alondra-editor"
    static let assetScheme = "alondra-asset"
    let model: AppModel
    public private(set) var noteId: String?
    public let webView: WKWebView
    var ready = false
    var pendingLoad: String?
    var onPickImage: (() -> Void)?
    var touch: Bool

    public init(model: AppModel, touch: Bool) {
        self.model = model
        self.touch = touch
        let config = WKWebViewConfiguration()
        let content = WKUserContentController()
        config.userContentController = content
        config.websiteDataStore = .nonPersistent()
        // Scheme handlers must be on the configuration before the web view is created.
        let handler = EditorSchemeHandler(model: model)
        config.setURLSchemeHandler(handler, forURLScheme: EditorController.scheme)
        config.setURLSchemeHandler(handler, forURLScheme: EditorController.assetScheme)
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        content.add(WeakHandler(self), name: "heygenda")
        content.addUserScript(WKUserScript(source: """
            window.HeyGendaHost = { postMessage: function (m) { window.webkit.messageHandlers.heygenda.postMessage(typeof m === 'string' ? m : JSON.stringify(m)); } };
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView.navigationDelegate = self
        #if os(macOS)
        webView.setValue(false, forKey: "drawsBackground")
        #else
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.keyboardDismissMode = .interactive
        #endif
        webView.setAccessibilityIdentifierCompat("note-editor")
        webView.load(URLRequest(url: URL(string: "\(EditorController.scheme)://app/editor.html")!))
    }



    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { debug("navigation failed: \(error)") }
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { debug("provisional navigation failed: \(error)") }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { debug("page loaded") }

    func debug(_ s: String) {
        if ProcessInfo.processInfo.environment["HEYGENDA_EDITOR_DEBUG"] == "1" { FileHandle.standardError.write(Data("editor: \(s)\n".utf8)) }
    }

    /// Only the editor page itself loads; links open in the default app instead.
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.request.url?.scheme == EditorController.scheme, action.targetFrame?.isMainFrame == true, action.navigationType == .other {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
            if let url = action.request.url { openLink(url.absoluteString) }
        }
    }

    // MARK: App → page

    public func open(_ note: Note) {
        noteId = note.id
        let readOnly = NoteDocument.isReadOnly(note.doc) || note.trashedUtc != nil
        let args: JSONObject = [
            "title": .string(note.title),
            "doc": .object(note.doc ?? NoteDocument.paragraphs(note.body)),
            "readOnly": .bool(readOnly),
            "mode": .string(touch ? "touch" : "desktop"),
            "theme": ["dark": .bool(model.palette.isDark), "vars": [:]],
            "limits": ["imageBytes": .int(Int64(NoteRules.maxPictureBytes))],
            "focus": .string(note.title.isEmpty && note.body.isEmpty ? "title" : "none"),
        ]
        let json = JSONValue.object(args).text
        if ready { call("load", json) } else { pendingLoad = json }
    }

    public func setTheme(dark: Bool) {
        guard ready else { return }
        call("setTheme", JSONValue.object(["dark": .bool(dark), "vars": [:]]).text)
    }

    func call(_ method: String, _ arg: String) {
        let literal = String(decoding: (try? JSONEncoder().encode(arg)) ?? Data("\"\"".utf8), as: UTF8.self)
        webView.evaluateJavaScript("window.heygenda && window.heygenda.\(method)(\(literal))", completionHandler: nil)
    }

    /// Saves now (switching notes, leaving, going to the background).
    public func flush() async {
        guard ready, let id = noteId else { return }
        guard let result = try? await webView.evaluateJavaScript("JSON.stringify(window.heygenda ? window.heygenda.flush() : null)") as? String,
              let o = (try? JSONValue.parse(result))?.object else { return }
        if o.bool("dirty") == false { return }
        save(id, o)
    }

    func save(_ id: String, _ o: JSONObject) {
        guard let doc = o.object("doc") else { return }
        do {
            try model.workspace.saveFromEditor(noteId: id, doc: doc, title: o.string("title") ?? "", text: o.string("text") ?? "",
                                               assetIds: (o.array("assetIds") ?? []).compactMap(\.string))
            call("saved", "Saved")
        } catch {
            call("setStatus", error.localizedDescription)
            model.show(error.localizedDescription)
        }
    }

    // MARK: Page → app

    public func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String, let o = (try? JSONValue.parse(text))?.object else { return }
        switch o.string("type") {
        case "ready":
            ready = true
            if let pendingLoad { call("load", pendingLoad); self.pendingLoad = nil }
        case "change":
            if let id = noteId { save(id, o) }
        case "saveNow":
            Task { await flush() }
        case "newNote":
            let n = model.workspace.addNote()
            model.route = .note(n.id)
        case "pickImage":
            onPickImage?()
        case "storeImage":
            let requestId = o.string("requestId") ?? ""
            guard let b64 = o.string("data"), let data = Data(base64Encoded: b64) else { return }
            do {
                let stored = try model.workspace.storePicture(data)
                call("imageStored", JSONValue.object(["requestId": .string(requestId), "assetId": .string(stored.sha), "width": .int(Int64(min(640, imageWidth(data))))]).text)
            } catch {
                call("imageFailed", JSONValue.object(["requestId": .string(requestId), "message": .string(error.localizedDescription)]).text)
            }
        case "fetchImage":
            // Pasted web pictures are not loaded (Android NOTE-PIC-06 gap): no outgoing requests from notes.
            call("imageFailed", JSONValue.object(["requestId": .string(o.string("requestId") ?? ""), "message": "Save the picture first, then add it."]).text)
        case "openLink":
            if let href = o.string("href") { openLink(href) }
        case "checklistToTask":
            guard let id = noteId else { return }
            do {
                let t = try model.workspace.taskFromChecklist(noteId: id, text: o.string("text") ?? "", checked: o.bool("checked") ?? false)
                call("taskCreated", JSONValue.object(["requestId": .string(o.string("requestId") ?? ""), "taskId": .string(t.id)]).text)
                model.show("Task created in \(model.workspace.defaultListForNewTasks().name)")
            } catch { model.show(error.localizedDescription) }
        case "error":
            // Diagnostics only: where it happened and the message, never note content.
            if ProcessInfo.processInfo.environment["HEYGENDA_EDITOR_DEBUG"] == "1" {
                FileHandle.standardError.write(Data("editor error: \(o.string("where") ?? "") \(o.string("message") ?? "")\n".utf8))
            }
        default:
            if ProcessInfo.processInfo.environment["HEYGENDA_EDITOR_DEBUG"] == "1" {
                FileHandle.standardError.write(Data("editor message: \(o.string("type") ?? "")\n".utf8))
            }
        }
    }

    /// Adds a picture chosen with the system picker.
    public func insertPicture(_ data: Data, name: String) {
        do {
            let stored = try model.workspace.storePicture(data)
            call("insertAsset", JSONValue.object(["assetId": .string(stored.sha), "width": .int(Int64(min(640, imageWidth(data)))), "name": .string(name)]).text)
        } catch { model.show(error.localizedDescription) }
    }

    func imageWidth(_ data: Data) -> Int {
        #if canImport(UIKit)
        return Int(UIImage(data: data)?.size.width ?? 640)
        #else
        return Int(NSImage(data: data)?.representations.first?.pixelsWide ?? 640)
        #endif
    }

    func openLink(_ href: String) {
        guard let url = URL(string: href), let scheme = url.scheme?.lowercased() else { return }
        if scheme == "alondra" || scheme == "alondra1" || scheme == "heygenda" {
            let id = url.lastPathComponent
            switch url.host {
            case "task": model.route = .task(id)
            case "note": model.route = .note(id)
            case "event": model.route = .event(id)
            default: break
            }
            return
        }
        guard ["http", "https", "mailto", "tel"].contains(scheme) else { return }
        #if canImport(UIKit)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }
}


/// The notes editor's files in the app (the shared bundle from heygenda-backend contract/notes-editor).
public enum NotesEditorFiles {
    public static let names = ["editor.html", "editor.js", "editor.css"]

    /// The folder inside the app's resources.
    public static var bundled: URL? { UIResources.bundle.url(forResource: "notes-editor", withExtension: nil) }

    /// Why the editor cannot start from `folder` (missing or empty files: a damaged app), or nil when it can.
    public static func problem(in folder: URL?) -> String? {
        guard let folder else { return "the note editor is missing from the app." }
        for name in names {
            let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? NSNumber)?.intValue ?? 0
            if size == 0 { return "the note editor file \(name) is missing." }
        }
        return nil
    }
}

/// Serves the editor bundle and local pictures to the web view through private schemes.
@MainActor
final class EditorSchemeHandler: NSObject, WKURLSchemeHandler {
    weak var model: AppModel?
    init(model: AppModel) { self.model = model }

    // MARK: Bundle and picture serving

    static let bundleDir: URL? = UIResources.bundle.url(forResource: "notes-editor", withExtension: nil)

    public func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        var data: Data?
        var mime = "application/octet-stream"
        if url.scheme == EditorController.scheme, let dir = EditorSchemeHandler.bundleDir {
            let name = url.lastPathComponent
            guard ["editor.html", "editor.js", "editor.css"].contains(name), var d = try? Data(contentsOf: dir.appendingPathComponent(name)) else {
                task.didFailWithError(URLError(.fileDoesNotExist)); return
            }
            // The bundle names its picture origin https://assets.alondra1.invalid; WebKit can't serve https from an
            // app, so the host maps that origin to its private picture scheme. The stored document is not affected
            // (pictures are referenced by assetId only).
            if name != "editor.css", var text = String(data: d, encoding: .utf8) {
                text = text.replacingOccurrences(of: "https://assets.alondra1.invalid/", with: "\(EditorController.assetScheme)://a/")
                text = text.replacingOccurrences(of: "https://assets.alondra1.invalid", with: "\(EditorController.assetScheme)://a")
                d = Data(text.utf8)
            }
            data = d
            mime = name.hasSuffix(".html") ? "text/html" : name.hasSuffix(".js") ? "text/javascript" : "text/css"
        } else if url.scheme == EditorController.assetScheme {
            let sha = url.lastPathComponent
            if sha.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil, let d = model?.workspace.blobData(.notePicture, sha) {
                data = d
                mime = FileSniffer.imageType(of: d) ?? mime
            }
        }
        guard let data else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": mime, "Content-Length": "\(data.count)", "Cache-Control": "no-store"])!)
        task.didReceive(data)
        task.didFinish()
    }

    public func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// Breaks the retain cycle between WKUserContentController and the controller.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: EditorController?
    init(_ t: EditorController) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        MainActor.assumeIsolated { target?.userContentController(c, didReceive: m) }
    }
}

extension WKWebView {
    func setAccessibilityIdentifierCompat(_ id: String) {
        #if canImport(UIKit)
        accessibilityIdentifier = id
        #else
        setAccessibilityIdentifier(id)
        #endif
    }
}

#if canImport(UIKit)
public struct EditorWebView: UIViewRepresentable {
    let controller: EditorController
    public init(controller: EditorController) { self.controller = controller }
    public func makeUIView(context: Context) -> WKWebView { controller.webView }
    public func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
public struct EditorWebView: NSViewRepresentable {
    let controller: EditorController
    public init(controller: EditorController) { self.controller = controller }
    public func makeNSView(context: Context) -> WKWebView { controller.webView }
    public func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
