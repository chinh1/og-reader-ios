import Foundation
import SwiftUI

// MARK: - Database Entities

struct BookEntity: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var author: String?
    var language: String?
    var identifier: String?
    var addedAt: Int64
    var lastReadAt: Int64?
    var finishedAt: Int64?
    var spineIndex: Int
    var chapterFraction: Float
    var progress: Float
    var sourceUrl: String?
    var opdsId: String?
    var fileBytes: Int64
    var hasCover: Bool
    var format: String // "epub" | "cbz" | "txt" | "pdf" | "audiobook"
    var pinned: Bool
    var kosyncDoc: String?
    var origin: String?

    var isAudiobook: Bool { format == BookFormat.audiobook }
    var isComic: Bool { format == BookFormat.cbz }
    var isPdf: Bool { format == BookFormat.pdf }
    var isTextBook: Bool { format == BookFormat.epub || format == BookFormat.txt }
    var isFinished: Bool { finishedAt != nil || progress >= 0.999 }

    var parsedOrigin: BookOrigin? {
        guard let origin, let data = origin.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(BookOrigin.self, from: data)
    }
}

enum BookFormat {
    static let epub = "epub"
    static let cbz = "cbz"
    static let txt = "txt"
    static let pdf = "pdf"
    static let audiobook = "audiobook"
}

struct BookOrigin: Codable, Hashable {
    var type: String // "opds" | "meta" | "kavita" | "remote" | "folder"
    var serverId: String?
    var url: String?
    var title: String?
    var libraryId: String?
    var seriesId: Int64?
    var folderPath: String?
}

struct HighlightEntity: Identifiable, Codable, Hashable {
    var id: String
    var bookId: String
    var spineIndex: Int
    var text: String
    var color: String
    var anchor: String?
    var note: String?
    var createdAt: Int64
}

struct BookmarkEntity: Identifiable, Codable, Hashable {
    var id: String
    var bookId: String
    var spineIndex: Int
    var fraction: Float
    var snippet: String
    var createdAt: Int64
}

struct ReadingTimeEntity: Codable, Hashable {
    var day: String // yyyy-MM-dd
    var bookId: String
    var seconds: Int64
}

struct RemovedBookEntity: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var author: String?
    var format: String
    var chapters: String
    var opdsId: String?
    var sourceUrl: String?
    var identifier: String?
    var removedAt: Int64
}

struct ReviewEntity: Identifiable, Codable, Hashable {
    var id: String { bookId }
    var bookId: String
    var text: String
    var rating: Int // 0..5
    var createdAt: Int64
    var updatedAt: Int64
}

struct PronEntity: Identifiable, Codable, Hashable {
    var id: String { word }
    var word: String
    var reading: String
    var updatedAt: Int64
}

struct AudioMarkEntity: Identifiable, Codable, Hashable {
    var id: String
    var bookId: String
    var track: Int
    var startSec: Double
    var lengthSec: Double
    var trackTitle: String
    var note: String?
    var text: String?
    var createdAt: Int64
}

struct CollectionEntity: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var createdAt: Int64
    var sort: Int
}

struct BookCollectionEntity: Codable, Hashable {
    var collectionId: String
    var bookId: String
    var addedAt: Int64
}

// MARK: - Server & Catalog Models

struct Server: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var url: String
    var username: String
    var password: String
    var metaUrl: String = ""
    var metaDb: String = "general" // "general" | "adult" | "audiobook" | "kavita" | "bookoasis"
    var proto: String = "" // "" = OPDS/HTTP, else "webdav" | "sftp" | "smb" | "ftp" | "ftps" | "115"

    var is115: Bool { proto == "115" }
    var isRemote: Bool { !proto.isEmpty && !is115 }
    var isKavita: Bool { metaDb == "kavita" && !isRemote && !is115 }
    var isAudiobook: Bool { metaDb == "audiobook" }
    var isBookOasis: Bool { metaDb == "bookoasis" && !isRemote && !is115 }
    var hasMeta: Bool { isKavita || !metaUrl.trimmingCharacters(in: .whitespaces).isEmpty }

    var isComplete: Bool {
        if is115 {
            return !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if isKavita {
            return !url.trimmingCharacters(in: .whitespaces).isEmpty && !password.trimmingCharacters(in: .whitespaces).isEmpty
        }
        if url.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        if proto == "sftp" { return !username.trimmingCharacters(in: .whitespaces).isEmpty }
        if isAudiobook || isBookOasis { return !username.trimmingCharacters(in: .whitespaces).isEmpty }
        return true
    }

    var catalogUrl: String {
        if isKavita {
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return "\(trimmed)/api/opds/\(password)"
        }
        return url
    }

    var host: String? {
        URL(string: url)?.host
    }
}

