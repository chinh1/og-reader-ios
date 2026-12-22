import Foundation
import ImageIO
import PDFKit
import UIKit
import ZIPFoundation

// MARK: - EPUB Parser

enum EpubParser {
    struct ManifestItem {
        let id: String
        let path: String
        let mediaType: String
        let properties: String
    }

    static func parse(root: URL) throws -> EpubPackage {
        let fm = FileManager.default
        let containerURL = root.appendingPathComponent("META-INF/container.xml")
        guard fm.fileExists(atPath: containerURL.path),
              let containerText = try? String(contentsOf: containerURL, encoding: .utf8),
              let opfPath = findRootfile(in: containerText) else {
            throw NSError(domain: "EpubParser", code: 1, userInfo: [NSLocalizedDescriptionKey: "EPUB이 아닙니다 (container.xml/OPF 없음)"])
        }

        let opfURL = root.appendingPathComponent(opfPath)
        guard fm.fileExists(atPath: opfURL.path),
              let opfData = try? Data(contentsOf: opfURL) else {
            throw NSError(domain: "EpubParser", code: 2, userInfo: [NSLocalizedDescriptionKey: "OPF 파일을 찾을 수 없습니다: \(opfPath)"])
        }

        let opfDir = (opfPath as NSString).deletingLastPathComponent
        let prefix = opfDir.isEmpty ? "" : "\(opfDir)/"

        let opfDelegate = OPFXMLParser(opfDir: prefix)
        let parser = XMLParser(data: opfData)
        parser.shouldProcessNamespaces = true
        parser.delegate = opfDelegate
        parser.parse()

        var spine: [SpineItem] = []
        for (idref, linear) in opfDelegate.spineRefs {
            guard let item = opfDelegate.manifest[idref] else { continue }
            let fileURL = root.appendingPathComponent(item.path)
            guard fm.fileExists(atPath: fileURL.path) else { continue }
            let chars = visibleChars(at: fileURL)
            spine.append(SpineItem(
                path: item.path,
                mediaType: item.mediaType.isEmpty ? "application/xhtml+xml" : item.mediaType,
                chars: chars,
                linear: linear
            ))
        }

        if spine.isEmpty {
            throw NSError(domain: "EpubParser", code: 3, userInfo: [NSLocalizedDescriptionKey: "읽을 본문이 없습니다 (spine 비어 있음)"])
        }

        let navItem = opfDelegate.manifest.values.first { $0.properties.split(separator: " ").contains("nav") }
        let ncxItem = opfDelegate.tocId.flatMap { opfDelegate.manifest[$0] }
            ?? opfDelegate.manifest.values.first { $0.mediaType == "application/x-dtbncx+xml" }

        var toc: [TocItem] = []
        if let nav = navItem {
            toc = parseNav(root: root, path: nav.path)
        }
        if toc.isEmpty, let ncx = ncxItem {
            toc = parseNcx(root: root, path: ncx.path)
        }

        let coverItem = opfDelegate.manifest.values.first { $0.properties.split(separator: " ").contains("cover-image") }
            ?? opfDelegate.coverId.flatMap { opfDelegate.manifest[$0] }.flatMap { $0.mediaType.hasPrefix("image/") ? $0 : nil }
            ?? opfDelegate.manifest.values.first {
                $0.mediaType.hasPrefix("image/") &&
                ($0.id.localizedCaseInsensitiveContains("cover") || $0.path.localizedCaseInsensitiveContains("cover"))
            }

        var coverPath = coverItem?.path
        if let cp = coverPath, !fm.fileExists(atPath: root.appendingPathComponent(cp).path) {
            coverPath = nil
        }
        if coverPath == nil {
            coverPath = firstImage(in: root, spinePath: spine[0].path)
        }

        let title = opfDelegate.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = opfURL.deletingLastPathComponent().lastPathComponent
        return EpubPackage(
            title: (title?.isEmpty == false ? title! : (fallbackName.isEmpty ? "제목 없음" : fallbackName)),
            author: opfDelegate.creators.isEmpty ? nil : opfDelegate.creators.joined(separator: ", "),
            language: opfDelegate.language,
            identifier: opfDelegate.identifier,
            spine: spine,
            toc: toc,
            coverPath: coverPath
        )
    }

