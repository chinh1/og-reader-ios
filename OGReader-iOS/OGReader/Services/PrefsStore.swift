import Foundation
import Observation
import CoreText

@Observable
final class AppSettings {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    var themeMode: AppThemeMode {
        didSet { defaults.set(themeMode.rawValue, forKey: "app_theme_mode") }
    }

    var uiScale: Int {
        didSet { defaults.set(uiScale, forKey: "app_ui_scale") }
    }

    var useEmojiIcons: Bool {
        didSet { defaults.set(useEmojiIcons, forKey: "app_emoji_icons") }
    }

    var wifiOnlyDownloads: Bool {
        didSet { defaults.set(wifiOnlyDownloads, forKey: "wifi_only_downloads") }
    }

    var cacheLimitMB: Int {
        didSet { defaults.set(cacheLimitMB, forKey: "cache_limit_mb") }
    }

    var prefetchNextVolume: Bool {
        didSet { defaults.set(prefetchNextVolume, forKey: "prefetch_next_volume") }
    }

    var habitReminderEnabled: Bool {
        didSet { defaults.set(habitReminderEnabled, forKey: "habit_reminder_enabled") }
    }

    var habitReminderHour: Int {
        didSet { defaults.set(habitReminderHour, forKey: "habit_reminder_hour") }
    }

    var habitReminderMinute: Int {
        didSet { defaults.set(habitReminderMinute, forKey: "habit_reminder_minute") }
    }

    var resumeAloudOnReopen: Bool {
        didSet { defaults.set(resumeAloudOnReopen, forKey: "resume_aloud_on_reopen") }
    }

    // Default Reader Settings
    var defaultFontPx: Int {
        didSet { defaults.set(defaultFontPx, forKey: "reader_font_px") }
    }
    var defaultLineHeight: Int {
        didSet { defaults.set(defaultLineHeight, forKey: "reader_line_height") }
    }
    var defaultMarginH: Int {
        didSet { defaults.set(defaultMarginH, forKey: "reader_margin_h") }
    }
    var defaultMarginV: Int {
        didSet { defaults.set(defaultMarginV, forKey: "reader_margin_v") }
    }
    var defaultTheme: ReaderTheme {
        didSet { defaults.set(defaultTheme.rawValue, forKey: "reader_theme") }
    }
    var defaultMode: ReaderMode {
        didSet { defaults.set(defaultMode.rawValue, forKey: "reader_mode") }
    }
    var defaultTurnStyle: TurnStyle {
        didSet { defaults.set(defaultTurnStyle.rawValue, forKey: "reader_turn_style") }
    }
    var defaultFontId: String {
        didSet { defaults.set(defaultFontId, forKey: "reader_font_id") }
    }
    var defaultWeight: Int {
        didSet { defaults.set(defaultWeight, forKey: "reader_weight") }
    }
    var defaultPublisherStyle: Bool {
        didSet { defaults.set(defaultPublisherStyle, forKey: "reader_pub_style") }
    }
    var defaultLiftHeads: Bool {
        didSet { defaults.set(defaultLiftHeads, forKey: "reader_lift_heads") }
    }
    var defaultSpreadMode: Int {
        didSet { defaults.set(defaultSpreadMode, forKey: "reader_spread_mode") }
    }
    var keepScreenOn: Bool {
        didSet { defaults.set(keepScreenOn, forKey: "reader_keep_screen_on") }
    }
    var hideStatusBar: Bool {
        didSet { defaults.set(hideStatusBar, forKey: "reader_hide_status_bar") }
    }
    var showHead: Bool {
        didSet { defaults.set(showHead, forKey: "reader_show_head") }
    }
    var autoResumeLastBook: Bool {
        didSet { defaults.set(autoResumeLastBook, forKey: "app_auto_resume_last_book") }
    }
    var lastOpenBookId: String? {
        didSet { defaults.set(lastOpenBookId, forKey: "app_last_open_book_id") }
    }
    var bookOasisStreamMode: Bool {
        didSet { defaults.set(bookOasisStreamMode, forKey: "app_bo_stream_mode") }
    }