struct StoredServer: Codable {
    var id: String
    var name: String
    var url: String
    var username: String = ""
    var metaUrl: String?
    var metaDb: String?
    var proto: String?
}

struct Acquisition: Codable, Hashable {
    var href: String
    var type: String
}

struct OpdsEntry: Identifiable, Hashable {
    var id: String
    var title: String
    var author: String?
    var summary: String?
    var thumb: String?
    var navHref: String?
    var acquisitions: [Acquisition] = []
    var updated: String?

    static let comicTypes = [
        "application/vnd.comicbook+zip", "application/x-cbz", "application/zip", "application/x-zip-compressed"
    ]

    var readable: Acquisition? {
        if let epub = acquisitions.first(where: { $0.type.hasPrefix("application/epub+zip") }) { return epub }
        if let cbz = acquisitions.first(where: { a in Self.comicTypes.contains(where: { a.type.hasPrefix($0) }) }) { return cbz }
        if let pdf = acquisitions.first(where: { $0.type.hasPrefix("application/pdf") }) { return pdf }
        if let txt = acquisitions.first(where: { $0.type.hasPrefix("text/plain") }) { return txt }
        return acquisitions.first { a in
            let path = a.href.split(separator: "?").first.map(String.init)?.lowercased() ?? ""
            return path.hasSuffix(".cbz") || path.hasSuffix(".zip") || path.hasSuffix(".epub") || path.hasSuffix(".txt") || path.hasSuffix(".pdf")
        } ?? acquisitions.first
    }

    var isComic: Bool {
        guard let a = readable else { return false }
        let path = a.href.split(separator: "?").first.map(String.init)?.lowercased() ?? ""
        return Self.comicTypes.contains(where: { a.type.hasPrefix($0) }) || path.hasSuffix(".cbz") || path.hasSuffix(".zip")
    }

    var isBook: Bool { !acquisitions.isEmpty }
}

struct OpdsFeed {
    var url: String
    var title: String
    var entries: [OpdsEntry]
    var next: String?
    var searchHref: String?
    var totalResults: Int?
}

// MARK: - Meta / Kavita Models

struct MetaLibrary: Identifiable, Codable, Hashable {
    var id: Int
    var name: String
}

struct MetaSeries: Identifiable, Codable, Hashable {
    var id: String { "\(libraryId):\(seriesId ?? 0):\(seriesName)" }
    var libraryId: Int
    var seriesName: String
    var bookCount: Int = 0
    var latestMtime: String?
    var firstMtime: String?
    var firstBookId: Int64?
    var coverUrl: String?
    var seriesId: Int64? = nil

    enum CodingKeys: String, CodingKey {
        case libraryId = "library_id"
        case seriesName = "series_name"
        case bookCount = "book_count"
        case latestMtime = "latest_mtime"
        case firstMtime = "first_mtime"
        case firstBookId = "first_book_id"
        case coverUrl = "cover_url"
    }
}

struct BookAbout: Codable, Hashable {
    var publisher: String?
    var publishedDate: String?
    var paperPages: Int?
    var isbn: String?
    var categories: [String] = []
    var tags: [String] = []
    var description: String?
    var originalTitle: String?
}

