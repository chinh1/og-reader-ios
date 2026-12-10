import Foundation

struct ChapterDoc {
    let url: String
    let bodyHtml: String
    let bodyClass: String
    let stylesheets: [String]
    let inlineCss: String
}

struct PageHighlight: Codable {
    let id: String
    let text: String
    let color: String
    let anchor: String?
}

struct ReaderJSConfig: Codable {
    let paged: Bool
    let fontPx: Int
    let lineHeight: Float
    let start: Float
    let anchor: String?
    let padTop: Int
    let padBottom: Int
    let padLeft: Int
    let padRight: Int
    let turn: String
    let fontFamily: String
    let highlights: [PageHighlight]
    let focus: String?
    let find: String?
    let findNth: Int
    let animate: Bool
    let spread: Bool
    let weight: Int
    let colors: [String]
    let docUrl: String
    let head: String
    let headShow: Bool
    let hasPrev: Bool
    let hasNext: Bool
    let liftHeads: Bool
    let tr: [String: String]?
    let pair: Bool
    let bookLang: String?
    let trLang: String?
}

enum ChapterLoader {
    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"
    ]

    static func load(bookId: String, path: String) -> ChapterDoc {
        let fileURL = BookStore.shared.contentDir(for: bookId).appendingPathComponent(path)
        let raw = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        let dir = EpubParser.dirOf(path)

        let head = firstCapture(#"(?is)<head\b[^>]*>(.*?)</head>"#, in: raw) ?? ""
        var sheets: [String] = []
        if let linkRe = try? NSRegularExpression(pattern: #"(?is)<link\b([^>]*)/?>"#) {
            let ns = head as NSString
            for m in linkRe.matches(in: head, range: NSRange(location: 0, length: ns.length)) {
                let attrs = ns.substring(with: m.range(at: 1))
                let rel = (attr(attrs, "rel") ?? "").lowercased()
                guard rel.contains("stylesheet"), !rel.contains("alternate"),
                      let href = attr(attrs, "href"),
                      !href.hasPrefix("http:"), !href.hasPrefix("https:") else { continue }
                let resolved = EpubParser.resolve(dir: dir, href: href)
                sheets.append(BookStore.shared.contentURL(bookId: bookId, path: resolved))
            }
        }

        let inlineCss = allCaptures(#"(?is)<style\b[^>]*>(.*?)</style>"#, in: head).joined(separator: "\n")

        var body: String
        var bodyClass = ""
        if let bodyMatch = firstTwoCaptures(#"(?is)<body\b([^>]*)>(.*?)</body>"#, in: raw) {
            bodyClass = attr(bodyMatch.0, "class") ?? ""
            body = bodyMatch.1
        } else {
            body = raw.replacingOccurrences(of: #"(?is)<head\b[^>]*>.*?</head>"#, with: "", options: .regularExpression)
        }

        body = body.replacingOccurrences(of: #"(?is)<script\b.*?</script>|<script\b[^>]*/>"#, with: "", options: .regularExpression)
        body = expandSelfClosingTags(body)
        // Rewrite relative src attributes for images/svgs to ogreader:// URLs if needed, though baseURL handles relative paths too.
        return ChapterDoc(
            url: BookStore.shared.contentURL(bookId: bookId, path: path),
            bodyHtml: body,
            bodyClass: bodyClass,
            stylesheets: sheets,
            inlineCss: inlineCss.replacingOccurrences(of: "</", with: "<\\/")
        )
    }

    private static func expandSelfClosingTags(_ html: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"<([a-zA-Z][\w:-]*)(\s[^<>]*?)?/>"#) else { return html }
        let ns = html as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let tag = ns.substring(with: m.range(at: 1))
            let attrs = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
            if voidTags.contains(tag.lowercased()) {
                out += ns.substring(with: m.range)
            } else {
                out += "<\(tag)\(attrs)></\(tag)>"
            }
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private static func attr(_ attrs: String, _ name: String) -> String? {
        firstCapture(#"(?i)(?:^|\s)\#(name)\s*=\s*["']([^"']*)["']"#, in: attrs)
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
        return (text as NSString).substring(with: m.range(at: 1))
    }

    private static func firstTwoCaptures(_ pattern: String, in text: String) -> (String, String)? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
        let ns = text as NSString
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    private static func allCaptures(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }
}

enum ReaderHtmlBuilder {
    static let highlightColors = ["#FFF08A", "#B8F2C6", "#FFB3AE", "#AED4FF", "#E2C4FF"]

    private static func loadResource(_ name: String, ext: String) -> String {
        if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "reader")
            ?? Bundle.main.url(forResource: name, withExtension: ext) {
            return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        return ""
    }

    private static let baseCSS = loadResource("base", ext: "css")
    private static let overridesCSS = loadResource("overrides", ext: "css")
    private static let pageJS = loadResource("page", ext: "js")

    private static let bridgeShimJS = """
    window.Oasis = {
      _post: function(fn, args) {
        try {
          window.webkit.messageHandlers.oasis.postMessage({ fn: fn, args: Array.prototype.slice.call(args) });
        } catch(e) {}
      },
      page: function() { this._post('page', arguments); },
      progress: function() { this._post('progress', arguments); },
      tap: function() { this._post('tap', arguments); },
      addHighlight: function() { this._post('addHighlight', arguments); },
      tapHighlight: function() { this._post('tapHighlight', arguments); },
      openImage: function() { this._post('openImage', arguments); },
      edge: function() { this._post('edge', arguments); },
      link: function() { this._post('link', arguments); },
      jump: function() { this._post('jump', arguments); },
      turn: function() { this._post('turn', arguments); },
      dragStart: function() { this._post('dragStart', arguments); },
      dragMove: function() { this._post('dragMove', arguments); },
      dragEnd: function() { this._post('dragEnd', arguments); },
      lookup: function() { this._post('lookup', arguments); },
      translate: function() { this._post('translate', arguments); },
      share: function() { this._post('share', arguments); },
      ready: function() { this._post('ready', arguments); },
      cover: function() { this._post('cover', arguments); },
      copy: function() { this._post('copy', arguments); },
      trMissing: function() { this._post('trMissing', arguments); },
      selState: function() { this._post('selState', arguments); },
      popState: function() { this._post('popState', arguments); }
    };
    """

    private static let ttsDeclJS: String = """
    var TTS_END = '.!?。！？…', TTS_CLOSE = '.!?。！？…"\\'”’」』)]）〉》';
    var TTS_QEND = '"\\'”’」』)]）〉》';
    var TTS_OPEN = '“‘「『（〈《([', TTS_LONG = 250, TTS_HARD = 400, TTS_MIN = 30;
    var TTS_LABEL = /(?:제\\s?[0-9]+\\s?[장부편권화절]|[0-9]+\\s?[장부편]|(?:part|chapter|book)\\s*[0-9IVXivx]+|[\\u2460-\\u2473]|[\\u2160-\\u216B]|[0-9]+\\.?|prologue|epilogue|프롤로그|에필로그)/i;
    var TTS_LEAD = /(?:제\\s?[0-9]+\\s?[장부편권화절]|[0-9]+\\s?[장부편]|(?:part|chapter|book)\\s*[0-9IVXivx]+|[\\u2460-\\u2473]|[\\u2160-\\u216B]|[0-9]+\\.|prologue|epilogue|프롤로그|에필로그)(?=\\s+\\S)/i;
    var TTS_COMMA = ',，、';
    """

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func build(
        doc: ChapterDoc,
        config: ReaderJSConfig,
        fontCssHref: String?,
        publisherStyle: Bool,
        theme: ReaderTheme
    ) -> String {
        let cfgData = (try? JSONEncoder().encode(config)) ?? Data("{}".utf8)
        let cfgJson = (String(data: cfgData, encoding: .utf8) ?? "{}").replacingOccurrences(of: "</", with: "<\\/")
        let fontLink = fontCssHref.map { "<link rel=\"stylesheet\" href=\"\(esc($0))\">" } ?? ""
        let bookCss: String
        if !publisherStyle {
            bookCss = ""
        } else {
            let links = doc.stylesheets.map { "<link rel=\"stylesheet\" href=\"\(esc($0))\">" }.joined(separator: "\n")
            let inline = doc.inlineCss.isEmpty ? "" : "\n<style>\(doc.inlineCss)</style>"
            bookCss = links + inline
        }
        let scriptBody = pageJS
            .replacingOccurrences(of: "__OG_TTS_DECL__", with: ttsDeclJS)
            .replacingOccurrences(of: "__OG_CFG__", with: cfgJson)

        let htmlClasses = [
            config.paged ? "paged" : "",
            publisherStyle ? "pub" : "plain",
            theme.dark ? "dark" : ""
        ].filter { !$0.isEmpty }.joined(separator: " ")

        return """
        <!doctype html>
        <html lang="ko" class="\(htmlClasses)" style="\(theme.cssVarsInline)">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        \(fontLink)
        <style>\(baseCSS)</style>
        \(bookCss)
        <style>\(overridesCSS)</style>
        </head>
        <body>
        <div id="vp">
        <div id="book">
          <div id="content" class="\(esc(doc.bodyClass))">\(doc.bodyHtml)</div>
          <div id="chapnav"><button id="cprev">◀ 이전 장</button><button id="cnext">다음 장 ▶</button></div>
        </div>
        </div>
        <div id="hlbar"></div>
        <div id="hlstart"></div>
        <div id="hlstrip"><div class="sm"></div><div class="sx"><div class="st"></div><div class="ss"></div></div><button id="hlcancel">취소</button></div>
        <div id="notepop"><div class="nbody"></div><div class="nbar"><button id="ngo">본문에서 보기</button><button id="nclose">닫기</button></div></div>
        <div id="rhead"></div>
        <script>
        \(bridgeShimJS)
        \(scriptBody)
        </script>
        </body>
        </html>
        """
    }
}
