import Foundation
import Observation

// MARK: - AI Prefs & Cache

@Observable
final class AiPrefs {
    static let shared = AiPrefs()
    private let defaults = UserDefaults.standard

    var service: AiService {
        didSet { defaults.set(service.rawValue, forKey: "ai_service") }
    }
    var model: String {
        didSet { defaults.set(model, forKey: "ai_model") }
    }
    var customUrl: String {
        didSet { defaults.set(customUrl, forKey: "ai_custom_url") }
    }
    var hasKey: Bool {
        !(SecureStore.shared.get("ai_api_key_\(service.rawValue)") ?? "").isEmpty
    }

    private init() {
        self.service = .openai
        self.model = "gpt-4o-mini"
        self.customUrl = ""
        reload()
    }

    func reload() {
        self.service = AiService(rawValue: defaults.string(forKey: "ai_service") ?? "") ?? .openai
        self.model = defaults.string(forKey: "ai_model") ?? "gpt-4o-mini"
        self.customUrl = defaults.string(forKey: "ai_custom_url") ?? ""
    }

    func key(for svc: AiService? = nil) -> String {
        let s = svc ?? service
        return SecureStore.shared.get("ai_api_key_\(s.rawValue)") ?? ""
    }

    func setKey(_ value: String?, for svc: AiService? = nil) {
        let s = svc ?? service
        SecureStore.shared.put("ai_api_key_\(s.rawValue)", value?.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func currentConfig() -> AiConfig? {
        let k = key(for: service)
        guard !k.isEmpty, !model.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return AiConfig(service: service, key: k, model: model, customUrl: customUrl)
    }
}

enum AiCacheStore {
    private static var cacheRoot: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ai_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func getSummary(bookId: String, spineIndex: Int, lang: TranslateLang) -> String? {
        let url = cacheRoot.appendingPathComponent("sum_\(bookId)_\(spineIndex)_\(lang.rawValue).txt")
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func saveSummary(bookId: String, spineIndex: Int, lang: TranslateLang, text: String) {
        let url = cacheRoot.appendingPathComponent("sum_\(bookId)_\(spineIndex)_\(lang.rawValue).txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func getTranslation(bookId: String, spineIndex: Int, lang: TranslateLang) -> [String: String]? {
        let url = cacheRoot.appendingPathComponent("tr_\(bookId)_\(spineIndex)_\(lang.rawValue).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    static func saveTranslation(bookId: String, spineIndex: Int, lang: TranslateLang, map: [String: String]) {
        let url = cacheRoot.appendingPathComponent("tr_\(bookId)_\(spineIndex)_\(lang.rawValue).json")
        if let data = try? JSONEncoder().encode(map) {
            try? data.write(to: url)
        }
    }
}

// MARK: - AI Protocol & Client

enum AiProtocol {
    static let anthropicVersion = "2023-06-01"
    static let anthropicMaxTokens = 8192

    static func customBase(_ url: String) -> String {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while u.hasSuffix("/") { u.removeLast() }
        if u.isEmpty { return "" }
        if !u.contains("://") { u = "https://\(u)" }
        if u.hasSuffix("/chat/completions") { u = String(u.dropLast("/chat/completions".count)) }
        if u.hasSuffix("/models") { u = String(u.dropLast("/models".count)) }
        while u.hasSuffix("/") { u.removeLast() }
        return u
    }

    static func base(for config: AiConfig) -> String {
        config.service == .custom ? customBase(config.customUrl) : config.service.baseURL
    }

    static func askRequest(config: AiConfig, prompt: AiPrompt) throws -> URLRequest {
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = base(for: config)
        let urlStr: String
        let bodyObj: [String: Any]

        switch config.service.wire {
        case .openAiChat:
            urlStr = "\(b)/chat/completions"
            let sysRole = config.service == .openai ? "developer" : "system"
            bodyObj = [
                "model": model,
                "messages": [
                    ["role": sysRole, "content": prompt.system],
                    ["role": "user", "content": prompt.user]
                ]
            ]
        case .anthropic:
            urlStr = "\(b)/messages"
            bodyObj = [
                "model": model,
                "max_tokens": anthropicMaxTokens,
                "system": prompt.system,
                "messages": [["role": "user", "content": prompt.user]]
            ]
        case .gemini:
            let cleanModel = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
            urlStr = "\(b)/models/\(cleanModel):generateContent"
            bodyObj = [
                "systemInstruction": ["parts": [["text": prompt.system]]],
                "contents": [["role": "user", "parts": [["text": prompt.user]]]]
            ]
        }

        guard let url = URL(string: urlStr) else {
            throw HttpError(statusCode: 0, message: "AI 서버 주소가 올바르지 않습니다")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("OGReader", forHTTPHeaderField: "User-Agent")
        let key = config.key.trimmingCharacters(in: .whitespacesAndNewlines)
        switch config.service.wire {
        case .openAiChat: req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .anthropic:
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
        case .gemini: req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)
        return req
    }

    static func readReply(wire: AiWire, data: Data) throws -> AiReply {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HttpError(statusCode: 0, message: "AI 응답 형식이 올바르지 않습니다")
        }
        switch wire {
        case .openAiChat:
            guard let choices = root["choices"] as? [[String: Any]], let first = choices.first else {
                throw HttpError(statusCode: 0, message: "AI 응답에 choices가 없습니다")
            }
            let message = first["message"] as? [String: Any]
            var text = ""
            if let arr = message?["content"] as? [[String: Any]] {
                text = arr.compactMap { $0["text"] as? String }.joined()
            } else if let str = message?["content"] as? String {
                text = str
            }
            let finish = first["finish_reason"] as? String
            let end: AiEnd
            if (message?["refusal"] as? String)?.isEmpty == false || finish == "content_filter" {
                end = .refused
            } else if finish == "length" {
                end = .cut
            } else {
                end = .done
            }
            let usage = root["usage"] as? [String: Any]
            return AiReply(
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                inputTokens: (usage?["prompt_tokens"] as? NSNumber)?.int64Value ?? 0,
                outputTokens: (usage?["completion_tokens"] as? NSNumber)?.int64Value ?? 0,
                end: end
            )

        case .anthropic:
            guard let content = root["content"] as? [[String: Any]] else {
                throw HttpError(statusCode: 0, message: "Anthropic 응답 형식이 올바르지 않습니다")
            }
            let text = content.filter { ($0["type"] as? String) == "text" }.compactMap { $0["text"] as? String }.joined()
            let stop = root["stop_reason"] as? String
            let end: AiEnd = stop == "refusal" ? .refused : ((stop == "max_tokens" || stop == "model_context_window_exceeded") ? .cut : .done)
            let usage = root["usage"] as? [String: Any]
            return AiReply(
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                inputTokens: (usage?["input_tokens"] as? NSNumber)?.int64Value ?? 0,
                outputTokens: (usage?["output_tokens"] as? NSNumber)?.int64Value ?? 0,
                end: end
            )

        case .gemini:
            let candidates = root["candidates"] as? [[String: Any]] ?? []
            let candidate = candidates.first
            let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
            let finish = candidate?["finishReason"] as? String
            let end: AiEnd
            if finish == "MAX_TOKENS" {
                end = .cut
            } else if ["SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"].contains(finish ?? "") || candidate == nil {
                end = .refused
            } else {
                end = .done
            }
            let usage = root["usageMetadata"] as? [String: Any]
            return AiReply(
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                inputTokens: (usage?["promptTokenCount"] as? NSNumber)?.int64Value ?? 0,
                outputTokens: (usage?["candidatesTokenCount"] as? NSNumber)?.int64Value ?? 0,
                end: end
            )
        }
    }

    static func fetchModels(config: AiConfig) async throws -> [String] {
        let b = base(for: config)
        let urlStr: String
        switch config.service.wire {
        case .openAiChat: urlStr = "\(b)/models"
        case .anthropic: urlStr = "\(b)/models?limit=1000"
        case .gemini: urlStr = "\(b)/models?pageSize=1000"
        }
        guard let url = URL(string: urlStr) else { throw HttpError(statusCode: 0, message: "잘못된 주소") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        let key = config.key.trimmingCharacters(in: .whitespacesAndNewlines)
        switch config.service.wire {
        case .openAiChat: req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .anthropic:
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
        case .gemini: req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            throw HttpError(statusCode: code, message: code == 401 || code == 403 ? "API 키가 맞지 않습니다 (\(code))" : "모델 목록 조회 실패 (\(code))")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        if config.service.wire == .gemini {
            let models = root["models"] as? [[String: Any]] ?? []
            return models.filter { m in
                let methods = m["supportedGenerationMethods"] as? [String] ?? []
                return methods.contains("generateContent")
            }.compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }
            .filter { !$0.contains("-tts") && !$0.contains("-image") && !$0.contains("embedding") }
        } else {
            let arr = root["data"] as? [[String: Any]] ?? []
            return arr.compactMap { $0["id"] as? String }
        }
    }

    static func ask(config: AiConfig, prompt: AiPrompt) async throws -> AiReply {
        let req = try askRequest(config: config, prompt: prompt)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw HttpError(statusCode: 0, message: "AI 응답 없음") }
        guard (200..<300).contains(http.statusCode) else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw HttpError(statusCode: http.statusCode, message: "AI 오류 (\(http.statusCode)): \(raw.prefix(160))")
        }
        return try readReply(wire: config.service.wire, data: data)
    }
}

// MARK: - Chapter Text, Translator, Summarizer, Q&A

enum ChapterText {
    static let pieceSize = 30_000

    static func extract(fromHtml html: String) -> String {
        var s = html
        if let bodyMatch = s.range(of: #"(?is)<body\b[^>]*>(.*)</body>"#, options: .regularExpression) {
            s = String(s[bodyMatch])
        }
        s = s.replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<(?:script|style)\b[^>]*/>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<script\b.*?</script\s*>|<style\b.*?</style\s*>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[ \t\r\n]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)</(?:p|div|h[1-6]|li|blockquote)\s*>|<(?:p|div|h[1-6]|li|blockquote)\b[^>]*/>|<br\b[^>]*>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        s = decodeHtmlEntities(s).replacingOccurrences(of: "\u{00A0}", with: " ")
        return s.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    static func decodeHtmlEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    static func upTo(text: String, fraction: Float) -> String {
        if fraction >= 0.999 { return text }
        let len = text.count
        let at = Int(Float(len) * max(0, fraction))
        if at <= 0 { return "" }
        let idx = text.index(text.startIndex, offsetBy: min(at, len))
        let prefix = String(text[..<idx])
        if let lastNL = prefix.lastIndex(of: "\n") {
            return String(prefix[..<lastNL])
        }
        return prefix
    }

    static func split(_ text: String, max maxLen: Int = pieceSize) -> [String] {
        if text.count <= maxLen + maxLen / 5 { return [text] }
        var out: [String] = []
        var cur = ""
        for line in text.components(separatedBy: "\n") {
            if !cur.isEmpty && cur.count + 1 + line.count > maxLen {
                out.append(cur)
                cur = ""
            }
            if !cur.isEmpty { cur += "\n" }
            cur += line
        }
        if !cur.isEmpty { out.append(cur) }
        return out.isEmpty ? [text] : out
    }
}

enum ChapterTranslator {
    static let pieceLimit = 3_500

    static func key(_ text: String) -> String {
        text.replacingOccurrences(of: #"[\u200B-\u200D\u2060\uFEFF]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[\s\u00A0\u3000]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func paragraphs(fromHtml html: String, lang: TranslateLang) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for line in ChapterText.extract(fromHtml: html).components(separatedBy: "\n") {
            let k = key(line)
            guard !k.isEmpty, !lang.already(text: k), !seen.contains(k) else { continue }
            seen.insert(k)
            result.append(k)
        }
        return result
    }

    static func translate(
        paragraphs: [String],
        existing: [String: String],
        lang: TranslateLang,
        config: AiConfig,
        onProgress: @escaping (Int, Int) -> Void
    ) async throws -> [String: String] {
        let todo = paragraphs.filter { existing[$0] == nil }
        if todo.isEmpty { return [:] }

        var batches: [[String]] = []
        var cur: [String] = []
        var size = 0
        for p in todo {
            if !cur.isEmpty && size + p.count > pieceLimit {
                batches.append(cur)
                cur = []
                size = 0
            }
            cur.append(p)
            size += p.count + 1
        }
        if !cur.isEmpty { batches.append(cur) }

        var out: [String: String] = [:]
        let system = "\(lang.label)로 번역합니다. [번역할 글]의 각 줄은 [번호]로 시작하는 한 문단입니다. 같은 [번호]를 앞에 붙여 한 문단을 한 줄로, 번호 순서대로, 빠짐없이 번역만 씁니다. 설명이나 머리말을 쓰지 않습니다. 원문의 문체와 어조를 살려 자연스러운 \(lang.label)로 옮기고, 인물과 지명은 \(lang.names)로 일관되게 옮깁니다."

        for (bIdx, batch) in batches.enumerated() {
            onProgress(bIdx, batches.count)
            let userText = "[번역할 글]\n" + batch.enumerated().map { "[\($0.offset + 1)] \($0.element)" }.joined(separator: "\n")
            let reply = try await AiProtocol.ask(config: config, prompt: AiPrompt(system: system, user: userText))
            if reply.end == .refused {
                throw HttpError(statusCode: 0, message: "이 내용은 번역해 주지 않았습니다")
            }
            let parsed = parseNumbered(reply.text, count: batch.count)
            for (i, orig) in batch.enumerated() {
                if let tr = parsed[i + 1], !tr.isEmpty {
                    out[orig] = tr
                }
            }
            onProgress(bIdx + 1, batches.count)
        }
        return out
    }

    private static func parseNumbered(_ reply: String, count: Int) -> [Int: String] {
        var out: [Int: String] = [:]
        var curNum: Int?
        for line in reply.components(separatedBy: .newlines) {
            if let range = line.range(of: #"^\s*\[(\d{1,4})\]\s?"#, options: .regularExpression) {
                let prefix = String(line[range])
                let digits = prefix.filter(\.isNumber)
                if let n = Int(digits), (1...count).contains(n) {
                    curNum = n
                    out[n] = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                } else {
                    curNum = nil
                }
            } else if let n = curNum {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    out[n] = (out[n] ?? "") + " " + trimmed
                }
            }
        }
        return out
    }
}

enum ChapterSummarizer {
    static func summarize(text: String, lang: TranslateLang, config: AiConfig) async throws -> String {
        let rules = "\(lang.label)로, 주어진 글의 내용만 요약합니다. 이 뒤에 이어질 내용을 짐작하거나 덧붙이지 않습니다. 3~6문장으로, 등장인물과 사건을 중심으로 씁니다. 머리말이나 인사말 없이 요약만 씁니다."
        let pieces = ChapterText.split(text)
        if pieces.count == 1 {
            let reply = try await AiProtocol.ask(config: config, prompt: AiPrompt(system: "책의 한 장을 요약합니다. \(rules)", user: pieces[0]))
            return reply.text
        }
        var partSummaries: [String] = []
        for (i, p) in pieces.enumerated() {
            let reply = try await AiProtocol.ask(config: config, prompt: AiPrompt(system: "책의 한 장을 \(pieces.count)조각으로 나눈 것 가운데 \(i + 1)번째 조각을 요약합니다. \(rules)", user: p))
            partSummaries.append(reply.text)
        }
        let combined = partSummaries.enumerated().map { "[\($0.offset + 1)]\n\($0.element)" }.joined(separator: "\n\n")
        let finalReply = try await AiProtocol.ask(config: config, prompt: AiPrompt(system: "책의 한 장을 차례대로 나눠 요약한 글들을 하나의 요약으로 합칩니다. \(rules)", user: combined))
        return finalReply.text
    }

    static func storySoFar(earlierSummaries: [String], currentHere: String, lang: TranslateLang, config: AiConfig) async throws -> String {
        let rules = "\(lang.label)로, 주어진 글의 내용만 씁니다. 주어진 글에 대해 알고 있는 다른 내용을 쓰지 않고, 이 뒤에 이어질 내용을 짐작하거나 덧붙이지 않습니다. 5~10문장으로, 등장인물과 사건을 중심으로 씁니다. 머리말이나 인사말 없이 줄거리만 씁니다."
        var parts: [String] = []
        if !earlierSummaries.isEmpty {
            parts.append("[앞부분 요약]\n" + earlierSummaries.joined(separator: "\n\n"))
        }
        if !currentHere.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("[지금 장에서 읽은 데까지]\n\(currentHere)")
        }
        let reply = try await AiProtocol.ask(config: config, prompt: AiPrompt(system: "책의 처음부터 지금 읽은 데까지의 줄거리를 씁니다. \(rules)", user: parts.joined(separator: "\n\n")))
        return reply.text
    }

    static func askQuestion(story: String, here: String, history: [BookQuestionTurn], question: String, lang: TranslateLang, config: AiConfig) async throws -> String {
        let sys = "읽는 사람의 질문에 답합니다. \(lang.label)로, 주어진 글에 근거해서만 짧게 답합니다. 읽은 데까지의 글에 나오지 않는 것을 물으면 \"\(lang.notYet)\"라고만 답합니다. 주어진 글에 대해 알고 있는 다른 내용을 쓰지 않고, 이 뒤에 이어질 내용을 짐작하거나 알려 주지 않습니다."
        var blocks: [String] = []
        if !story.isEmpty { blocks.append("[여기까지 줄거리]\n\(story)") }
        if !here.isEmpty { blocks.append("[지금 장에서 읽은 데까지]\n\(String(here.suffix(30_000)))") }
        if !history.isEmpty {
            let h = history.suffix(6).map { "질문: \($0.question)\n답: \($0.answer)" }.joined(separator: "\n\n")
            blocks.append("[앞서 나눈 질문과 답]\n\(h)")
        }
        blocks.append("[새 질문]\n\(question)")
        let reply = try await AiProtocol.ask(config: config, prompt: AiPrompt(system: sys, user: blocks.joined(separator: "\n\n")))
        return reply.text
    }
}