    private init() {
        self.themeMode = .system
        self.uiScale = 2
        self.useEmojiIcons = true
        self.wifiOnlyDownloads = false
        self.cacheLimitMB = 512
        self.prefetchNextVolume = true
        self.habitReminderEnabled = false
        self.habitReminderHour = 21
        self.habitReminderMinute = 0
        self.resumeAloudOnReopen = true
        self.defaultFontPx = 18
        self.defaultLineHeight = 18
        self.defaultMarginH = 24
        self.defaultMarginV = 20
        self.defaultTheme = .auto
        self.defaultMode = .page
        self.defaultTurnStyle = .cover
        self.defaultFontId = "serif"
        self.defaultWeight = 0
        self.defaultPublisherStyle = true
        self.defaultLiftHeads = true
        self.defaultSpreadMode = 0
        self.keepScreenOn = true
        self.hideStatusBar = true
        self.showHead = true
        self.autoResumeLastBook = true
        self.lastOpenBookId = nil
        self.bookOasisStreamMode = true
        reload()
    }

    func reload() {
        self.themeMode = AppThemeMode(rawValue: defaults.string(forKey: "app_theme_mode") ?? "") ?? .system
        self.uiScale = defaults.object(forKey: "app_ui_scale") as? Int ?? 2
        self.useEmojiIcons = defaults.object(forKey: "app_emoji_icons") as? Bool ?? true
        self.wifiOnlyDownloads = defaults.bool(forKey: "wifi_only_downloads")
        self.cacheLimitMB = defaults.object(forKey: "cache_limit_mb") as? Int ?? 512
        self.prefetchNextVolume = defaults.object(forKey: "prefetch_next_volume") as? Bool ?? true
        self.habitReminderEnabled = defaults.bool(forKey: "habit_reminder_enabled")
        self.habitReminderHour = defaults.object(forKey: "habit_reminder_hour") as? Int ?? 21
        self.habitReminderMinute = defaults.object(forKey: "habit_reminder_minute") as? Int ?? 0
        self.resumeAloudOnReopen = defaults.object(forKey: "resume_aloud_on_reopen") as? Bool ?? true

        self.defaultFontPx = defaults.object(forKey: "reader_font_px") as? Int ?? 18
        self.defaultLineHeight = defaults.object(forKey: "reader_line_height") as? Int ?? 18
        self.defaultMarginH = defaults.object(forKey: "reader_margin_h") as? Int ?? 24
        self.defaultMarginV = defaults.object(forKey: "reader_margin_v") as? Int ?? 20
        self.defaultTheme = ReaderTheme(rawValue: defaults.string(forKey: "reader_theme") ?? "") ?? .auto
        self.defaultMode = ReaderMode(rawValue: defaults.string(forKey: "reader_mode") ?? "") ?? .page
        self.defaultTurnStyle = TurnStyle(rawValue: defaults.string(forKey: "reader_turn_style") ?? "") ?? .cover
        self.defaultFontId = defaults.string(forKey: "reader_font_id") ?? "serif"
        self.defaultWeight = defaults.integer(forKey: "reader_weight")
        self.defaultPublisherStyle = defaults.object(forKey: "reader_pub_style") as? Bool ?? true
        self.defaultLiftHeads = defaults.object(forKey: "reader_lift_heads") as? Bool ?? true
        self.defaultSpreadMode = defaults.integer(forKey: "reader_spread_mode")
        self.keepScreenOn = defaults.object(forKey: "reader_keep_screen_on") as? Bool ?? true
        self.hideStatusBar = defaults.object(forKey: "reader_hide_status_bar") as? Bool ?? true
        self.showHead = defaults.object(forKey: "reader_show_head") as? Bool ?? true
        self.autoResumeLastBook = defaults.object(forKey: "app_auto_resume_last_book") as? Bool ?? true
        self.lastOpenBookId = defaults.string(forKey: "app_last_open_book_id")
        self.bookOasisStreamMode = defaults.object(forKey: "app_bo_stream_mode") as? Bool ?? true
    }

    var eInkMode: Bool { themeMode == .eink }
}

// MARK: - Per-Book Reader Preferences

@Observable
final class BookReaderPrefs {
    let bookId: String
    private let defaults = UserDefaults.standard
    private var rev = 0

    init(bookId: String) {
        self.bookId = bookId
    }

    private func key(_ name: String) -> String { "book_pref_\(bookId)_\(name)" }

