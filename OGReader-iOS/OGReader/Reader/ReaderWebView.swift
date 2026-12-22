import Combine
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

final class ReaderWKWebView: WKWebView {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        false
    }

    @available(iOS 16.0, *)
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        builder.remove(menu: .standardEdit)
        builder.remove(menu: .lookup)
        builder.remove(menu: .share)
        builder.remove(menu: .replace)
        builder.remove(menu: .textStyle)
        builder.remove(menu: .format)
        builder.remove(menu: .spelling)
        builder.remove(menu: .speech)
    }
}

final class OGAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    private let ioQueue = DispatchQueue(label: "og.asset.scheme", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var stopped: Set<ObjectIdentifier> = []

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

        let taskKey = ObjectIdentifier(urlSchemeTask as AnyObject)
        ioQueue.async { [weak self] in
            guard let self else { return }
            let loadedData: Data? = fileURL.flatMap { target in
                guard FileManager.default.fileExists(atPath: target.path) else { return nil }
                return try? Data(contentsOf: target)
            }
            let mime = fileURL.map { self.mimeType(for: $0.pathExtension.lowercased()) } ?? "application/octet-stream"

            DispatchQueue.main.async {
                self.lock.lock()
                let isStopped = self.stopped.remove(taskKey) != nil
                self.lock.unlock()
                guard !isStopped else { return }

                guard let data = loadedData else {
                    let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                    urlSchemeTask.didReceive(resp)
                    urlSchemeTask.didFinish()
                    return
                }
                let resp = URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: mime.hasPrefix("text/") ? "utf-8" : nil)
                urlSchemeTask.didReceive(resp)
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let taskKey = ObjectIdentifier(urlSchemeTask as AnyObject)
        lock.lock()
        stopped.insert(taskKey)
        lock.unlock()
    }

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

final class ReaderWebBridgeController: NSObject, WKScriptMessageHandler, WKNavigationDelegate, UIGestureRecognizerDelegate, ObservableObject {
    private let assetHandler = OGAssetSchemeHandler()
    weak var containerView: UIView?
    weak var webView: WKWebView?
    private var nextWebView: WKWebView?
    private var prevWebView: WKWebView?
    private var nextSpineIndex: Int?
    private var prevSpineIndex: Int?
    private var nextReady: Bool = false
    private var prevReady: Bool = false
    private var nextTotalPages: Int = 1
    private var prevTotalPages: Int = 1
    private var nextLoadKey: String = ""
    private var prevLoadKey: String = ""
    private var activeSpineIndex: Int = 0
    var lastToken: String = ""
    var turnStyle: TurnStyle = .cover
    var pagedMode: Bool = true
    var currentPage: Int = 1
    var totalPages: Int = 1
    var hasPrevChapter: Bool = false
    var hasNextChapter: Bool = false
    var isSelectionActive: Bool = false
    var isPopupOpen: Bool = false

    private var dragDir: Int = 0
    private var dragWidth: CGFloat = 0
    private var dragStartX: CGFloat?
    private var dragIsEdge: Bool = false
    private var dragVertical: Bool = false
    private var dragEpoch: Int = 0
    private var dragSheet: UIView?
    private var dragDim: UIView?
    private weak var dragUnderneathWV: WKWebView?
    private var pendingEdgeOverlay: (sheet: UIView, dim: UIView, dir: Int)?

    var onPage: ((Int, Int) -> Void)?
    var onProgress: ((Float, Bool) -> Void)?
    var onTapCenter: (() -> Void)?
    var onAddHighlight: ((String, String, String, String?) -> Void)?
    var onTapHighlight: ((String) -> Void)?
    var onLookup: ((String) -> Void)?
    var onTranslate: ((String) -> Void)?
    var onShare: ((String) -> Void)?
    var onOpenImage: ((String) -> Void)?
    var onEdge: ((Int, Float) -> Void)?
    var onChapterPromoted: ((Int, Int, Int) -> Void)?
    var onLink: ((String) -> Void)?
    var onJump: (() -> Void)?
    var onReady: (() -> Void)?
    var onCopy: ((String) -> Void)?
    var onWebProcessTerminated: (() -> Void)?

    func makeConfiguredWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(assetHandler, forURLScheme: "ogreader")
        config.userContentController.add(self, name: "oasis")
        config.allowsInlineMediaPlayback = true

        let wv = ReaderWKWebView(frame: containerView?.bounds ?? .zero, configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.showsVerticalScrollIndicator = false
        wv.scrollView.showsHorizontalScrollIndicator = false
        wv.scrollView.bounces = false
        wv.navigationDelegate = self
        wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        return wv
    }

    func setActiveSpineIndex(_ index: Int) {
        activeSpineIndex = index
    }

    func preload(dir: Int, spineIndex: Int, html: String, baseURL: URL?, key: String) {
        guard let host = containerView, let activeWV = webView else { return }
        if dir > 0 {
            if nextSpineIndex == spineIndex && nextLoadKey == key && nextWebView != nil { return }
            let target: WKWebView
            if let existing = nextWebView {
                target = existing
            } else {
                let wv = makeConfiguredWebView()
                wv.isHidden = true
                wv.isUserInteractionEnabled = false
                wv.scrollView.isScrollEnabled = false
                host.insertSubview(wv, belowSubview: activeWV)
                nextWebView = wv
                target = wv
            }
            nextSpineIndex = spineIndex
            nextLoadKey = key
            nextReady = false
            nextTotalPages = 1
            target.frame = host.bounds
            target.loadHTMLString(html, baseURL: baseURL)
        } else if dir < 0 {
            if prevSpineIndex == spineIndex && prevLoadKey == key && prevWebView != nil { return }
            let target: WKWebView
            if let existing = prevWebView {
                target = existing
            } else {
                let wv = makeConfiguredWebView()
                wv.isHidden = true
                wv.isUserInteractionEnabled = false
                wv.scrollView.isScrollEnabled = false
                host.insertSubview(wv, belowSubview: activeWV)
                prevWebView = wv
                target = wv
            }
            prevSpineIndex = spineIndex
            prevLoadKey = key
            prevReady = false
            prevTotalPages = 1
            target.frame = host.bounds
            target.loadHTMLString(html, baseURL: baseURL)
        }
    }

    func resetPreloaded() {
        nextReady = false
        prevReady = false
        nextSpineIndex = nil
        prevSpineIndex = nil
        nextLoadKey = ""
        prevLoadKey = ""
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any],
              let fn = dict["fn"] as? String else { return }
        let args = dict["args"] as? [Any] ?? []

        let senderWV = message.webView
        DispatchQueue.main.async {
            if senderWV === self.nextWebView {
                if fn == "page" {
                    self.nextTotalPages = max(1, (args.dropFirst().first as? NSNumber)?.intValue ?? 1)
                } else if fn == "ready" {
                    self.nextReady = true
                }
                return
            }
            if senderWV === self.prevWebView {
                if fn == "page" {
                    self.prevTotalPages = max(1, (args.dropFirst().first as? NSNumber)?.intValue ?? 1)
                } else if fn == "ready" {
                    self.prevReady = true
                }
                return
            }
            switch fn {
            case "page":
                let cur = (args.first as? NSNumber)?.intValue ?? 1
                let tot = (args.dropFirst().first as? NSNumber)?.intValue ?? 1
                self.currentPage = cur
                self.totalPages = tot
                self.onPage?(cur, tot)
            case "selState":
                self.isSelectionActive = ((args.first as? NSNumber)?.intValue ?? 0) != 0
            case "popState":
                self.isPopupOpen = ((args.first as? NSNumber)?.intValue ?? 0) != 0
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
            case "translate":
                if let text = args.first as? String { self.onTranslate?(text) }
            case "share":
                if let text = args.first as? String { self.onShare?(text) }
            case "openImage":
                if let src = args.first as? String { self.onOpenImage?(src) }
            case "edge":
                let dir = (args.first as? NSNumber)?.intValue ?? 1
                let y = (args.dropFirst().first as? NSNumber)?.floatValue ?? 0.5
                self.onEdge?(dir, y)
            case "turn":
                let dir = (args.first as? NSNumber)?.intValue ?? 1
                self.performTurnAnimation(dir: dir)
            case "link":
                if let u = args.first as? String { self.onLink?(u) }
            case "jump":
                self.onJump?()
            case "ready":
                self.finishChapterTransition()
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

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        DispatchQueue.main.async {
            if webView === self.nextWebView {
                self.nextReady = false
                self.nextLoadKey = ""
                return
            }
            if webView === self.prevWebView {
                self.prevReady = false
                self.prevLoadKey = ""
                return
            }
            self.cleanupDragViews()
            self.pendingEdgeOverlay?.sheet.removeFromSuperview()
            self.pendingEdgeOverlay?.dim.removeFromSuperview()
            self.pendingEdgeOverlay = nil
            self.onWebProcessTerminated?()
        }
    }

    func eval(_ js: String) {
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    func evalAll(_ js: String) {
        webView?.evaluateJavaScript(js, completionHandler: nil)
        nextWebView?.evaluateJavaScript(js, completionHandler: nil)
        prevWebView?.evaluateJavaScript(js, completionHandler: nil)
    }

    private func makeCoverOverlay(for wv: WKWebView) -> (sheet: UIView, dim: UIView)? {
        let host = containerView ?? wv
        guard host.bounds.width > 0, host.bounds.height > 0 else { return nil }
        wv.transform = .identity
        guard let snap = wv.snapshotView(afterScreenUpdates: false) else { return nil }

        let dim = UIView(frame: host.bounds)
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.12)
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.isUserInteractionEnabled = false

        let sheet = UIView(frame: host.bounds)
        sheet.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sheet.isUserInteractionEnabled = false
        sheet.layer.shadowColor = UIColor.black.cgColor
        sheet.layer.shadowOpacity = 0.26
        sheet.layer.shadowRadius = 22
        sheet.layer.shadowOffset = CGSize(width: 6, height: 0)

        let card = UIView(frame: sheet.bounds)
        card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        card.layer.cornerRadius = 42
        card.layer.cornerCurve = .continuous
        card.layer.masksToBounds = true
        card.clipsToBounds = true
        snap.frame = card.bounds
        snap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        card.addSubview(snap)
        sheet.addSubview(card)

        host.addSubview(dim)
        host.addSubview(sheet)
        return (sheet, dim)
    }

    private func makeDragTransform(_ offset: CGFloat, vertical: Bool) -> CGAffineTransform {
        vertical ? CGAffineTransform(translationX: 0, y: offset) : CGAffineTransform(translationX: offset, y: 0)
    }

    private func makeUnderneathTransform(progress: CGFloat, dir: Int, vertical: Bool) -> CGAffineTransform {
        let p = max(0, min(1, progress))
        let shift = CGFloat(dir) * 28 * (1 - p)
        let scale = 0.978 + 0.022 * p
        let tx = vertical ? 0 : shift
        let ty = vertical ? shift : 0
        return CGAffineTransform(translationX: tx, y: ty).scaledBy(x: scale, y: scale)
    }

    private func canTurn(dir: Int) -> Bool {
        if dir > 0 { return currentPage < totalPages || hasNextChapter }
        return currentPage > 1 || hasPrevChapter
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let host = containerView,
              pagedMode,
              (turnStyle == .cover || turnStyle == .curl),
              !isSelectionActive,
              !isPopupOpen,
              pendingEdgeOverlay == nil,
              dragSheet == nil else {
            return false
        }
        let loc = pan.location(in: host)
        if loc.y > host.bounds.height - 26 { return false }
        let v = pan.velocity(in: host)
        let t = pan.translation(in: host)
        let vec = (abs(v.x) + abs(v.y) > 0) ? v : t
        let vertical = abs(vec.y) > abs(vec.x)
        if vertical && (loc.y < 28 || loc.y > host.bounds.height - 28) { return false }
        let dir = (vertical ? vec.y : vec.x) < 0 ? 1 : -1
        return canTurn(dir: dir)
    }

    @objc func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let host = containerView else { return }
        switch pan.state {
        case .began:
            let v = pan.velocity(in: host)
            let t = pan.translation(in: host)
            let vec = (abs(v.x) + abs(v.y) > 0) ? v : t
            let vertical = abs(vec.y) > abs(vec.x)
            let dir = (vertical ? vec.y : vec.x) < 0 ? 1 : -1
            let isEdge = (dir > 0 && currentPage >= totalPages) || (dir < 0 && currentPage <= 1)
            let len = vertical ? host.bounds.height : host.bounds.width
            beginNativePan(dir: dir, length: len, isEdge: isEdge, vertical: vertical)
        case .changed:
            let t = pan.translation(in: host)
            updateInteractiveTurn(x: t.x, y: t.y)
        case .ended, .cancelled, .failed:
            let t = pan.translation(in: host)
            let v = pan.velocity(in: host)
            let delta = dragVertical ? t.y : t.x
            let vel = dragVertical ? v.y : v.x
            endNativePan(delta: delta, velocityPtsPerSec: vel, cancelled: pan.state != .ended)
        default:
            break
        }
    }

    private func beginNativePan(dir: Int, length: CGFloat, isEdge: Bool, vertical: Bool) {
        guard let wv = webView, let host = containerView else { return }
        cleanupDragViews()
        dragDir = dir
        dragVertical = vertical
        dragWidth = length > 0 ? length : max(1, vertical ? wv.bounds.height : wv.bounds.width)
        dragStartX = 0
        dragIsEdge = isEdge

        if turnStyle == .curl {
            if let snap = wv.snapshotView(afterScreenUpdates: false) {
                snap.frame = wv.bounds
                snap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                wv.addSubview(snap)
                dragSheet = snap
            }
            if !isEdge {
                wv.evaluateJavaScript("window.Reader && window.Reader.stepTurn(\(dir));", completionHandler: nil)
            }
            return
        }

        let targetUnderneath: WKWebView
        if isEdge && dir > 0, nextReady, let nwv = nextWebView {
            targetUnderneath = nwv
        } else if isEdge && dir < 0, prevReady, let pwv = prevWebView {
            targetUnderneath = pwv
        } else {
            targetUnderneath = wv
        }

        if let overlay = makeCoverOverlay(for: wv) {
            overlay.dim.backgroundColor = UIColor.black.withAlphaComponent(0.15)
            overlay.sheet.layer.shadowOpacity = 0.20
            overlay.sheet.layer.shadowRadius = 24
            overlay.sheet.layer.shadowOffset = vertical ? CGSize(width: 0, height: dir > 0 ? 6 : -6) : CGSize(width: dir > 0 ? 6 : -6, height: 0)
            dragSheet = overlay.sheet
            dragDim = overlay.dim
            dragUnderneathWV = targetUnderneath
            if targetUnderneath !== wv {
                targetUnderneath.frame = host.bounds
                targetUnderneath.isHidden = false
                host.insertSubview(targetUnderneath, belowSubview: overlay.dim)
                wv.isHidden = true
            }
            targetUnderneath.transform = makeUnderneathTransform(progress: 0, dir: dir, vertical: vertical)
        }
        if !isEdge {
            wv.evaluateJavaScript("window.Reader && window.Reader.stepTurn(\(dir));", completionHandler: nil)
        }
    }

    private func promotePreloadedChapter(dir: Int, newWV: WKWebView) -> (spine: Int, page: Int, total: Int)? {
        guard let oldWV = webView, let host = containerView else { return nil }
        let oldSpine = activeSpineIndex
        let oldTotal = totalPages

        let newSpine: Int
        let newTotal: Int
        let newPage: Int
        if dir > 0 {
            guard let s = nextSpineIndex else { return nil }
            newSpine = s
            newTotal = max(1, nextTotalPages)
            newPage = 1
            let recycledPrev = prevWebView
            prevWebView = oldWV
            prevSpineIndex = oldSpine
            prevTotalPages = max(1, oldTotal)
            prevReady = true
            prevLoadKey = ""
            nextWebView = recycledPrev
            nextSpineIndex = nil
            nextTotalPages = 1
            nextReady = false
            nextLoadKey = ""
        } else {
            guard let s = prevSpineIndex else { return nil }
            newSpine = s
            newTotal = max(1, prevTotalPages)
            newPage = newTotal
            let recycledNext = nextWebView
            nextWebView = oldWV
            nextSpineIndex = oldSpine
            nextTotalPages = max(1, oldTotal)
            nextReady = true
            nextLoadKey = ""
            prevWebView = recycledNext
            prevSpineIndex = nil
            prevTotalPages = 1
            prevReady = false
            prevLoadKey = ""
        }

        oldWV.isHidden = true
        oldWV.isUserInteractionEnabled = false
        oldWV.scrollView.isScrollEnabled = false
        oldWV.transform = .identity

        newWV.isHidden = false
        newWV.isUserInteractionEnabled = true
        newWV.scrollView.isScrollEnabled = !(pagedMode && (turnStyle == .cover || turnStyle == .curl))
        host.bringSubviewToFront(newWV)
        if let dim = dragDim { host.bringSubviewToFront(dim) }
        if let sheet = dragSheet { host.bringSubviewToFront(sheet) }

        webView = newWV
        activeSpineIndex = newSpine
        currentPage = newPage
        totalPages = newTotal
        return (newSpine, newPage, newTotal)
    }

    private func endNativePan(delta: CGFloat, velocityPtsPerSec: CGFloat, cancelled: Bool) {
        guard let wv = webView, let sheet = dragSheet else {
            cleanupDragViews()
            return
        }
        let underWV = dragUnderneathWV ?? wv
        let hasPreloadedUnderneath = (underWV !== wv)
        let vertical = dragVertical
        let w = dragWidth > 0 ? dragWidth : max(1, vertical ? wv.bounds.height : wv.bounds.width)
        let dir = dragDir
        let threshold = vertical ? min(w * 0.12, 95) : w * 0.22
        let velThreshold: CGFloat = vertical ? 240 : 320
        let commit = !cancelled && (dir > 0 ? (delta < -threshold || velocityPtsPerSec < -velThreshold) : (delta > threshold || velocityPtsPerSec > velThreshold))

        if turnStyle == .curl {
            if commit {
                if dragIsEdge {
                    cleanupDragViews()
                    onEdge?(dir, 0.5)
                    return
                }
                let opt: UIView.AnimationOptions = dir > 0 ? .transitionCurlUp : .transitionCurlDown
                UIView.transition(with: wv, duration: 0.40, options: [opt, .allowUserInteraction]) {
                    sheet.removeFromSuperview()
                } completion: { _ in
                    self.cleanupDragViews()
                }
            } else {
                if !dragIsEdge {
                    wv.evaluateJavaScript("window.Reader && window.Reader.revertTurn(\(dir));", completionHandler: nil)
                }
                cleanupDragViews()
            }
            return
        }

        guard let dim = dragDim else {
            cleanupDragViews()
            return
        }

        let epoch = dragEpoch
        let targetOffset: CGFloat = dir > 0 ? -(w + 24) : (w + 24)
        let rem = commit ? abs(targetOffset - delta) : abs(delta)
        let springVel = min(12, abs(velocityPtsPerSec) / max(80, rem))

        if commit {
            if dragIsEdge && hasPreloadedUnderneath, let promoted = promotePreloadedChapter(dir: dir, newWV: underWV) {
                UIView.animate(
                    withDuration: 0.42,
                    delay: 0,
                    usingSpringWithDamping: 0.92,
                    initialSpringVelocity: springVel,
                    options: [.allowUserInteraction, .beginFromCurrentState],
                    animations: {
                        sheet.transform = self.makeDragTransform(targetOffset, vertical: vertical)
                        underWV.transform = .identity
                        dim.alpha = 0
                    },
                    completion: { _ in
                        if self.dragEpoch == epoch { self.cleanupDragViews() }
                    }
                )
                onChapterPromoted?(promoted.spine, promoted.page, promoted.total)
                return
            }
            if dragIsEdge {
                pendingEdgeOverlay?.sheet.removeFromSuperview()
                pendingEdgeOverlay?.dim.removeFromSuperview()
                pendingEdgeOverlay = (sheet, dim, dir)
                dragEpoch += 1
                dragSheet = nil
                dragDim = nil
                dragUnderneathWV = nil
                dragStartX = nil
                dragDir = 0
                dragIsEdge = false
                dragVertical = false
                UIView.animate(
                    withDuration: 0.42,
                    delay: 0,
                    usingSpringWithDamping: 0.92,
                    initialSpringVelocity: springVel,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    sheet.transform = self.makeDragTransform(targetOffset, vertical: vertical)
                    underWV.transform = .identity
                }
                onEdge?(dir, 0.5)
                return
            }
            UIView.animate(
                withDuration: 0.42,
                delay: 0,
                usingSpringWithDamping: 0.92,
                initialSpringVelocity: springVel,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: {
                    sheet.transform = self.makeDragTransform(targetOffset, vertical: vertical)
                    underWV.transform = .identity
                    dim.alpha = 0
                },
                completion: { _ in
                    if self.dragEpoch == epoch { self.cleanupDragViews() }
                }
            )
        } else {
            let wasEdge = dragIsEdge
            UIView.animate(
                withDuration: 0.36,
                delay: 0,
                usingSpringWithDamping: 0.94,
                initialSpringVelocity: springVel,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: {
                    sheet.transform = .identity
                    underWV.transform = self.makeUnderneathTransform(progress: 0, dir: dir, vertical: vertical)
                    dim.alpha = 1
                },
                completion: { _ in
                    guard self.dragEpoch == epoch else { return }
                    if hasPreloadedUnderneath {
                        wv.isHidden = false
                        underWV.isHidden = true
                        underWV.transform = .identity
                        self.cleanupDragViews()
                    } else if !wasEdge {
                        wv.evaluateJavaScript("window.Reader && window.Reader.revertTurn(\(dir));") { _, _ in
                            DispatchQueue.main.async {
                                if self.dragEpoch == epoch { self.cleanupDragViews() }
                            }
                        }
                    } else {
                        self.cleanupDragViews()
                    }
                }
            )
        }
    }

    private func cleanupDragViews() {
        dragEpoch += 1
        if let under = dragUnderneathWV, under !== webView {
            under.isHidden = true
            under.transform = .identity
        }
        dragUnderneathWV = nil
        webView?.isHidden = false
        webView?.transform = .identity
        webView?.alpha = 1
        dragSheet?.removeFromSuperview()
        dragDim?.removeFromSuperview()
        dragSheet = nil
        dragDim = nil
        dragStartX = nil
        dragDir = 0
        dragIsEdge = false
        dragVertical = false
    }

    func cancelActiveDrag(keepPendingEdge: Bool = false) {
        let hadDrag = dragSheet != nil
        let dir = dragDir
        let wasEdge = dragIsEdge
        cleanupDragViews()
        if !keepPendingEdge {
            pendingEdgeOverlay?.sheet.removeFromSuperview()
            pendingEdgeOverlay?.dim.removeFromSuperview()
            pendingEdgeOverlay = nil
        }
        if hadDrag && !wasEdge && dir != 0 {
            webView?.evaluateJavaScript("window.Reader && window.Reader.revertTurn(\(dir));", completionHandler: nil)
        }
    }

    func prepareChapterTransition(dir: Int) {
        guard let wv = webView, turnStyle == .cover else { return }
        if pendingEdgeOverlay != nil { return }
        if let overlay = makeCoverOverlay(for: wv) {
            overlay.dim.backgroundColor = UIColor.black.withAlphaComponent(0.15)
            overlay.sheet.layer.shadowOpacity = 0.20
            overlay.sheet.layer.shadowRadius = 24
            overlay.sheet.layer.shadowOffset = CGSize(width: 4, height: 0)
            pendingEdgeOverlay = (overlay.sheet, overlay.dim, dir)
            wv.transform = makeUnderneathTransform(progress: 0, dir: dir, vertical: false)
            let targetX: CGFloat = dir > 0 ? -(wv.bounds.width + 24) : (wv.bounds.width + 24)
            UIView.animate(
                withDuration: 0.42,
                delay: 0,
                usingSpringWithDamping: 0.92,
                initialSpringVelocity: 0.6,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                overlay.sheet.transform = CGAffineTransform(translationX: targetX, y: 0)
                wv.transform = .identity
            }
        }
    }

    private func finishChapterTransition() {
        webView?.transform = .identity
        guard let edge = pendingEdgeOverlay else { return }
        pendingEdgeOverlay = nil
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
            edge.dim.alpha = 0
        }, completion: { _ in
            edge.sheet.removeFromSuperview()
            edge.dim.removeFromSuperview()
        })
    }

    private func updateInteractiveTurn(x: CGFloat, y: CGFloat) {
        if turnStyle == .curl { return }
        guard let sheet = dragSheet, let dim = dragDim, dragWidth > 0 else { return }
        let coord = dragVertical ? y : x
        if dragStartX == nil { dragStartX = coord }
        let delta = coord - (dragStartX ?? coord)
        let clamped: CGFloat
        if dragDir > 0 {
            clamped = min(0, max(-dragWidth, delta))
        } else {
            clamped = max(0, min(dragWidth, delta))
        }
        sheet.transform = makeDragTransform(clamped, vertical: dragVertical)
        let progress = min(1, abs(clamped) / dragWidth)
        dim.alpha = max(0, 1 - progress)
        (dragUnderneathWV ?? webView)?.transform = makeUnderneathTransform(progress: progress, dir: dragDir, vertical: dragVertical)
    }

    private func performTurnAnimation(dir: Int) {
        guard let wv = webView else { return }
        cleanupDragViews()
        guard turnStyle == .curl || turnStyle == .cover else {
            wv.evaluateJavaScript("window.Reader && window.Reader.commitTurn();", completionHandler: nil)
            return
        }

        if turnStyle == .curl {
            guard let snap = wv.snapshotView(afterScreenUpdates: false) else {
                wv.evaluateJavaScript("window.Reader && window.Reader.commitTurn();", completionHandler: nil)
                return
            }
            snap.frame = wv.bounds
            snap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            wv.addSubview(snap)
            wv.evaluateJavaScript("window.Reader && window.Reader.commitTurn();", completionHandler: nil)

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak wv] in
                guard let wv else { snap.removeFromSuperview(); return }
                let opt: UIView.AnimationOptions = dir > 0 ? .transitionCurlUp : .transitionCurlDown
                UIView.transition(with: wv, duration: 0.42, options: [opt, .allowUserInteraction]) {
                    snap.removeFromSuperview()
                }
            }
            return
        }

        guard let overlay = makeCoverOverlay(for: wv) else {
            wv.evaluateJavaScript("window.Reader && window.Reader.commitTurn();", completionHandler: nil)
            return
        }
        overlay.dim.backgroundColor = UIColor.black.withAlphaComponent(0.15)
        overlay.sheet.layer.shadowOpacity = 0.20
        overlay.sheet.layer.shadowRadius = 24
        overlay.sheet.layer.shadowOffset = CGSize(width: 4, height: 0)
        wv.transform = makeUnderneathTransform(progress: 0, dir: dir, vertical: false)
        wv.evaluateJavaScript("window.Reader && window.Reader.commitTurn();") { [weak wv] _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) {
                guard let wv else {
                    overlay.sheet.removeFromSuperview()
                    overlay.dim.removeFromSuperview()
                    return
                }
                let targetX: CGFloat = dir > 0 ? -(wv.bounds.width + 24) : (wv.bounds.width + 24)
                UIView.animate(
                    withDuration: 0.42,
                    delay: 0,
                    usingSpringWithDamping: 0.92,
                    initialSpringVelocity: 0.6,
                    options: [.allowUserInteraction, .beginFromCurrentState],
                    animations: {
                        overlay.sheet.transform = CGAffineTransform(translationX: targetX, y: 0)
                        wv.transform = .identity
                        overlay.dim.alpha = 0
                    },
                    completion: { _ in
                        wv.transform = .identity
                        overlay.sheet.removeFromSuperview()
                        overlay.dim.removeFromSuperview()
                    }
                )
            }
        }
    }
}

struct ReaderWebView: UIViewRepresentable {
    let html: String
    let baseURL: URL?
    let loadToken: String
    let turnStyle: TurnStyle
    let controller: ReaderWebBridgeController

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        container.clipsToBounds = true
        controller.containerView = container

        let wv = controller.makeConfiguredWebView()
        container.addSubview(wv)
        let pan = UIPanGestureRecognizer(target: controller, action: #selector(ReaderWebBridgeController.handlePan(_:)))
        pan.delegate = controller
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        container.addGestureRecognizer(pan)
        controller.webView = wv
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        controller.turnStyle = turnStyle
        if let wv = controller.webView {
            wv.scrollView.isScrollEnabled = !(controller.pagedMode && (turnStyle == .cover || turnStyle == .curl))
        }
        if controller.lastToken != loadToken, let wv = controller.webView {
            controller.lastToken = loadToken
            wv.loadHTMLString(html, baseURL: baseURL)
        }
    }
}
