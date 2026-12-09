import Foundation
import NaturalLanguage
import os

enum LocalLanguageDetector {
    private static let recentCache = OSAllocatedUnfairLock(
        initialState: LRUCache<String, DetectedLanguage?>(capacity: 8)
    )

    static func detect(_ text: String) -> DetectedLanguage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let cached = recentCache.withLock({ $0.get(trimmed) }) { return cached }
        let detected = computeDetection(for: trimmed)
        recentCache.withLock { $0.put(detected, for: trimmed) }
        return detected
    }

    private static func computeDetection(for trimmed: String) -> DetectedLanguage? {
        guard !looksLikeURL(trimmed) else { return nil }

        let counts = scriptCounts(in: trimmed)
        guard counts.letters > 0, !looksLikeCode(trimmed, counts: counts) else { return nil }

        if counts.asciiLetters == counts.letters, counts.asciiLetters <= 3 {
            return DetectedLanguage(languageCode: SourceLanguage.english.rawValue, confidence: 0.7, isLowConfidence: false)
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
        let dominant = recognizer.dominantLanguage
        let dominantConfidence = dominant.flatMap { hypotheses[$0] } ?? 0
        let recognizerSaysChinese = dominant == .simplifiedChinese || dominant == .traditionalChinese
        let isStronglyChinese = counts.han > 0 && recognizerSaysChinese && dominantConfidence >= 0.75

        let code: String
        let confidence: Double
        var tiedMixedText = false

        let latinOrOtherLetters = counts.letters - counts.han - counts.kana - counts.hangul
        let nonJapaneseDominates = (isStronglyChinese && counts.han > counts.kana * 6)
            || (dominant != nil && dominant != .japanese && dominant != .undetermined
                && dominantConfidence >= 0.75 && latinOrOtherLetters > (counts.kana + counts.han) * 4)
        let nonKoreanDominates = (isStronglyChinese && counts.han > counts.hangul * 6)
            || (dominant != nil && dominant != .korean && dominant != .undetermined
                && dominantConfidence >= 0.75 && latinOrOtherLetters > counts.hangul * 4)

        if counts.kana > 0, !nonJapaneseDominates {
            code = SourceLanguage.japanese.rawValue
            confidence = max(dominantConfidence, 0.9)
        } else if counts.hangul > 0, !nonKoreanDominates {
            code = SourceLanguage.korean.rawValue
            confidence = max(dominantConfidence, 0.9)
        } else if counts.han > 0 {
            let containsMixedScripts = counts.letters - counts.han - counts.kana - counts.hangul > 0
            let wordBalance = containsMixedScripts ? mixedScriptWordBalance(in: trimmed) : nil
            tiedMixedText = wordBalance?.isTied ?? false
            let chineseDominates = wordBalance.map {
                $0.chinese > $0.other || ($0.chinese == $0.other && $0.startsWithChinese)
            } ?? false
            if dominant == .japanese && dominantConfidence >= 0.75 && !containsMixedScripts {
                code = SourceLanguage.japanese.rawValue
                confidence = dominantConfidence
            } else if !containsMixedScripts || chineseDominates {
                code = dominant == .traditionalChinese
                    ? SourceLanguage.traditionalChinese.rawValue
                    : SourceLanguage.simplifiedChinese.rawValue
                confidence = max(recognizerSaysChinese ? dominantConfidence : 0, counts.han == counts.letters ? 0.85 : 0.55)
            } else {
                code = recognizerSaysChinese
                    ? SourceLanguage.english.rawValue
                    : (dominant?.rawValue ?? SourceLanguage.english.rawValue)
                confidence = dominantConfidence
            }
        } else if let dominant, dominant != .undetermined {
            code = dominant.rawValue
            confidence = dominantConfidence
        } else if counts.asciiLetters > 0 {
            code = SourceLanguage.english.rawValue
            confidence = counts.asciiLetters <= 3 ? 0.7 : 0.4
        } else {
            return nil
        }

        let reportedConfidence = tiedMixedText ? min(confidence, 0.4) : confidence
        return DetectedLanguage(
            languageCode: code,
            confidence: reportedConfidence,
            isLowConfidence: reportedConfidence < 0.45
        )
    }

    private struct WordBalance {
        var chinese = 0
        var other = 0
        var startsWithChinese = false
        var isTied: Bool { chinese == other }
    }

    private static func mixedScriptWordBalance(in text: String) -> WordBalance {
        var balance = WordBalance()
        balance.startsWithChinese = text.unicodeScalars.first(where: CharacterSet.letters.contains).map(isHan) ?? false
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.simplifiedChinese)
        func count(_ run: String, chinese: Bool) {
            tokenizer.string = run
            var previousWordEnd: String.Index?
            tokenizer.enumerateTokens(in: run.startIndex..<run.endIndex) { range, _ in
                guard run[range].unicodeScalars.contains(where: CharacterSet.letters.contains) else { return true }
                let joinsPrevious = !chinese && previousWordEnd.map { end in
                    let separator = run[end..<range.lowerBound]
                    return !separator.isEmpty && separator.allSatisfy { $0 == "-" || $0 == "_" }
                } == true
                previousWordEnd = range.upperBound
                if joinsPrevious { return true }
                if chinese { balance.chinese += 1 } else { balance.other += 1 }
                return true
            }
        }
        var run = ""
        var runIsChinese = false
        for scalar in text.unicodeScalars {
            let chinese = isHan(scalar)
            if !run.isEmpty && chinese != runIsChinese {
                count(run, chinese: runIsChinese)
                run = ""
            }
            run.unicodeScalars.append(scalar)
            runIsChinese = chinese
        }
        if !run.isEmpty { count(run, chinese: runIsChinese) }
        return balance
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v)
            || (0xF900...0xFAFF).contains(v) || (0x20000...0x2FA1F).contains(v)
    }

    private struct ScriptCounts {
        var letters = 0, asciiLetters = 0, han = 0, kana = 0, hangul = 0, punctuationOrSymbols = 0
    }

    private static func scriptCounts(in text: String) -> ScriptCounts {
        var result = ScriptCounts()
        for scalar in text.unicodeScalars {
            let value = scalar.value
            let isLetter = CharacterSet.letters.contains(scalar)
            if isLetter { result.letters += 1 }
            if (65...90).contains(value) || (97...122).contains(value) { result.asciiLetters += 1 }
            if isHan(scalar) { result.han += 1 }
            if isLetter && (0x3040...0x30FF).contains(value) { result.kana += 1 }
            if isLetter && ((0x1100...0x11FF).contains(value) || (0xAC00...0xD7AF).contains(value)) { result.hangul += 1 }
            if CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar) {
                result.punctuationOrSymbols += 1
            }
        }
        return result
    }

    private static func looksLikeURL(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace) else { return false }
        let lower = text.lowercased()
        return ["http://", "https://", "www.", "mailto:"].contains(where: lower.hasPrefix)
    }

    private static func looksLikeCode(_ text: String, counts: ScriptCounts) -> Bool {
        guard counts.letters > 0 else { return true }
        let codeMarkers = ["=>", "::", "{", "}", "</", ";", "func ", "let ", "var "]
        guard codeMarkers.contains(where: text.contains) else { return false }
        let significant = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
        return significant > 0 && Double(counts.punctuationOrSymbols) / Double(significant) >= 0.15
    }
}