    var fontPx: Int {
        get { _ = rev; return defaults.object(forKey: key("font_px")) as? Int ?? AppSettings.shared.defaultFontPx }
        set { rev &+= 1; defaults.set(max(12, min(36, newValue)), forKey: key("font_px")) }
    }
    var lineHeight: Int {
        get { _ = rev; return defaults.object(forKey: key("line_height")) as? Int ?? AppSettings.shared.defaultLineHeight }
        set { rev &+= 1; defaults.set(max(12, min(26, newValue)), forKey: key("line_height")) }
    }
    var marginH: Int {
        get { _ = rev; return defaults.object(forKey: key("margin_h")) as? Int ?? AppSettings.shared.defaultMarginH }
        set { rev &+= 1; defaults.set(max(8, min(60, newValue)), forKey: key("margin_h")) }
    }
    var marginV: Int {
        get { _ = rev; return defaults.object(forKey: key("margin_v")) as? Int ?? AppSettings.shared.defaultMarginV }
        set { rev &+= 1; defaults.set(max(8, min(60, newValue)), forKey: key("margin_v")) }
    }
    var theme: ReaderTheme {
        get { _ = rev; return ReaderTheme(rawValue: defaults.string(forKey: key("theme")) ?? "") ?? AppSettings.shared.defaultTheme }
        set { rev &+= 1; defaults.set(newValue.rawValue, forKey: key("theme")) }
    }
    var mode: ReaderMode {
        get { _ = rev; return ReaderMode(rawValue: defaults.string(forKey: key("mode")) ?? "") ?? AppSettings.shared.defaultMode }
        set { rev &+= 1; defaults.set(newValue.rawValue, forKey: key("mode")) }
    }
    var turnStyle: TurnStyle {
        get { _ = rev; return TurnStyle(rawValue: defaults.string(forKey: key("turn")) ?? "") ?? AppSettings.shared.defaultTurnStyle }
        set { rev &+= 1; defaults.set(newValue.rawValue, forKey: key("turn")) }
    }
    var fontId: String {
        get { _ = rev; return defaults.string(forKey: key("font_id")) ?? AppSettings.shared.defaultFontId }
        set { rev &+= 1; defaults.set(newValue, forKey: key("font_id")) }
    }
    var weight: Int {
        get { _ = rev; return defaults.object(forKey: key("weight")) as? Int ?? AppSettings.shared.defaultWeight }
        set { rev &+= 1; defaults.set(max(0, min(2, newValue)), forKey: key("weight")) }
    }
    var publisherStyle: Bool {
        get { _ = rev; return defaults.object(forKey: key("pub_style")) as? Bool ?? AppSettings.shared.defaultPublisherStyle }
        set { rev &+= 1; defaults.set(newValue, forKey: key("pub_style")) }
    }
    var liftHeads: Bool {
        get { _ = rev; return defaults.object(forKey: key("lift_heads")) as? Bool ?? AppSettings.shared.defaultLiftHeads }
        set { rev &+= 1; defaults.set(newValue, forKey: key("lift_heads")) }
    }
    var comicMode: ComicMode {
        get { _ = rev; return ComicMode(rawValue: defaults.string(forKey: key("comic_mode")) ?? "") ?? .webtoon }
        set { rev &+= 1; defaults.set(newValue.rawValue, forKey: key("comic_mode")) }
    }
    var splitDoublePage: Bool {
        get { _ = rev; return defaults.bool(forKey: key("split_double_page")) }
        set { rev &+= 1; defaults.set(newValue, forKey: key("split_double_page")) }
    }
    var doubleSpread: Bool {
        get { _ = rev; return defaults.bool(forKey: key("double_spread")) }
        set { rev &+= 1; defaults.set(newValue, forKey: key("double_spread")) }
    }
    var translateEnabled: Bool {
        get { _ = rev; return defaults.bool(forKey: key("tr_enabled")) }
        set { rev &+= 1; defaults.set(newValue, forKey: key("tr_enabled")) }
    }
    var pairView: Bool {
        get { _ = rev; return defaults.bool(forKey: key("tr_pair")) }
        set { rev &+= 1; defaults.set(newValue, forKey: key("tr_pair")) }
    }
    var translateLang: TranslateLang {
        get { _ = rev; return TranslateLang(rawValue: defaults.string(forKey: key("tr_lang")) ?? "") ?? .ko }
        set { rev &+= 1; defaults.set(newValue.rawValue, forKey: key("tr_lang")) }
    }
    var answerLang: TranslateLang {
        get { _ = rev; return TranslateLang(rawValue: defaults.string(forKey: key("ai_lang")) ?? "") ?? .ko }
        set { rev &+= 1; defaults.set(newValue.rawValue, forKey: key("ai_lang")) }
    }
}

// MARK: - Server Settings

@Observable
final class ServerSettings {
    static let shared = ServerSettings()
    private let defaults = UserDefaults.standard
    private let key = "stored_servers_json"

    private(set) var servers: [Server] = []

    private init() {
        reload()
    }

