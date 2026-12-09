import Foundation
import os

enum GlossarySelection {
    static func entries(
        from glossary: [GlossaryEntry],
        targetLanguage: TargetLanguage,
        proseContains: (String) -> Bool
    ) -> [GlossaryEntry] {
        let conflictingIDs = GlossaryEntry.conflictingIDs(in: glossary)
        let eligible = glossary.filter {
            $0.isConfigured
                && ($0.target == .language(targetLanguage) || $0.target == .allLanguages)
                && !conflictingIDs.contains($0.id)
                && proseContains($0.source)
        }
        let specificSources = Set(eligible.compactMap { $0.target == .language(targetLanguage) ? $0.key?.source : nil })
        var includedSources: Set<String> = []
        return eligible.filter { entry in
            guard let key = entry.key else { return false }
            if entry.target == .allLanguages && specificSources.contains(key.source) { return false }
            return includedSources.insert(key.source).inserted
        }
    }

    static func matchedEntries(
        from entries: [GlossaryEntry],
        targetLanguage: TargetLanguage,
        in sourceText: String
    ) -> [GlossaryEntry] {
        guard entries.contains(where: {
            $0.isConfigured && ($0.target == .language(targetLanguage) || $0.target == .allLanguages)
        }) else { return [] }
        let prose = MarkdownProse.excludingCode(sourceText)
        return self.entries(from: entries, targetLanguage: targetLanguage, proseContains: { termMatches($0, in: prose) })
    }

    private static let maxCachedRegexCount = 512
    private static let regexCache = OSAllocatedUnfairLock<[String: NSRegularExpression]>(initialState: [:])

    private static let nonSpacingScriptRanges: [ClosedRange<UInt32>] = [
        0x0E00...0x0E7F, 0x0E80...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF,
        0x2E80...0x312F, 0x3190...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F,
    ]

    static func termMatches(_ source: String, in text: String) -> Bool {
        let term = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, let regex = cachedRegex(for: term) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil
    }

    private static func usesWordBoundary(_ character: Character) -> Bool {
        !character.unicodeScalars.isEmpty && character.unicodeScalars.allSatisfy { scalar in
            if scalar.isASCII { return CharacterSet.alphanumerics.contains(scalar) || scalar == "_" }
            return CharacterSet.alphanumerics.contains(scalar)
                && !nonSpacingScriptRanges.contains { $0.contains(scalar.value) }
        }
    }

    private static let spacingWordCharClass =
        "[\\p{L}\\p{N}_--[\\p{Script=Han}\\p{Script=Hiragana}\\p{Script=Katakana}\\p{Script=Thai}\\p{Script=Lao}\\p{Script=Myanmar}\\p{Script=Khmer}]]"

    private static func cachedRegex(for term: String) -> NSRegularExpression? {
        if let existing = regexCache.withLock({ $0[term] }) { return existing }
        guard let first = term.first, let last = term.last else { return nil }
        let left = usesWordBoundary(first) ? "(?<!\(spacingWordCharClass))" : ""
        let right = usesWordBoundary(last) ? "(?!\(spacingWordCharClass))" : ""
        let pattern = left + NSRegularExpression.escapedPattern(for: term) + right
        guard let compiled = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        return regexCache.withLock { cache in
            if let existing = cache[term] { return existing }
            if cache.count >= maxCachedRegexCount { cache.removeAll(keepingCapacity: true) }
            cache[term] = compiled
            return compiled
        }
    }
}
