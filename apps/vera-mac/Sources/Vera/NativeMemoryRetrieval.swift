import Foundation

enum NativeMemoryRetrievalLimits {
    static let lexicalCandidates = 24
    static let semanticCandidates = 24
    static let fusionConstant = 60.0
    static let rerankCount = 16
    static let itemLimit = 8
    static let tokenBudget = 700
    static let contextWindowMessages = 4
    static let contextWindowCharacters = 400
    static let queryCharacters = 2_000
    static let minimumCosine = 0.2
    static let latencyBudgetMilliseconds = 1_500
    static let backfillWaitMilliseconds = 1_000
    static let lexicalTerms = 48
    static let bytesPerToken = 3
    static let framingTokens = 60
    static let defaultSimilarityFloor = 0.45
    static let similarityFloorSetting = "VERA_MEMORY_SIMILARITY_FLOOR"
    static let defaultWordLetters = 2
    static let variantLetters = 3
    static let wordLettersSetting = "VERA_MEMORY_WORD_LETTERS"
    static let similarityFloor = configured(similarityFloorSetting, defaultSimilarityFloor, ProcessInfo.processInfo.environment)
    static let wordLetters = NativeChatBudget.configured(wordLettersSetting, defaultWordLetters, ProcessInfo.processInfo.environment)
    static let wordEndings = ["s", "es", "ed", "ing"]
    static let commonWords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "your", "yours", "all", "any", "can", "could", "would", "should", "had", "has", "have",
        "her", "hers", "him", "his", "she", "they", "them", "their", "theirs", "its", "our", "ours", "was", "were", "been", "being", "will",
        "shall", "may", "might", "must", "did", "does", "doing", "done", "how", "who", "whom", "whose", "what", "when", "where", "which", "why",
        "this", "that", "these", "those", "there", "here", "then", "than", "with", "without", "from", "into", "onto", "about", "over", "under",
        "after", "before", "again", "also", "just", "only", "very", "much", "many", "more", "most", "some", "such", "each", "every", "both",
        "few", "other", "another", "same", "too", "now", "out", "off", "one", "two", "get", "got", "let", "lets", "use", "see", "say", "said",
        "tell", "told", "ask", "asked", "know", "need", "want", "like", "make", "made", "please", "thanks", "thank", "okay", "yes", "yeah",
        "sure", "well", "still", "yet", "ever", "never", "always", "really", "thing", "things", "something", "anything", "nothing", "everything",
        "is", "it", "to", "of", "in", "on", "at", "do", "be", "we", "he", "me", "my", "so", "no", "or", "an", "as", "by", "if", "up", "us", "am",
        "go", "ok", "hi", "oh", "im", "i'm", "it's", "that's", "don't", "can't", "i'll", "i've", "i'd", "you're", "what's", "let's",
        "today", "tomorrow", "yesterday", "going", "come", "came", "back", "give", "gave", "take", "took", "put", "keep", "kept", "kind", "sort",
    ]

    static func configured(_ name: String, _ fallback: Double, _ environment: [String: String]) -> Double {
        guard let raw = environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines), let value = Double(raw), value.isFinite, value > 0, value <= 1 else { return fallback }
        return value
    }
}

enum NativeMemoryVectorCodec {
    static func pack(_ vector: [Double]) -> Data {
        var data = Data(capacity: vector.count * 4)
        for value in vector {
            var bits = Float(value).bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }

    static func unpack(_ data: Data, dimension: Int) -> [Double]? {
        guard dimension > 0, data.count == dimension * 4 else { return nil }
        var vector: [Double] = []
        vector.reserveCapacity(dimension)
        data.withUnsafeBytes { raw in
            for index in 0..<dimension {
                let bits = raw.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
                vector.append(Double(Float(bitPattern: UInt32(littleEndian: bits))))
            }
        }
        return vector
    }
}

struct NativeMemoryVectorStatus: Equatable, Sendable {
    let model: String
    let ready: Int
    let total: Int

    var complete: Bool { ready >= total }

    var label: String {
        guard !model.isEmpty else { return "No embeddings model is set. Memory is searched by words." }
        if total == 0 { return "No approved memories to prepare for \(model)." }
        if complete { return "Ready: \(total) \(total == 1 ? "memory" : "memories") prepared for \(model)." }
        return "Preparing \(ready) of \(total) memories for \(model). Memory is searched by words until this finishes."
    }
}

struct NativeMemoryTraceEntry: Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let source: String
    let rank: Int
    let score: Double
}