struct MetaBook: Identifiable, Codable, Hashable {
    var id: Int64
    var title: String?
    var displayTitle: String?
    var seriesName: String?
    var author: String?
    var libraryId: Int?
    var fileName: String?
    var fileFormat: String?
    var fileSize: Int64 = 0
    var totalPages: Int = 0
    var fileMtime: String?
    var downloadPath: String?
    var coverUrl: String?
    var summary: String?
    var summaryTrust: String?
    var publisher: String?
    var isbn: String?
    var tags: [String]?
    var categories: [String]?
    var description: String?
    var paperPages: Int?
    var publishedDate: String?
    var badges: [String]?
    var originalTitle: String?
    var seriesId: Int64? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, author, summary, publisher, isbn, tags, categories, description, badges
        case displayTitle = "display_title"
        case seriesName = "series_name"
        case libraryId = "library_id"
        case fileName = "file_name"
        case fileFormat = "file_format"
        case fileSize = "file_size"
        case totalPages = "total_pages"
        case fileMtime = "file_mtime"
        case downloadPath = "download_path"
        case coverUrl = "cover_url"
        case summaryTrust = "summary_trust"
        case paperPages = "page_count"
        case publishedDate = "published_date"
        case originalTitle = "original_title"
    }

    var name: String {
        if let d = displayTitle, !d.isEmpty { return d }
        if let fn = fileName, let dot = fn.lastIndex(of: ".") { return String(fn[..<dot]) }
        if let t = title, !t.isEmpty { return t }
        return "#\(id)"
    }

    var isComic: Bool {
        let fmt = fileFormat?.lowercased() ?? ""
        return fmt == "cbz" || fmt == "zip" || fmt == "cbr"
    }

    var readable: Bool {
        let fmt = fileFormat?.lowercased() ?? ""
        return ["epub", "cbz", "zip", "txt", "pdf"].contains(fmt)
    }

    var about: BookAbout {
        BookAbout(
            publisher: publisher,
            publishedDate: publishedDate,
            paperPages: paperPages,
            isbn: isbn,
            categories: categories ?? [],
            tags: tags ?? [],
            description: description,
            originalTitle: originalTitle
        )
    }
}

struct MetaPage<T: Codable>: Codable {
    var items: [T] = []
    var page: Int = 1
    var limit: Int = 100
    var hasMore: Bool = false
    var total: Int?
    var totalBooks: Int?

    enum CodingKeys: String, CodingKey {
        case items, page, limit, total
        case hasMore = "has_more"
        case totalBooks = "total_books"
    }
}

// MARK: - EPUB / Comic Models

struct SpineItem: Codable, Hashable {
    var path: String
    var mediaType: String = "application/xhtml+xml"
    var chars: Int = 1
    var linear: Bool = true
}

struct TocItem: Identifiable, Codable, Hashable {
    var id: String { "\(path)#\(fragment ?? ""):\(title)" }
    var title: String
    var path: String
    var fragment: String?
    var level: Int = 0
}

struct EpubPackage: Codable {
    var title: String
    var author: String?
    var language: String?
    var identifier: String?
    var spine: [SpineItem]
    var toc: [TocItem] = []
    var coverPath: String?

    var totalChars: Int64 {
        max(1, spine.reduce(0) { $0 + Int64(max(1, $1.chars)) })
    }

    func charsBefore(_ index: Int) -> Int64 {
        let bound = max(0, min(index, spine.count))
        var sum: Int64 = 0
        for i in 0..<bound {
            sum += Int64(max(1, spine[i].chars))
        }
        return sum
    }

    func spineIndex(of path: String) -> Int {
        spine.firstIndex { $0.path == path } ?? -1
    }

    func overall(index: Int, fraction: Float) -> Float {
        guard !spine.isEmpty else { return 0 }
        let i = max(0, min(index, spine.count - 1))
        let f = max(0, min(fraction, 1))
        let done = Double(charsBefore(i)) + Double(max(1, spine[i].chars)) * Double(f)
        return Float(min(1, max(0, done / Double(totalChars))))
    }
}

struct ComicPage: Codable, Hashable {
    var path: String
    var w: Int
    var h: Int
}

struct ComicPackage: Codable {
    var title: String
    var author: String?
    var pages: [ComicPage]
}

// MARK: - Audiobook Models

struct AudioTrack: Identifiable, Codable, Hashable {
    var id: Int
    var title: String
    var durationSec: Double
    var localPath: String?
    var uri: String?
}

struct AudioChapter: Identifiable, Codable, Hashable {
    var id: String { "\(track):\(startSec):\(title)" }
    var track: Int
    var startSec: Double
    var title: String
}

struct AudioBook: Identifiable, Codable, Hashable {
    var id: Int
    var title: String
    var author: String?
    var coverUrl: String?
    var tracks: [AudioTrack]
    var startTrackId: Int?
    var startSeconds: Double = 0
    var serverId: String = ""
    var libraryId: String?
    var artworkFile: String?
    var own: Bool = false
    var shelfId: String = ""
    var chapters: [AudioChapter] = []

    var rowId: String {
        if !shelfId.isEmpty { return shelfId }
        if serverId.isEmpty { return "" }
        return "ab_\(serverId)_\(id)"
    }
}

struct AudioItem: Identifiable, Hashable {
    var key: String { "\(id ?? 0):\(title)" }
    var id: Int?
    var title: String
    var author: String?
    var libraryId: String?
    var cover: String?
    var progress: Double?
    var completed: Bool = false
    var added: String?
    var folder: String?
}

