import Combine
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

final class OGAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let path = url.path
        let fileURL: URL?
        if path.hasPrefix("/books/") {
            let rel = String(path.dropFirst("/books/".count))
            fileURL = BookStore.shared.root.appendingPathComponent(rel)
        } else if path.hasPrefix("/fonts/") {
            let rel = String(path.dropFirst("/fonts/".count))
            fileURL = FontManager.shared.fontsDir.appendingPathComponent(rel)
        } else {
            fileURL = nil
        }

        guard let target = fileURL, FileManager.default.fileExists(atPath: target.path),
              let data = try? Data(contentsOf: target) else {
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            urlSchemeTask.didReceive(resp)
            urlSchemeTask.didFinish()
            return
        }

        let mime = mimeType(for: target.pathExtension.lowercased())
        let resp = URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: mime.hasPrefix("text/") ? "utf-8" : nil)
        urlSchemeTask.didReceive(resp)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private func mimeType(for ext: String) -> String {
        switch ext {
        case "css": return "text/css"
        case "js": return "application/javascript"
        case "html", "xhtml", "htm": return "application/xhtml+xml"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        default: return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}

final class ReaderWebBridgeController: NSObject, WKScriptMessageHandler, WKNavigationDelegate, ObservableObject {
    weak var webView: WKWebView?
    var lastToken: String = ""

    var onPage: ((Int, Int) -> Void)?
    var onProgress: ((Float, Bool) -> Void)?
    var onTapCenter: (() -> Void)?
    var onAddHighlight: ((String, String, String, String?) -> Void)?
    var onTapHighlight: ((String) -> Void)?
    var onLookup: ((String) -> Void)?
    var onOpenImage: ((String) -> Void)?
    var onEdge: ((Int, Float) -> Void)?
    var onLink: ((String) -> Void)?
    var onReady: (() -> Void)?
    var onCopy: ((String) -> Void)?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any],
              let fn = dict["fn"] as? String else { return }
        let args = dict["args"] as? [Any] ?? []

        DispatchQueue.main.async {
            switch fn {
            case "page":
                let cur = (args.first as? NSNumber)?.intValue ?? 1
                let tot = (args.dropFirst().first as? NSNumber)?.intValue ?? 1
                self.onPage?(cur, tot)
            case "progress":
                let f = (args.first as? NSNumber)?.floatValue ?? 0
                let end = (args.dropFirst().first as? NSNumber)?.boolValue ?? false
                self.onProgress?(f, end)
            case "tap":
                self.onTapCenter?()
            case "addHighlight":
                let id = args.indices.contains(0) ? "\(args[0])" : UUID().uuidString
                let text = args.indices.contains(1) ? "\(args[1])" : ""
                let color = args.indices.contains(2) ? "\(args[2])" : "#fff176"
                let anchor = args.indices.contains(3) ? (args[3] as? String) : nil
                self.onAddHighlight?(id, text, color, anchor)
            case "tapHighlight":
                if let id = args.first as? String { self.onTapHighlight?(id) }
            case "lookup":
                if let text = args.first as? String { self.onLookup?(text) }
            case "openImage":
                if let src = args.first as? String { self.onOpenImage?(src) }
            case "edge":
                let dir = (args.first as? NSNumber)?.intValue ?? 1
                let y = (args.dropFirst().first as? NSNumber)?.floatValue ?? 0.5
                self.onEdge?(dir, y)
            case "link":
                if let u = args.first as? String { self.onLink?(u) }
            case "ready":
                self.onReady?()
            case "copy":
                if let text = args.first as? String {
                    UIPasteboard.general.string = text
                    self.onCopy?(text)
                }
            default:
                break
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            DispatchQueue.main.async { self.onLink?(url.absoluteString) }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func eval(_ js: String) {
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }
}

struct ReaderWebView: UIViewRepresentable {
    let html: String
    let baseURL: URL?
    let loadToken: String
    let controller: ReaderWebBridgeController

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(OGAssetSchemeHandler(), forURLScheme: "ogreader")
        config.userContentController.add(controller, name: "oasis")
        config.allowsInlineMediaPlayback = true

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.scrollView.showsVerticalScrollIndicator = false
        wv.scrollView.showsHorizontalScrollIndicator = false
        wv.scrollView.bounces = false
        wv.navigationDelegate = controller
        controller.webView = wv
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if controller.lastToken != loadToken {
            controller.lastToken = loadToken
            uiView.loadHTMLString(html, baseURL: baseURL)
        }
    }
}