struct NativeMemoryRetrievalTrace: Equatable, Sendable {
    enum Mode: String, Sendable { case lexical, fused }

    var query: String
    var mode: Mode
    var lexical: [NativeMemoryTraceEntry] = []
    var semantic: [NativeMemoryTraceEntry] = []
    var fused: [NativeMemoryTraceEntry] = []
    var reranked: [NativeMemoryTraceEntry] = []
    var rerankNote: String
    var injected: [NativeMemoryTraceEntry] = []
    var vectorStatus: String
    var elapsedMilliseconds: Int = 0
    var notes: [String] = []

    func entry(for id: String) -> [NativeMemoryTraceEntry] {
        (lexical + semantic + fused + reranked + injected).filter { $0.id == id }
    }

    var summary: String {
        var lines: [String] = []
        lines.append("Mode: \(mode == .fused ? "lexical plus semantic, fused" : "lexical only")")
        lines.append("Query: \(query)")
        lines.append("Vectors: \(vectorStatus)")
        func block(_ title: String, _ entries: [NativeMemoryTraceEntry]) {
            lines.append(title + (entries.isEmpty ? ": none" : ""))
            for entry in entries { lines.append("  \(entry.rank). \(entry.title) [\(entry.source) \(String(format: "%.3f", entry.score))]") }
        }
        block("Lexical candidates", lexical)
        block("Semantic candidates", semantic)
        block("Fused order", fused)
        lines.append("Rerank: \(rerankNote)")
        if !reranked.isEmpty { block("Reranked order", reranked) }
        block("Injected", injected)
        for note in notes { lines.append("Note: " + note) }
        lines.append("Elapsed: \(elapsedMilliseconds) ms (budget \(NativeMemoryRetrievalLimits.latencyBudgetMilliseconds) ms)")
        return lines.joined(separator: "\n")
    }
}

struct NativeMemoryCandidate: Sendable {
    var record: NativeMemoryRecord
    var revision: Int?
    var lexicalRank: Int?
    var lexicalScore: Double?
    var semanticRank: Int?
    var cosine: Double?
    var fused: Double = 0
    var rerank: Double?
    var found: [NativeMemoryRecord] = []

    var documentText: String {
        let detail = record.details.joined(separator: "; ")
        return record.title + ": " + (detail.isEmpty ? record.summary : detail)
    }
}

struct NativeMemoryQuery: Equatable, Sendable {
    let current: String
    let context: [String]
    var previous: String?

    var askedText: String {
        let earlier = previous.map { String($0.prefix(NativeMemoryRetrievalLimits.contextWindowCharacters)) }
        return String(([earlier].compactMap { $0 }.filter { !$0.isEmpty } + [current]).joined(separator: "\n").suffix(NativeMemoryRetrievalLimits.queryCharacters))
    }

    var semanticText: String {
        String((context + [current]).joined(separator: "\n").suffix(NativeMemoryRetrievalLimits.queryCharacters))
    }

    var lexicalTerms: [String] {
        var seen: Set<String> = []
        var terms: [String] = []
        for text in [current] + [previous].compactMap { $0 } + context.reversed() {
            for raw in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let term = String(raw)
                guard terms.count < NativeMemoryRetrievalLimits.lexicalTerms, seen.insert(term).inserted else { continue }
                terms.append(term)
            }
        }
        return terms
    }
}

enum NativeMemoryRetrieval {
    static func stripCitations(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[\d{1,6}\]"#, with: "", options: .regularExpression)
    }

    static func query(current: String, history: [NativeTurnHistoryMessage], previous: String? = nil) -> NativeMemoryQuery {
        let window = history.filter { !$0.text.isEmpty }.suffix(NativeMemoryRetrievalLimits.contextWindowMessages)
        let context = window.map { message in
            let text = message.role == "assistant" ? stripCitations(message.text) : message.text
            return String(text.prefix(NativeMemoryRetrievalLimits.contextWindowCharacters))
        }
        return NativeMemoryQuery(current: current, context: context, previous: previous ?? self.previous(history))
    }

    static func queryText(current: String, history: [NativeTurnHistoryMessage]) -> String {
        query(current: current, history: history).semanticText
    }