    static func extraMeta(root: URL) -> [String: String] {
        guard let container = try? String(contentsOf: root.appendingPathComponent("META-INF/container.xml"), encoding: .utf8),
              let opfPath = findRootfile(in: container),
              let opf = try? String(contentsOf: root.appendingPathComponent(opfPath), encoding: .utf8) else {
            return [:]
        }
        func all(_ tag: String) -> [String] {
            let pattern = "<dc:\(tag)\\b[^>]*>([\\s\\S]*?)</dc:\(tag)>"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
            let ns = opf as NSString
            return regex.matches(in: opf, range: NSRange(location: 0, length: ns.length)).compactMap { m in
                let raw = ns.substring(with: m.range(at: 1))
                let stripped = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&quot;", with: "\"")
                    .replacingOccurrences(of: "&#39;", with: "'")
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return stripped.isEmpty ? nil : stripped
            }
        }
        var res: [String: String] = [:]
        if let v = all("publisher").first { res["출판사"] = v }
        if let v = all("date").first { res["발행일"] = String(v.prefix(10)) }
        if let v = all("language").first { res["언어"] = v }
        let subjects = all("subject")
        if !subjects.isEmpty { res["분류"] = subjects.joined(separator: ", ") }
        if let v = all("description").first { res["소개"] = v }
        return res
    }

    static func resolve(dir: String, href: String) -> String {
        let baseHref = href.split(separator: "#", maxSplits: 1).first.map(String.init) ?? href
        let noQuery = baseHref.split(separator: "?", maxSplits: 1).first.map(String.init) ?? baseHref
        let clean = noQuery.removingPercentEncoding ?? noQuery
        if clean.isEmpty { return dir.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        let combined = clean.hasPrefix("/") ? String(clean.dropFirst()) : dir + clean
        var parts: [String] = []
        for seg in combined.split(separator: "/") {
            let s = String(seg)
            if s.isEmpty || s == "." { continue }
            if s == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else {
                parts.append(s)
            }
        }
        return parts.joined(separator: "/")
    }

    static func dirOf(_ path: String) -> String {
        let dir = (path as NSString).deletingLastPathComponent
        return dir.isEmpty ? "" : "\(dir)/"
    }

    private static func findRootfile(in xml: String) -> String? {
        let pattern = #"<(?:\w+:)?rootfile\b[^>]*\bfull-path\s*=\s*["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: xml, range: NSRange(location: 0, length: (xml as NSString).length)) else {
            return nil
        }
        let raw = (xml as NSString).substring(with: match.range(at: 1))
        return raw.removingPercentEncoding ?? raw
    }

    private static func visibleChars(at url: URL) -> Int {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return 1 }
        let stripped = text
            .replacingOccurrences(of: "(?is)<script\\b.*?</script>|<style\\b.*?</style>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return max(1, stripped.count)
    }

    private static func firstImage(in root: URL, spinePath: String) -> String? {
        guard let html = try? String(contentsOf: root.appendingPathComponent(spinePath), encoding: .utf8) else { return nil }
        let pattern = #"<img\b[^>]*\bsrc\s*=\s*["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)) else {
            return nil
        }
        let src = (html as NSString).substring(with: match.range(at: 1))
        let resolved = resolve(dir: dirOf(spinePath), href: src)
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(resolved).path) ? resolved : nil
    }

    private static func parseNav(root: URL, path: String) -> [TocItem] {
        guard let html = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else { return [] }
        let dir = dirOf(path)
        let navPattern = #"(?is)<nav\b[^>]*epub:type\s*=\s*["'][^"']*toc[^"']*["'][^>]*>(.*?)</nav>"#
        let scope: String
        if let re = try? NSRegularExpression(pattern: navPattern),
           let m = re.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)) {
            scope = (html as NSString).substring(with: m.range(at: 1))
        } else {
            scope = html
        }

        let tokenPattern = #"(?is)<(/?)ol\b[^>]*>|<a\b[^>]*\bhref\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#
        guard let tokenRe = try? NSRegularExpression(pattern: tokenPattern) else { return [] }
        let ns = scope as NSString
        var out: [TocItem] = []
        var olDepth = -1
        for m in tokenRe.matches(in: scope, range: NSRange(location: 0, length: ns.length)) {
            if m.range(at: 2).location == NSNotFound {
                let isClose = ns.substring(with: m.range(at: 1)) == "/"
                if isClose {
                    olDepth = max(-1, olDepth - 1)
                } else {
                    olDepth += 1
                }
                continue
            }
            let href = ns.substring(with: m.range(at: 2))
            let title = ns.substring(with: m.range(at: 3))
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let resolvedPath = resolve(dir: dir, href: href)
            let frag = href.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init)
            out.append(TocItem(title: title, path: resolvedPath, fragment: frag, level: max(0, olDepth)))
        }
        return out
    }

    private static func parseNcx(root: URL, path: String) -> [TocItem] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(path)) else { return [] }
        let delegate = NCXParser(ncxDir: dirOf(path))
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }
}