struct AudioLibrary: Identifiable, Hashable {
    var id: String
    var name: String
}

// MARK: - Remote File Models

struct RemoteFile: Identifiable, Hashable {
    var id: String { path }
    var name: String
    var path: String
    var isDir: Bool
    var size: Int64 = -1
    var mtime: Int64 = 0

    var isBook: Bool {
        !isDir && RemoteFileHelper.isBookName(name)
    }

    var isAudio: Bool {
        !isDir && RemoteFileHelper.isAudioName(name)
    }
}

enum RemoteFileHelper {
    static let bookExts: Set<String> = ["epub", "txt", "pdf", "cbz", "zip"]
    static let audioExts: Set<String> = ["mp3", "m4a", "m4b", "aac", "ogg", "oga", "opus", "flac", "wav"]

    static func isBookName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return bookExts.contains(ext)
    }

    static func isAudioName(_ name: String) -> Bool {
        guard !name.hasPrefix("._") else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return audioExts.contains(ext)
    }
}

// MARK: - Reader Themes & Enums

enum ReaderMode: String, Codable, CaseIterable {
    case page = "PAGE"
    case scroll = "SCROLL"

    var label: String {
        switch self {
        case .page: return "쪽 보기"
        case .scroll: return "스크롤"
        }
    }
}

enum TurnStyle: String, Codable, CaseIterable {
    case slide, curl, cover, none

    var label: String {
        switch self {
        case .slide: return "밀기"
        case .curl: return "종이 말림"
        case .cover: return "덮기"
        case .none: return "없음"
        }
    }
}

enum ComicMode: String, Codable, CaseIterable {
    case webtoon = "WEBTOON"
    case ltr = "LTR"
    case rtl = "RTL"

    var label: String {
        switch self {
        case .webtoon: return "세로 스크롤"
        case .ltr: return "왼쪽 → 오른쪽"
        case .rtl: return "오른쪽 → 왼쪽"
        }
    }
}

enum ReaderTheme: String, Codable, CaseIterable, Identifiable {
    case auto, paper, chalk, white, sepia, gray, green, pink, night, navy, black, eink

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "자동"
        case .paper: return "종이"
        case .chalk: return "초크"
        case .white: return "흰색"
        case .sepia: return "세피아"
        case .gray: return "회색"
        case .green: return "연두"
        case .pink: return "분홍"
        case .night: return "밤"
        case .navy: return "남색"
        case .black: return "검정"
        case .eink: return "E-INK (흑백)"
        }
    }

    var dark: Bool {
        switch self {
        case .night, .navy, .black: return true
        default: return false
        }
    }

    var bgHex: UInt32 {
        switch self {
        case .auto, .paper: return 0xF7F3EB
        case .chalk: return 0xF3F3F5
        case .white, .eink: return 0xFFFFFF
        case .sepia: return 0xF2E7D3
        case .gray: return 0xECECE8
        case .green: return 0xDFEBDA
        case .pink: return 0xF9EBED
        case .night: return 0x1C1E21
        case .navy: return 0x161D2A
        case .black: return 0x000000
        }
    }

    var fgHex: UInt32 {
        switch self {
        case .auto, .paper: return 0x26211B
        case .chalk: return 0x18181B
        case .white: return 0x1D1D1F
        case .sepia: return 0x3D2E1E
        case .gray: return 0x262624
        case .green: return 0x212E1F
        case .pink: return 0x382226
        case .night: return 0xD8DADF
        case .navy: return 0xCFD8E3
        case .black: return 0xC6C6C8
        case .eink: return 0x000000
        }
    }

    var mutedHex: UInt32 {
        switch self {
        case .auto, .paper: return 0x7A7062
        case .chalk: return 0x71717A
        case .white: return 0x6E6E73
        case .sepia: return 0x7E6A4D
        case .gray: return 0x6D6D69
        case .green: return 0x5D6E58
        case .pink: return 0x7B5B61
        case .night: return 0x8E939D
        case .navy: return 0x8292A8
        case .black: return 0x848488
        case .eink: return 0x000000
        }
    }

    var accentHex: UInt32 {
        switch self {
        case .auto, .paper, .white, .green: return 0x2A5B4D
        case .chalk: return 0x27272A
        case .sepia: return 0x7D4F20
        case .gray: return 0x3C526E
        case .pink: return 0xA8405A
        case .night, .black: return 0x9BC6B2
        case .navy: return 0x8FB4E0
        case .eink: return 0x000000
        }
    }

    var ruleHex: UInt32 {
        switch self {
        case .auto, .paper: return 0xE5DDD0
        case .chalk: return 0xE4E4E7
        case .white: return 0xE5E5E7
        case .sepia: return 0xDFCEB0
        case .gray: return 0xD6D6D2
        case .green: return 0xC9DAC0
        case .pink: return 0xEDD2D7
        case .night: return 0x2E3238
        case .navy: return 0x273349
        case .black: return 0x242426
        case .eink: return 0x000000
        }
    }

    func resolved(appDark: Bool) -> ReaderTheme {
        if self == .auto {
            return appDark ? .night : .paper
        }
        return self
    }

    var bgColor: Color { Color(hex: bgHex) }
    var fgColor: Color { Color(hex: fgHex) }
    var mutedColor: Color { Color(hex: mutedHex) }
    var accentColor: Color { Color(hex: accentHex) }
    var ruleColor: Color { Color(hex: ruleHex) }

    func hexString(_ value: UInt32) -> String {
        String(format: "#%06x", value & 0xFFFFFF)
    }

    var cssVarsInline: String {
        let r = (mutedHex >> 16) & 0xFF
        let g = (mutedHex >> 8) & 0xFF
        let b = mutedHex & 0xFF
        let head = "rgba(\(r),\(g),\(b),.8)"
        return "--bg:\(hexString(bgHex));--fg:\(hexString(fgHex));--muted:\(hexString(mutedHex));--head:\(head);--accent:\(hexString(accentHex));--rule:\(hexString(ruleHex))"
    }

    var jsThemeObject: String {
        let r = (mutedHex >> 16) & 0xFF
        let g = (mutedHex >> 8) & 0xFF
        let b = mutedHex & 0xFF
        let head = "rgba(\(r),\(g),\(b),.8)"
        return "{'--bg':'\(hexString(bgHex))','--fg':'\(hexString(fgHex))','--muted':'\(hexString(mutedHex))','--head':'\(head)','--accent':'\(hexString(accentHex))','--rule':'\(hexString(ruleHex))'}"
    }
}