    static func fuse(lexical: [NativeMemoryCandidate], semantic: [NativeMemoryCandidate],
                     constant: Double = NativeMemoryRetrievalLimits.fusionConstant) -> [NativeMemoryCandidate] {
        var merged: [String: NativeMemoryCandidate] = [:]
        var order: [String] = []
        for candidate in lexical {
            var entry = merged[candidate.record.id] ?? candidate
            entry.lexicalRank = candidate.lexicalRank
            entry.lexicalScore = candidate.lexicalScore
            if merged[candidate.record.id] == nil { order.append(candidate.record.id) }
            merged[candidate.record.id] = entry
        }
        for candidate in semantic {
            var entry = merged[candidate.record.id] ?? candidate
            entry.semanticRank = candidate.semanticRank
            entry.cosine = candidate.cosine
            if merged[candidate.record.id] == nil { order.append(candidate.record.id) }
            merged[candidate.record.id] = entry
        }
        var fused = order.compactMap { merged[$0] }
        for index in fused.indices {
            var score = 0.0
            if let rank = fused[index].lexicalRank { score += 1 / (constant + Double(rank)) }
            if let rank = fused[index].semanticRank { score += 1 / (constant + Double(rank)) }
            fused[index].fused = score
        }
        return fused.sorted { left, right in
            if left.fused != right.fused { return left.fused > right.fused }
            if left.record.updatedAt != right.record.updatedAt { return left.record.updatedAt > right.record.updatedAt }
            return left.record.id < right.record.id
        }
    }