    func reload() {
        guard let str = defaults.string(forKey: key),
              let data = str.data(using: .utf8),
              let list = try? JSONDecoder().decode([StoredServer].self, from: data) else {
            servers = []
            return
        }
        servers = list.map { item in
            let pw = SecureStore.shared.get("opds_password_\(item.id)") ?? ""
            let db = item.metaDb ?? (item.url.localizedCaseInsensitiveContains("adult") ? "adult" : "general")
            return Server(
                id: item.id,
                name: item.name,
                url: item.url,
                username: item.username,
                password: pw,
                metaUrl: item.metaUrl ?? "",
                metaDb: db,
                proto: item.proto ?? ""
            )
        }
    }

    func get(_ id: String?) -> Server? {
        guard let id else { return nil }
        return servers.first { $0.id == id }
    }

    func save(_ s: Server) -> Server {
        let id = s.id.trimmingCharacters(in: .whitespaces).isEmpty
            ? "s" + String(Int64(Date().timeIntervalSince1970 * 1000), radix: 36)
            : s.id
        var cleanUrl = s.url.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleanUrl.hasSuffix("/") { cleanUrl.removeLast() }
        let label = s.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (s.isRemote ? s.proto.uppercased() : (URL(string: cleanUrl)?.host ?? "OPDS"))
            : s.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMeta = s.isRemote ? "" : s.metaUrl.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        let storedItem = StoredServer(
            id: id,
            name: label,
            url: cleanUrl,
            username: s.username.trimmingCharacters(in: .whitespacesAndNewlines),
            metaUrl: cleanMeta,
            metaDb: s.metaDb,
            proto: s.proto.isEmpty ? nil : s.proto
        )
        var list = stored()
        if let idx = list.firstIndex(where: { $0.id == id }) {
            list[idx] = storedItem
        } else {
            list.append(storedItem)
        }
        if let data = try? JSONEncoder().encode(list), let str = String(data: data, encoding: .utf8) {
            defaults.set(str, forKey: key)
        }
        SecureStore.shared.put("opds_password_\(id)", s.password.isEmpty ? nil : s.password)
        reload()
        return get(id) ?? s
    }

    func delete(_ id: String) {
        let list = stored().filter { $0.id != id }
        if let data = try? JSONEncoder().encode(list), let str = String(data: data, encoding: .utf8) {
            defaults.set(str, forKey: key)
        }
        SecureStore.shared.put("opds_password_\(id)", nil)
        reload()
    }

    func forUrl(_ url: String) -> Server? {
        if url.hasPrefix("remote://") {
            let rest = String(url.dropFirst("remote://".count))
            if let slash = rest.firstIndex(of: "/") {
                return get(String(rest[..<slash]))
            }
        }
        guard let targetUrl = URL(string: url), let targetHost = targetUrl.host else { return nil }
        if let kavita = servers.filter({ $0.isKavita && url.hasPrefix($0.url) }).max(by: { $0.url.count < $1.url.count }) {
            return kavita
        }
        let sameHost = servers.filter { $0.host == targetHost && !$0.isAudiobook && !$0.isRemote && !$0.isKavita }
        if sameHost.count <= 1 { return sameHost.first }
        if let range = url.range(of: #"/download/([a-z]+)/"#, options: .regularExpression) {
            let sub = String(url[range]).replacingOccurrences(of: "/download/", with: "").replacingOccurrences(of: "/", with: "")
            if let matched = sameHost.first(where: { $0.metaDb == sub }) { return matched }
        }
        return sameHost.first
    }

    private func stored() -> [StoredServer] {
        guard let str = defaults.string(forKey: key),
              let data = str.data(using: .utf8),
              let list = try? JSONDecoder().decode([StoredServer].self, from: data) else {
            return []
        }
        return list
    }
}

// MARK: - Font Manager

struct FontOption: Identifiable, Hashable {
    var id: String
    var label: String
    var cssFamily: String
    var fileURL: URL?
}

@Observable
final class FontManager {
    static let shared = FontManager()

    let builtIn: [FontOption] = [
        FontOption(id: "serif", label: "애플명조 (바탕체)", cssFamily: "'AppleMyungjo', 'NanumMyeongjo', Georgia, serif", fileURL: nil),
        FontOption(id: "sans", label: "Apple SD Gothic Neo", cssFamily: "'Apple SD Gothic Neo', -apple-system, sans-serif", fileURL: nil),
        FontOption(id: "system", label: "시스템 기본 (고딕)", cssFamily: "-apple-system, BlinkMacSystemFont, sans-serif", fileURL: nil),
        FontOption(id: "georgia", label: "Georgia (세리프)", cssFamily: "Georgia, 'AppleMyungjo', serif", fileURL: nil),
        FontOption(id: "mono", label: "고정폭 (Menlo)", cssFamily: "Menlo, ui-monospace, monospace", fileURL: nil)
    ]