enum AppThemeMode: String, Codable, CaseIterable, Identifiable {
    case system, light, dark, paper, sepia, pink, night, navy, eink

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "시스템 따라가기"
        case .light: return "밝게"
        case .dark: return "어둡게"
        case .paper: return "종이"
        case .sepia: return "세피아"
        case .pink: return "분홍"
        case .night: return "밤"
        case .navy: return "남색"
        case .eink: return "E-INK (흑백)"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light, .paper, .sepia, .pink, .eink: return .light
        case .dark, .night, .navy: return .dark
        }
    }

    var readerTheme: ReaderTheme? {
        switch self {
        case .paper: return .paper
        case .sepia: return .sepia
        case .pink: return .pink
        case .night: return .night
        case .navy: return .navy
        case .eink: return .eink
        default: return nil
        }
    }
}

enum ShelfTab: String, CaseIterable, Identifiable {
    case all = "전체"
    case book = "책"
    case comic = "만화"
    case pdf = "PDF"
    case audio = "오디오북"

    var id: String { rawValue }
}

enum ShelfSort: String, Codable, CaseIterable, Identifiable {
    case lastRead = "읽은 날짜"
    case added = "추가한 날짜"
    case title = "제목"
    case author = "저자"
    case progress = "진행률"
    case kind = "종류"

    var id: String { rawValue }
}

// MARK: - AI Models

enum AiWire: String, Codable {
    case openAiChat
    case anthropic
    case gemini
}

enum AiService: String, Codable, CaseIterable, Identifiable {
    case openai, anthropic, gemini, custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .openai: return "OpenAI"
        case .anthropic: return "Claude (Anthropic)"
        case .gemini: return "Gemini (Google)"
        case .custom: return "직접 입력 (OpenAI 호환)"
        }
    }

    var baseURL: String {
        switch self {
        case .openai: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .custom: return ""
        }
    }

    var wire: AiWire {
        switch self {
        case .openai, .custom: return .openAiChat
        case .anthropic: return .anthropic
        case .gemini: return .gemini
        }
    }
}

struct AiConfig: Codable {
    var service: AiService
    var key: String
    var model: String
    var customUrl: String = ""
}

struct AiPrompt {
    var system: String
    var user: String
}

enum AiEnd {
    case done, cut, refused
}