    static func subjectKey(_ record: NativeMemoryRecord) -> String {
        record.title.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    static func preferTyped(_ candidates: [NativeMemoryCandidate], typed: [NativeMemoryRecord] = []) -> [NativeMemoryCandidate] {
        var typedBySubject: [String: NativeMemoryRecord] = [:]
        for record in typed where record.domainEntityID != nil && !subjectKey(record).isEmpty {
            typedBySubject[subjectKey(record)] = record
        }
        for candidate in candidates where candidate.record.domainEntityID != nil && !subjectKey(candidate.record).isEmpty {
            typedBySubject[subjectKey(candidate.record)] = candidate.record
        }
        var result: [NativeMemoryCandidate] = []
        var seen: Set<String> = []
        for candidate in candidates {
            let key = subjectKey(candidate.record)
            if candidate.record.domainEntityID == nil, !key.isEmpty, let authority = typedBySubject[key] {
                guard seen.insert(authority.id).inserted else {
                    if let held = result.firstIndex(where: { $0.record.id == authority.id }) {
                        result[held].found.append(candidate.record)
                        if let cosine = candidate.cosine { result[held].cosine = max(result[held].cosine ?? cosine, cosine) }
                    }
                    continue
                }
                var replacement = candidate
                replacement.record = authority
                replacement.revision = nil
                replacement.found.append(candidate.record)
                result.append(replacement)
            } else {
                guard seen.insert(candidate.record.id).inserted else {
                    if let cosine = candidate.cosine, let held = result.firstIndex(where: { $0.record.id == candidate.record.id }) {
                        result[held].cosine = max(result[held].cosine ?? cosine, cosine)
                    }
                    continue
                }
                result.append(candidate)
            }
        }
        return result
    }

    static func renderedLine(_ record: NativeMemoryRecord) -> String {
        let detail = record.details.joined(separator: "; ")
        return "- \(record.title): \(detail.isEmpty ? record.summary : detail) [00000]"
    }

    static func estimatedTokens(_ record: NativeMemoryRecord) -> Int {
        max(1, (renderedLine(record).utf8.count + NativeMemoryRetrievalLimits.bytesPerToken - 1) / NativeMemoryRetrievalLimits.bytesPerToken)
    }

    static func budget(_ ordered: [NativeMemoryCandidate], itemLimit: Int = NativeMemoryRetrievalLimits.itemLimit,
                       tokenBudget: Int = NativeMemoryRetrievalLimits.tokenBudget) -> [NativeMemoryCandidate] {
        var selected: [NativeMemoryCandidate] = []
        var tokens = NativeMemoryRetrievalLimits.framingTokens
        for candidate in ordered {
            let cost = estimatedTokens(candidate.record)
            guard selected.count < itemLimit, tokens + cost <= tokenBudget else { continue }
            selected.append(candidate)
            tokens += cost
        }
        return selected
    }

    static func tokens(_ text: String) -> [(word: String, named: Bool)] {
        var found: [(word: String, named: Bool)] = []
        var opening = true
        var raw = ""
        func close() {
            var word = raw.trimmingCharacters(in: CharacterSet(charactersIn: "'\u{2019}"))
            raw = ""
            guard !word.isEmpty else { return }
            let named = !opening && (word.first?.isUppercase ?? false) && word.dropFirst().contains { $0.isLowercase }
            opening = false
            word = word.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            if word.hasSuffix("'s") { word.removeLast(2) }
            if !word.isEmpty { found.append((word, named)) }
        }
        for character in text {
            if character.isLetter || character.isNumber || character == "'" || character == "\u{2019}" {
                raw.append(character)
            } else {
                close()
                if ".!?\n".contains(character) { opening = true }
            }
        }
        close()
        return found
    }

    static func counts(_ word: String, letters: Int) -> Bool {
        word.count >= letters || word.contains { $0.isNumber }
    }

    static func words(_ text: String, letters: Int = NativeMemoryRetrievalLimits.wordLetters) -> Set<String> {
        Set(tokens(text).filter { counts($0.word, letters: letters) && ($0.named || !NativeMemoryRetrievalLimits.commonWords.contains($0.word)) }.map(\.word))
    }

    static func held(_ records: [NativeMemoryRecord], letters: Int = NativeMemoryRetrievalLimits.wordLetters) -> Set<String> {
        Set(records.flatMap { tokens(([$0.title, $0.summary] + $0.details).joined(separator: "\n")) }.map(\.word).filter { counts($0, letters: letters) })
    }

    static func sameWord(_ one: String, _ other: String) -> Bool {
        if one == other { return true }
        let (short, long) = one.count <= other.count ? (one, other) : (other, one)
        guard short.count >= NativeMemoryRetrievalLimits.variantLetters, long.hasPrefix(short) else { return false }
        return NativeMemoryRetrievalLimits.wordEndings.contains(String(long.dropFirst(short.count)))
    }

    static func shares(_ asked: Set<String>, with candidate: NativeMemoryCandidate) -> Bool {
        guard !asked.isEmpty else { return false }
        let kept = held([candidate.record] + candidate.found)
        return asked.contains { word in kept.contains { sameWord(word, $0) } }
    }

    static func relevant(_ ordered: [NativeMemoryCandidate], current: String, previous: String?,
                         similarityFloor: Double = NativeMemoryRetrievalLimits.similarityFloor) -> [NativeMemoryCandidate] {
        let asked = words(current).union(previous.map { words($0) } ?? [])
        return ordered.filter { candidate in
            if let cosine = candidate.cosine, cosine >= similarityFloor { return true }
            return shares(asked, with: candidate)
        }
    }

    static func previous(_ history: [NativeTurnHistoryMessage]) -> String? {
        history.last { $0.role == "user" && !$0.text.isEmpty }?.text
    }

    static func preferProject(_ ordered: [NativeMemoryCandidate], projectID: String?) -> [NativeMemoryCandidate] {
        guard let projectID else { return ordered }
        return ordered.filter { $0.record.projectID == projectID } + ordered.filter { $0.record.projectID != projectID }
    }

    static func applyRerank(_ ordered: [NativeMemoryCandidate], scores: [NativeMemoryRerankScore]) -> [NativeMemoryCandidate] {
        var reranked = ordered
        for score in scores where reranked.indices.contains(score.index) { reranked[score.index].rerank = score.score }
        let scored = reranked.filter { $0.rerank != nil }.sorted { left, right in
            if left.rerank != right.rerank { return (left.rerank ?? 0) > (right.rerank ?? 0) }
            return left.fused > right.fused
        }
        let unscored = reranked.filter { $0.rerank == nil }
        return scored + unscored
    }

    static func entries(_ candidates: [NativeMemoryCandidate], source: String, score: (NativeMemoryCandidate) -> Double) -> [NativeMemoryTraceEntry] {
        candidates.enumerated().map { index, candidate in
            NativeMemoryTraceEntry(id: candidate.record.id, title: candidate.record.title, source: source, rank: index + 1, score: score(candidate))
        }
    }
}
