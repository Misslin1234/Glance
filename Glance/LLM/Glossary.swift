import Foundation

enum GlossaryTarget: Hashable, Codable, Sendable {
    case language(TargetLanguage)
    case allLanguages

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if raw == "all" {
            self = .allLanguages
        } else if let language = TargetLanguage(rawValue: raw) {
            self = .language(language)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown glossary target: \(raw)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .language(let language): try container.encode(language.rawValue)
        case .allLanguages: try container.encode("all")
        }
    }
}

struct GlossaryEntry: Equatable, Codable, Sendable, Identifiable {
    struct Key: Hashable {
        let target: GlossaryTarget
        let source: String
    }

    var id = UUID()
    var source: String
    var translation: String
    var target: GlossaryTarget?

    init(
        id: UUID = UUID(),
        source: String,
        translation: String,
        target: GlossaryTarget = .language(.simplifiedChinese)
    ) {
        self.id = id
        self.source = source
        self.translation = translation
        self.target = target
    }

    var isConfigured: Bool {
        !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && target != nil
            && !hasInvalidAllLanguagesTarget
    }

    var hasInvalidAllLanguagesTarget: Bool {
        target == .allLanguages
            && source.trimmingCharacters(in: .whitespacesAndNewlines)
                != translation.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var key: Key? {
        guard let target else { return nil }
        let normalized = source.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        return Key(target: target, source: normalized)
    }

    static func conflictingIDs(in entries: [GlossaryEntry]) -> Set<UUID> {
        var groups: [Key: [GlossaryEntry]] = [:]
        for entry in entries where entry.isConfigured {
            if let key = entry.key { groups[key, default: []].append(entry) }
        }
        return Set(groups.values.flatMap { group in
            Set(group.map { $0.translation.trimmingCharacters(in: .whitespacesAndNewlines) }).count > 1
                ? group.map(\.id) : []
        })
    }
}