struct AiReply {
    var text: String
    var inputTokens: Int64
    var outputTokens: Int64
    var end: AiEnd
}

struct BookQuestionTurn: Identifiable, Hashable {
    var id = UUID()
    var question: String
    var answer: String
}

enum TranslateLang: String, Codable, CaseIterable, Identifiable {
    case ko = "ko"
    case en = "en"
    case ja = "ja"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case es = "es"
    case fr = "fr"
    case de = "de"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ko: return "한국어"
        case .en: return "영어"
        case .ja: return "일본어"
        case .zhHans: return "중국어(간체)"
        case .zhHant: return "중국어(번체)"
        case .es: return "스페인어"
        case .fr: return "프랑스어"
        case .de: return "독일어"
        }
    }

    var names: String {
        switch self {
        case .ko: return "한글"
        case .en: return "영어 표기"
        case .ja: return "일본어 표기"
        case .zhHans: return "중국어 간체 표기"
        case .zhHant: return "중국어 번체 표기"
        case .es: return "스페인어 표기"
        case .fr: return "프랑스어 표기"
        case .de: return "독일어 표기"
        }
    }

    var notYet: String {
        switch self {
        case .ko: return "읽은 데까지는 안 나와요"
        case .en: return "That hasn't come up in what you've read so far."
        case .ja: return "読んだところまでには出てきません。"
        case .zhHans: return "读到的部分里还没有出现。"
        case .zhHant: return "讀到的部分裡還沒有出現。"
        case .es: return "Eso todavía no aparece en lo que has leído."
        case .fr: return "Cela n'apparaît pas encore dans ce que vous avez lu."
        case .de: return "Das kommt im bisher Gelesenen noch nicht vor."
        }
    }

    func already(text: String) -> Bool {
        var letters = 0
        var hangul = 0
        var kana = 0
        var han = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if CharacterSet.letters.contains(scalar) {
                letters += 1
                if (0xAC00...0xD7AF).contains(v) || (0x3130...0x318F).contains(v) {
                    hangul += 1
                } else if (0x3040...0x30FF).contains(v) {
                    kana += 1
                } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                    han += 1
                }
            }
        }
        if letters == 0 { return true }
        switch self {
        case .ko: return hangul * 2 >= letters
        case .ja: return kana * 4 >= letters
        case .zhHans, .zhHant: return kana == 0 && han * 2 >= letters
        default: return false
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }

    init?(cssHex: String) {
        var s = cssHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let val = UInt32(s, radix: 16) else { return nil }
        self.init(hex: val)
    }
}

struct BookOasisLibrary: Identifiable, Hashable {
    let id: Int
    let name: String
    let contentKind: String
    let contentKindName: String
}

struct BookOasisSeries: Identifiable, Hashable {
    var id: String { "\(libraryId)|\(seriesName)" }
    let seriesName: String
    let libraryId: Int
    let author: String
    let publisher: String
    let booksCount: Int
    let isFavorite: Bool
    let coverImage: String?
    let fileFormat: String
}

struct BookOasisBook: Identifiable, Hashable {
    let id: Int
    let title: String
    let titleAlias: String?
    let seriesName: String?
    let libraryId: Int?
    let fileFormat: String
    let totalPages: Int
    let pagesRead: Int
    let isCompleted: Bool
    let isFavorite: Bool
    let coverImage: String?
    let lastReadAt: String?

    var displayTitle: String {
        let alias = (titleAlias ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return alias.isEmpty ? title : alias
    }

    var progressRatio: Float {
        if isCompleted { return 1.0 }
        guard totalPages > 0, pagesRead > 0 else { return 0 }
        return min(1.0, max(0, Float(pagesRead) / Float(totalPages)))
    }
}

struct BookOasisProgressState {
    let bookId: Int
    let pageIdx: Int
    let totalPages: Int
    let progress: Float
    let isCompleted: Bool
    let epubSession: String?
}

struct BookOasisStreamTarget: Identifiable, Hashable {
    var id: String { "\(server.id)|\(dbType)|\(book.id)" }
    let server: Server
    let dbType: String
    let book: BookOasisBook
}

struct BookOasisVideo: Identifiable, Hashable {
    let id: Int
    let title: String
    let libraryId: Int?
    let episodeCount: Int
    var coverPath: String { "/api/media/videos/\(id)/cover" }
}

struct BookOasisVideoEpisode: Identifiable, Hashable {
    let id: Int
    let title: String
    let duration: Double
}