    private(set) var customFonts: [FontOption] = []

    var all: [FontOption] { builtIn + customFonts }

    var fontsDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("fonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private init() {
        loadCustomFonts()
    }

    func option(for id: String) -> FontOption {
        all.first { $0.id == id } ?? builtIn[0]
    }

    func loadCustomFonts() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: fontsDir, includingPropertiesForKeys: nil) else {
            customFonts = []
            return
        }
        var loaded: [FontOption] = []
        for url in files where ["ttf", "otf", "woff2", "woff"].contains(url.pathExtension.lowercased()) {
            let name = url.deletingPathExtension().lastPathComponent
            let id = "custom_\(url.lastPathComponent)"
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            loaded.append(FontOption(id: id, label: name, cssFamily: "'OGCustom-\(name)', sans-serif", fileURL: url))
        }
        customFonts = loaded
    }

    func importFont(from sourceURL: URL) throws -> FontOption {
        let ext = sourceURL.pathExtension.lowercased()
        guard ["ttf", "otf", "woff", "woff2"].contains(ext) else {
            throw NSError(domain: "FontManager", code: 1, userInfo: [NSLocalizedDescriptionKey: "지원하지 않는 글꼴 형식입니다: .\(ext)"])
        }
        let access = sourceURL.startAccessingSecurityScopedResource()
        defer { if access { sourceURL.stopAccessingSecurityScopedResource() } }
        let dest = fontsDir.appendingPathComponent(sourceURL.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: sourceURL, to: dest)
        loadCustomFonts()
        return customFonts.first { $0.fileURL?.lastPathComponent == dest.lastPathComponent } ?? builtIn[0]
    }

    func deleteCustomFont(_ id: String) {
        if let opt = customFonts.first(where: { $0.id == id }), let url = opt.fileURL {
            try? FileManager.default.removeItem(at: url)
            loadCustomFonts()
        }
    }

    func cssHref(for id: String) -> String? {
        guard let opt = customFonts.first(where: { $0.id == id }), let url = opt.fileURL else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        let cssName = "font_\(name).css"
        let cssFile = fontsDir.appendingPathComponent(cssName)
        let ext = url.pathExtension.lowercased()
        let fmt = ext == "otf" ? "opentype" : (ext == "woff2" ? "woff2" : (ext == "woff" ? "woff" : "truetype"))
        let encodedFont = url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.lastPathComponent
        let encodedCss = cssName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cssName
        let css = """
        @font-face {
          font-family: 'OGCustom-\(name)';
          src: url('ogreader://local/fonts/\(encodedFont)') format('\(fmt)');
          font-weight: normal;
          font-style: normal;
        }
        """
        try? css.write(to: cssFile, atomically: true, encoding: .utf8)
        return "ogreader://local/fonts/\(encodedCss)"
    }
}

// MARK: - Korean Chosung & Natural Search Helpers

enum ShelfSearch {
    private static let choseong: [Character] = [
        "ㄱ","ㄲ","ㄴ","ㄷ","ㄸ","ㄹ","ㅁ","ㅂ","ㅃ","ㅅ","ㅆ","ㅇ","ㅈ","ㅉ","ㅊ","ㅋ","ㅌ","ㅍ","ㅎ"
    ]

    static func chosungString(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0xAC00 && v <= 0xD7A3 {
                let idx = Int((v - 0xAC00) / (21 * 28))
                out.append(choseong[idx])
            } else {
                out.append(Character(scalar))
            }
        }
        return out
    }

    static func matches(_ haystack: String?, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        guard let haystack, !haystack.isEmpty else { return false }
        let lower = haystack.lowercased()
        if lower.contains(q) { return true }
        let isChosungOnly = q.allSatisfy { choseong.contains($0) || $0 == " " }
        if isChosungOnly {
            let cs = chosungString(lower).replacingOccurrences(of: " ", with: "")
            let cq = q.replacingOccurrences(of: " ", with: "")
            return cs.contains(cq)
        }
        return false
    }

    static func naturalCompare(_ a: String, _ b: String) -> ComparisonResult {
        a.localizedStandardCompare(b)
    }
}