private final class OPFXMLParser: NSObject, XMLParserDelegate {
    let opfDir: String
    var title: String?
    var creators: [String] = []
    var language: String?
    var identifier: String?
    var coverId: String?
    var tocId: String?
    var manifest: [String: EpubParser.ManifestItem] = [:]
    var spineRefs: [(String, Bool)] = []

    private var inMetadata = false
    private var currentElement = ""
    private var buffer = ""

    init(opfDir: String) {
        self.opfDir = opfDir
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = elementName.lowercased()
        currentElement = name
        buffer = ""

        switch name {
        case "metadata":
            inMetadata = true
        case "meta" where inMetadata:
            if attributeDict["name"] == "cover" {
                coverId = attributeDict["content"]
            }
        case "item":
            if let id = attributeDict["id"], let href = attributeDict["href"] {
                manifest[id] = EpubParser.ManifestItem(
                    id: id,
                    path: EpubParser.resolve(dir: opfDir, href: href),
                    mediaType: attributeDict["media-type"] ?? "",
                    properties: attributeDict["properties"] ?? ""
                )
            }
        case "spine":
            tocId = attributeDict["toc"]
        case "itemref":
            if let idref = attributeDict["idref"] {
                let linear = attributeDict["linear"] != "no"
                spineRefs.append((idref, linear))
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        let val = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == "metadata" {
            inMetadata = false
        } else if inMetadata && !val.isEmpty {
            switch name {
            case "title": if title == nil { title = val }
            case "creator": creators.append(val)
            case "language": if language == nil { language = val }
            case "identifier": if identifier == nil { identifier = val }
            default: break
            }
        }
        currentElement = ""
        buffer = ""
    }
}

private final class NCXParser: NSObject, XMLParserDelegate {
    let ncxDir: String
    var items: [TocItem] = []

    private var depth = -1
    private var inText = false
    private var labelBuffer = ""
    private var pendingLabel: String?
    private var pendingSrc: String?

    init(ncxDir: String) {
        self.ncxDir = ncxDir
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = elementName.lowercased()
        if name == "navpoint" {
            depth += 1
            pendingLabel = nil
            pendingSrc = nil
        } else if name == "text" {
            inText = true
            labelBuffer = ""
        } else if name == "content" {
            pendingSrc = attributeDict["src"]
            if let label = pendingLabel, let src = pendingSrc {
                let path = EpubParser.resolve(dir: ncxDir, href: src)
                let frag = src.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init)
                items.append(TocItem(title: label, path: path, fragment: frag, level: max(0, depth)))
                pendingLabel = nil
                pendingSrc = nil
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { labelBuffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        if name == "text" {
            inText = false
            let cleaned = labelBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { pendingLabel = cleaned }
        } else if name == "navpoint" {
            depth -= 1
        }
    }
}

// MARK: - TXT to EPUB Converter

enum TxtBookConverter {
    struct Chapter {
        let title: String
        let lines: [String]
    }

    static func decode(_ data: Data) -> String {
        if data.count >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
            return String(data: data.dropFirst(3), encoding: .utf8) ?? ""
        }
        if data.count >= 2 && data[0] == 0xFF && data[1] == 0xFE {
            return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) ?? ""
        }
        if data.count >= 2 && data[0] == 0xFE && data[1] == 0xFF {
            return String(data: data.dropFirst(2), encoding: .utf16BigEndian) ?? ""
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        let cp949 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue))
        if let legacy = String(data: data, encoding: String.Encoding(rawValue: cp949)) {
            return legacy
        }
        let eucKr = CFStringConvertEncodingToNSStringEncoding(CFStringConvertIANACharSetNameToEncoding("euc-kr" as CFString))
        if let legacy2 = String(data: data, encoding: String.Encoding(rawValue: eucKr)) {
            return legacy2
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static let numPattern = #"[0-9０-９]{1,5}|[一二三四五六七八九十百千]{1,6}"#
    private static let headingPatterns: [NSRegularExpression] = [
        #"^(제\s*)?("# + numPattern + #")\s*(화|장|권|부|편|회|막|절|話|章|回)([\s.:\-–—)\]].*)?$"#,
        #"^第\s*("# + numPattern + #")\s*[章話话回節节卷部].*$"#,
        #"^(chapter|ch\.|episode|ep\.|part)\s*("# + numPattern + #")\b.*$"#,
        #"^[<\[〈《【(]\s*(제\s*)?("# + numPattern + #")\s*(화|장|회|話)?\s*[>\]〉》】)].{0,40}$"#,
        #"^#\s*("# + numPattern + #")(\s.*)?$"#,
        #"^(프롤로그|에필로그|외전|서장|종장|序章|終章|후기|작가\s*후기|작가의\s*말|prologue|epilogue|interlude)(\s*[.:\-–—]?\s*.*)?$"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    static func isHeading(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 50 else { return false }
        let range = NSRange(location: 0, length: (t as NSString).length)
        return headingPatterns.contains { $0.firstMatch(in: t, range: range) != nil }
    }

    static func split(_ text: String) -> [Chapter] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        let heads = lines.indices.filter { isHeading(lines[$0]) }

        var raw: [Chapter] = []
        if heads.count >= 3 {
            let before = Array(lines[0..<heads[0]])
            if before.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                raw.append(Chapter(title: "처음", lines: before))
            }
            for (i, h) in heads.enumerated() {
                let end = (i + 1 < heads.count) ? heads[i + 1] : lines.count
                let slice = (h + 1 < end) ? Array(lines[(h + 1)..<end]) : []
                raw.append(Chapter(title: lines[h].trimmingCharacters(in: .whitespaces), lines: slice))
            }
        } else {
            raw.append(Chapter(title: "", lines: lines))
        }

        let target = 20_000
        let maxChapter = 80_000
        var out: [Chapter] = []

        for c in raw {
            let limit = c.title.isEmpty ? target : maxChapter
            let totalLen = c.lines.reduce(0) { $0 + $1.count + 1 }
            if totalLen <= limit {
                out.append(c)
                continue
            }
            var parts: [[String]] = []
            var cur: [String] = []
            var size = 0
            let soft = c.title.isEmpty ? target : target * 2
            for l in c.lines {
                cur.append(l)
                size += l.count + 1
                if (size >= soft && l.trimmingCharacters(in: .whitespaces).isEmpty) || size >= limit * 2 {
                    parts.append(cur)
                    cur = []
                    size = 0
                }
            }
            if cur.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                parts.append(cur)
            }
            for (i, p) in parts.enumerated() {
                let title = c.title.isEmpty ? "\(i + 1)" : (i == 0 ? c.title : "\(c.title) (\(i + 1))")
                out.append(Chapter(title: title, lines: p))
            }
        }

        let filtered = out.filter { !$0.title.isEmpty || $0.lines.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) }
        return filtered.isEmpty ? [Chapter(title: "", lines: [""])] : filtered
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func write(src: URL, into: URL, title: String) throws {
        let data = try Data(contentsOf: src)
        let chapters = split(decode(data))
        let book = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "제목 없음" : title
        let fm = FileManager.default
        try fm.createDirectory(at: into.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        let oebps = into.appendingPathComponent("OEBPS")
        try fm.createDirectory(at: oebps, withIntermediateDirectories: true)

        try "application/epub+zip".write(to: into.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)
        let containerXml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        try containerXml.write(to: into.appendingPathComponent("META-INF/container.xml"), atomically: true, encoding: .utf8)

        let names = chapters.indices.map { String(format: "c%05d.xhtml", $0 + 1) }
        for (i, c) in chapters.enumerated() {
            var html = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><meta charset="UTF-8"/><title>\(esc(c.title.isEmpty ? book : c.title))</title></head><body>\n
            """
            if !c.title.isEmpty && chapters.count > 1 {
                html += "<h2>\(esc(c.title))</h2>\n"
            }
            for l in c.lines {
                let t = l.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty {
                    html += "<p>\(esc(t))</p>\n"
                }
            }
            html += "</body></html>\n"
            try html.write(to: oebps.appendingPathComponent(names[i]), atomically: true, encoding: .utf8)
        }

        var nav = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><meta charset="UTF-8"/><title>목차</title></head><body>
        <nav epub:type="toc"><ol>\n
        """
        for (i, c) in chapters.enumerated() {
            nav += "<li><a href=\"\(names[i])\">\(esc(c.title.isEmpty ? book : c.title))</a></li>\n"
        }
        nav += "</ol></nav></body></html>\n"
        try nav.write(to: oebps.appendingPathComponent("nav.xhtml"), atomically: true, encoding: .utf8)

        var opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="uid">txt:\(esc(book))</dc:identifier>
        <dc:title>\(esc(book))</dc:title>
        <dc:language>ko</dc:language>
        </metadata>
        <manifest>
        <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\n
        """
        for (i, n) in names.enumerated() {
            opf += "<item id=\"c\(i + 1)\" href=\"\(n)\" media-type=\"application/xhtml+xml\"/>\n"
        }
        opf += "</manifest>\n<spine>\n"
        for i in names.indices {
            opf += "<itemref idref=\"c\(i + 1)\"/>\n"
        }
        opf += "</spine>\n</package>\n"
        try opf.write(to: oebps.appendingPathComponent("content.opf"), atomically: true, encoding: .utf8)
    }
}

// MARK: - Comic Parser

enum ComicParser {
    private static let imageExts: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "avif", "heic"]

    static func isImage(_ name: String) -> Bool {
        imageExts.contains((name as NSString).pathExtension.lowercased())
    }

    static func parse(root: URL, titleHint: String?, fallbackTitle: String?) throws -> ComicPackage {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw NSError(domain: "ComicParser", code: 1, userInfo: [NSLocalizedDescriptionKey: "폴더를 열 수 없습니다"])
        }

        var imageRelPaths: [String] = []
        var comicInfoURL: URL?
        let rootPath = root.standardizedFileURL.path

        for case let fileURL as URL in enumerator {
            let stdPath = fileURL.standardizedFileURL.path
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]), vals.isRegularFile == true else { continue }
            var rel = stdPath
            if rel.hasPrefix(rootPath) {
                rel = String(rel.dropFirst(rootPath.count))
                if rel.hasPrefix("/") { rel.removeFirst() }
            }
            let segments = rel.split(separator: "/")
            if segments.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }) { continue }
            if fileURL.lastPathComponent.lowercased() == "comicinfo.xml" {
                comicInfoURL = fileURL
            } else if isImage(fileURL.lastPathComponent) {
                imageRelPaths.append(rel)
            }
        }

        imageRelPaths.sort { ShelfSearch.naturalCompare($0, $1) == .orderedAscending }

        var pages: [ComicPage] = []
        for rel in imageRelPaths {
            let imgURL = root.appendingPathComponent(rel)
            if let src = CGImageSourceCreateWithURL(imgURL as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int,
               let h = props[kCGImagePropertyPixelHeight] as? Int,
               w > 0, h > 0 {
                pages.append(ComicPage(path: rel, w: w, h: h))
            } else if let img = UIImage(contentsOfFile: imgURL.path) {
                pages.append(ComicPage(path: rel, w: Int(img.size.width), h: Int(img.size.height)))
            }
        }

        if pages.isEmpty {
            throw NSError(domain: "ComicParser", code: 2, userInfo: [NSLocalizedDescriptionKey: "이미지가 없는 압축 파일입니다"])
        }

        let infoXml = comicInfoURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        func tag(_ name: String) -> String? {
            guard let infoXml,
                  let re = try? NSRegularExpression(pattern: "(?is)<\(name)>(.*?)</\(name)>"),
                  let m = re.firstMatch(in: infoXml, range: NSRange(location: 0, length: (infoXml as NSString).length)) else { return nil }
            let val = (infoXml as NSString).substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            return val.isEmpty ? nil : val
        }

        let series = tag("Series")
        let number = tag("Number")
        let infoTitle = tag("Title")
        let fromInfo = [series, number.map { "\($0)권" }].compactMap { $0 }.joined(separator: " ")
        let chosenTitle = (!fromInfo.isEmpty ? fromInfo : nil)
            ?? infoTitle
            ?? (titleHint?.isEmpty == false ? titleHint : nil)
            ?? (fallbackTitle?.isEmpty == false ? fallbackTitle : nil)
            ?? "만화"

        return ComicPackage(title: chosenTitle, author: tag("Writer"), pages: pages)
    }
}

// MARK: - PDF Helper

enum PdfHelper {
    static func renderCover(pdfURL: URL, to dest: URL) -> Bool {
        guard let doc = PDFDocument(url: pdfURL), let page = doc.page(at: 0) else { return false }
        let rect = page.bounds(for: .mediaBox)
        guard rect.width > 0, rect.height > 0 else { return false }
        let targetW: CGFloat = 480
        let scale = targetW / rect.width
        let targetSize = CGSize(width: targetW, height: rect.height * scale)

        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let image = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: targetSize))
            ctx.cgContext.translateBy(x: 0, y: targetSize.height)
            ctx.cgContext.scaleBy(x: scale, y: -scale)
            page.draw(with: .mediaBox, to: ctx.cgContext)
        }
        guard let jpeg = image.jpegData(compressionQuality: 0.85) else { return false }
        try? jpeg.write(to: dest)
        return true
    }

    static func pageCount(pdfURL: URL) -> Int {
        PDFDocument(url: pdfURL)?.pageCount ?? 0
    }
}

// MARK: - ZIP Helper

enum ZipHelper {
    static func unzip(zipURL: URL, to destDir: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destDir.path) {
            try fm.removeItem(at: destDir)
        }
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        try fm.unzipItem(at: zipURL, to: destDir)
    }
}
