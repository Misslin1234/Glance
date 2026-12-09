import Foundation
import SQLite3

extension LocalDictionary {
    static let maxQueryLength = 40

    private static let edgePunctuation = CharacterSet(
        charactersIn: ".,!?;:\"'()[]{}<>“”‘’«»—–…"
    )

    static func normalizeQuery(_ rawInput: String) -> String? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains("\r") else { return nil }

        let stripped = trimmed
            .trimmingCharacters(in: edgePunctuation)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
        guard !stripped.isEmpty, stripped.count <= maxQueryLength else { return nil }

        let tokens = stripped.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (1...4).contains(tokens.count) else { return nil }
        if tokens.count >= 2, hasSentenceEndingPunctuation(trimmed) { return nil }
        guard tokens.allSatisfy({ isValidEnglishToken($0) && !isCodeIdentifierToken($0) }) else { return nil }
        return tokens.joined(separator: " ")
    }

    static func unconfiguredMissReason(
        for rawInput: String,
        action: HintAction = .translate
    ) -> UnconfiguredMissReason {
        if case .custom = action { return .unsupportedInput }
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hasSentenceEndingPunctuation(trimmed),
              let query = normalizeQuery(rawInput),
              !query.contains(" ") else {
            return .unsupportedInput
        }
        return .unrecordedWord
    }

    private static func hasSentenceEndingPunctuation(_ trimmed: String) -> Bool {
        trimmed.last.map { ".?!;".contains($0) } ?? false
    }

    private static func isValidEnglishToken(_ token: String) -> Bool {
        guard let first = token.first, let last = token.last,
              first.isASCII && first.isLetter,
              last.isASCII && (last.isLetter || (last == "'" && token.count >= 2)) else {
            return false
        }
        return token.allSatisfy { ($0.isASCII && $0.isLetter) || $0 == "'" || $0 == "-" }
    }

    private static func isCodeIdentifierToken(_ token: String) -> Bool {
        let chars = Array(token)
        guard chars.count >= 2 else { return false }
        let remainderAfterUpper = String(chars.drop(while: \.isUppercase))
        if remainderAfterUpper == "s" || remainderAfterUpper == "'s" || remainderAfterUpper.hasPrefix("-") {
            return false
        }
        if zip(chars, chars.dropFirst()).contains(where: { $0.isLowercase && $1.isUppercase }) {
            return true
        }
        let leadingUpper = chars.prefix(while: \.isUppercase).count
        return leadingUpper >= 2 && remainderAfterUpper.contains(where: \.isLowercase)
    }

    static func executeLookup(
        query: String,
        fetchRow: (String) throws -> RawRow?
    ) throws -> Entry? {
        if let directRow = try fetchRow(query) {
            return try buildEntry(matchedRow: directRow, fetchRow: fetchRow)
        }
        if !query.contains(" ") {
            let wordLower = query.lowercased()
            if let resolved = try resolveCandidateLemma(for: wordLower, fetchRow: fetchRow) {
                return makeEntry(headword: wordLower, primaryRow: resolved.lemmaRow, lemmaRow: nil, inflection: resolved.inflection)
            }
        }
        return nil
    }

    static func fetchSQLiteRow(for word: String, using stmt: OpaquePointer) throws -> RawRow? {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt, 1, word, -1, transient) == SQLITE_OK else {
            throw SQLiteError()
        }

        switch sqlite3_step(stmt) {
        case SQLITE_ROW:
            return RawRow(
                word: columnText(stmt, 0),
                phonetic: columnText(stmt, 1),
                definition: columnText(stmt, 2),
                translation: columnText(stmt, 3),
                collins: Int(sqlite3_column_int(stmt, 4)),
                oxford: Int(sqlite3_column_int(stmt, 5)),
                tag: columnText(stmt, 6),
                exchange: columnText(stmt, 7)
            )
        case SQLITE_DONE:
            return nil
        default:
            throw SQLiteError()
        }
    }

    static func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        sqlite3_column_text(stmt, index).map { String(cString: $0) } ?? ""
    }

    private static func buildEntry(
        matchedRow: RawRow,
        fetchRow: (String) throws -> RawRow?
    ) throws -> Entry? {
        let exMap = parseExchange(matchedRow.exchange)
        var lemmaRow: RawRow?
        var inflection: Inflection?

        if let lemma = exMap["0"], !lemma.isEmpty, lemma.lowercased() != matchedRow.word.lowercased() {
            if let candidate = try fetchRow(lemma), hasDefinitions(candidate) {
                lemmaRow = candidate
                let relation = inferRelationFromExchange(of: candidate, matchedWord: matchedRow.word)
                    ?? describeInflectionRelation(exMap["1"] ?? "")
                    ?? "变形"
                inflection = Inflection(
                    lemma: candidate.word,
                    relation: relation,
                    note: "\(matchedRow.word) 是 \(candidate.word) 的\(relation)"
                )
            }
        } else if !matchedRow.word.contains(" "),
                  exMap["0"]?.lowercased() == matchedRow.word.lowercased(),
                  let resolved = try resolveCandidateLemma(for: matchedRow.word, fetchRow: fetchRow) {
            lemmaRow = resolved.lemmaRow
            inflection = resolved.inflection
        }

        return makeEntry(headword: matchedRow.word, primaryRow: matchedRow, lemmaRow: lemmaRow, inflection: inflection)
    }

    private static func resolveCandidateLemma(
        for surfaceWord: String,
        fetchRow: (String) throws -> RawRow?
    ) throws -> (lemmaRow: RawRow, inflection: Inflection)? {
        let lowered = surfaceWord.lowercased()
        if lowered.hasSuffix("'s"), lowered.count > 3 {
            let stem = String(lowered.dropLast(2))
            if let direct = try fetchRow(stem), hasDefinitions(direct) {
                let inflection = Inflection(
                    lemma: direct.word,
                    relation: "所有格",
                    note: "\(surfaceWord) 是 \(direct.word) 的所有格"
                )
                return (direct, inflection)
            }
            if let resolvedStem = try resolveCandidateLemma(for: stem, fetchRow: fetchRow) {
                let inflection = Inflection(
                    lemma: resolvedStem.lemmaRow.word,
                    relation: "所有格",
                    note: "\(surfaceWord) 是 \(resolvedStem.lemmaRow.word) 的所有格"
                )
                return (resolvedStem.lemmaRow, inflection)
            }
        } else if lowered.hasSuffix("'"), lowered.count > 2 {
            let stem = String(lowered.dropLast(1))
            if let direct = try fetchRow(stem), hasDefinitions(direct) {
                let inflection = Inflection(
                    lemma: direct.word,
                    relation: "所有格",
                    note: "\(surfaceWord) 是 \(direct.word) 的所有格"
                )
                return (direct, inflection)
            }
            if let resolvedStem = try resolveCandidateLemma(for: stem, fetchRow: fetchRow) {
                let inflection = Inflection(
                    lemma: resolvedStem.lemmaRow.word,
                    relation: "所有格",
                    note: "\(surfaceWord) 是 \(resolvedStem.lemmaRow.word) 的所有格"
                )
                return (resolvedStem.lemmaRow, inflection)
            }
        }
        for candidateLemma in candidateLemmas(for: lowered) {
            guard let candidate = try fetchRow(candidateLemma),
                  hasDefinitions(candidate),
                  let relation = inferRelationFromExchange(of: candidate, matchedWord: surfaceWord) else {
                continue
            }
            let inflection = Inflection(
                lemma: candidate.word,
                relation: relation,
                note: "\(surfaceWord) 是 \(candidate.word) 的\(relation)"
            )
            return (candidate, inflection)
        }
        return nil
    }

    private static func hasDefinitions(_ row: RawRow) -> Bool {
        !row.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !row.definition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func makeEntry(
        headword: String,
        primaryRow: RawRow,
        lemmaRow: RawRow?,
        inflection: Inflection?
    ) -> Entry? {
        let phoneticValue = primaryRow.phonetic.isEmpty ? (lemmaRow?.phonetic ?? "") : primaryRow.phonetic
        let primaryTags = formatTags(tagColumn: primaryRow.tag, oxford: primaryRow.oxford, collins: primaryRow.collins)
        let lemmaTags = lemmaRow.map { formatTags(tagColumn: $0.tag, oxford: $0.oxford, collins: $0.collins) } ?? []
        let tags = deduplicatePreservingOrder(primaryTags + lemmaTags)

        let primaryChinese = splitLines(primaryRow.translation)
        let lemmaChinese = lemmaRow.map { splitLines($0.translation) } ?? []
        let filteredPrimary = if let lemma = inflection?.lemma, !lemmaChinese.isEmpty {
            primaryChinese.filter { !isTrivialInflectionPointerLine($0, lemma: lemma) }
        } else {
            primaryChinese
        }
        let chineseDefinitions = deduplicatePreservingOrder(filteredPrimary + lemmaChinese)
        guard !chineseDefinitions.isEmpty else { return nil }

        let englishDefinitions = deduplicatePreservingOrder(
            splitLines(primaryRow.definition) + (lemmaRow.map { splitLines($0.definition) } ?? [])
        )
        return Entry(
            headword: headword,
            phonetic: phoneticValue.isEmpty ? nil : phoneticValue,
            tags: tags,
            chineseDefinitions: chineseDefinitions,
            englishDefinitions: englishDefinitions,
            inflection: inflection
        )
    }

    private static func splitLines(_ raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        return raw
            .replacingOccurrences(of: "\\r\\n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func isTrivialInflectionPointerLine(_ line: String, lemma: String) -> Bool {
        let lower = line.lowercased()
        guard lower.contains(lemma.lowercased()), line.count <= lemma.count + 20 else { return false }
        return inflectionLabels.contains { lower.contains($0.1) }
    }

    private static func parseExchange(_ exchange: String) -> [String: String] {
        guard !exchange.isEmpty else { return [:] }
        var result: [String: String] = [:]
        for part in exchange.split(separator: "/") {
            let pair = part.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let key = String(pair[0]).trimmingCharacters(in: .whitespaces)
            let value = String(pair[1]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && !value.isEmpty { result[key] = value }
        }
        return result
    }

    private static let inflectionLabels: [(Character, String)] = [
        ("p", "过去式"), ("d", "过去分词"), ("i", "现在分词"),
        ("3", "第三人称单数"), ("r", "比较级"), ("t", "最高级"), ("s", "复数"),
    ]

    private static func describeInflectionRelation(_ codeString: String) -> String? {
        let relations = inflectionLabels.compactMap { codeString.contains($0.0) ? $0.1 : nil }
        return relations.isEmpty ? nil : relations.joined(separator: "、")
    }

    private static func inferRelationFromExchange(of lemmaRow: RawRow, matchedWord: String) -> String? {
        let exMap = parseExchange(lemmaRow.exchange)
        let target = matchedWord.lowercased()
        let relations = inflectionLabels.compactMap { code, label in
            exMap[String(code)]?.lowercased() == target ? label : nil
        }
        return relations.isEmpty ? nil : relations.joined(separator: "、")
    }

    private static func candidateLemmas(for word: String) -> [String] {
        var candidates: [String] = []
        func append(_ candidate: String) {
            if candidate.count >= 2 && candidate != word && !candidates.contains(candidate) {
                candidates.append(candidate)
            }
        }
        func appendStemCandidates(dropping suffixCount: Int) {
            let stem = String(word.dropLast(suffixCount))
            append(stem)
            append(stem + "e")
            if stem.count >= 3 {
                let chars = Array(stem)
                if chars[chars.count - 1] == chars[chars.count - 2] {
                    append(String(stem.dropLast(1)))
                }
            }
        }
        if word.count > 4, word.hasSuffix("ies") || word.hasSuffix("ied") || word.hasSuffix("ier") {
            append(String(word.dropLast(3)) + "y")
        }
        if word.hasSuffix("iest"), word.count > 5 {
            append(String(word.dropLast(4)) + "y")
        }
        if word.hasSuffix("es"), word.count > 3 {
            append(String(word.dropLast(2)))
            append(String(word.dropLast(1)))
        }
        if word.hasSuffix("s"), !word.hasSuffix("ss"), word.count > 2 {
            append(String(word.dropLast(1)))
        }
        if word.count > 3, word.hasSuffix("ed") || word.hasSuffix("er") {
            appendStemCandidates(dropping: 2)
        }
        if word.count > 4, word.hasSuffix("ing") || word.hasSuffix("est") {
            appendStemCandidates(dropping: 3)
        }
        return candidates
    }

    private static let tagDisplayMap: [(String, String)] = [
        ("zk", "中考"), ("gk", "高考"), ("cet4", "四级"), ("cet6", "六级"),
        ("ky", "考研"), ("toefl", "托福"), ("ielts", "雅思"), ("gre", "GRE"),
    ]

    private static func formatTags(tagColumn: String, oxford: Int, collins: Int) -> [String] {
        var result: [String] = []
        if oxford > 0 { result.append("牛津核心") }
        if collins > 0 {
            result.append("柯林斯 \(String(repeating: "★", count: min(max(collins, 1), 5)))")
        }
        let rawTags = Set(tagColumn.split(whereSeparator: \.isWhitespace).map { $0.lowercased() })
        for (code, label) in tagDisplayMap where rawTags.contains(code) {
            result.append(label)
        }
        return result
    }

    private static func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
