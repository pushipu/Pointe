import Foundation

/// Resolved session language arguments passed into `tinyasr_session_new`.
public struct TinyASRLanguageSelection: Equatable, Sendable {
    public let langs: String?
    public let startLang: String?
    public let effectiveCodes: [String]
    public let isAuto: Bool

    public init(langs: String?, startLang: String?, effectiveCodes: [String], isAuto: Bool) {
        self.langs = langs
        self.startLang = startLang
        self.effectiveCodes = effectiveCodes
        self.isAuto = isAuto
    }
}

/// Maps user language selections and Pointe UI locale onto the exact case-sensitive language
/// codes supported by the currently active `tinyasr` model pack.
public enum TinyASRLanguagePolicy {
    public static func resolve(
        supportedCodes: [String],
        selectedCodes: [String],
        uiLanguage: AppLanguage
    ) -> TinyASRLanguageSelection {
        let canonicalSupported = deduplicated(supportedCodes)
        guard !canonicalSupported.isEmpty else {
            return TinyASRLanguageSelection(langs: nil, startLang: nil, effectiveCodes: [], isAuto: true)
        }

        if canonicalSupported.count == 1 {
            let only = canonicalSupported[0]
            return TinyASRLanguageSelection(langs: only, startLang: only, effectiveCodes: [only], isAuto: false)
        }

        let canonicalLookup = Dictionary(
            canonicalSupported.map { ($0.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var matched: [String] = []
        for raw in selectedCodes {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let exact = canonicalLookup[trimmed.lowercased()], !matched.contains(exact) {
                matched.append(exact)
            }
        }

        let preferredStart = preferredStartCode(for: uiLanguage, within: matched.isEmpty ? canonicalSupported : matched)

        // Empty selection or all codes selected -> auto mode across the pack's full language set.
        if matched.isEmpty || matched.count == canonicalSupported.count {
            return TinyASRLanguageSelection(
                langs: nil,
                startLang: preferredStart,
                effectiveCodes: canonicalSupported,
                isAuto: true
            )
        }

        return TinyASRLanguageSelection(
            langs: matched.joined(separator: ","),
            startLang: preferredStart ?? matched.first,
            effectiveCodes: matched,
            isAuto: false
        )
    }

    private static func preferredStartCode(for uiLanguage: AppLanguage, within codes: [String]) -> String? {
        let lookup = Dictionary(codes.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let candidates: [String]
        switch uiLanguage {
        case .en: candidates = ["en"]
        case .ru: candidates = ["ru"]
        case .es: candidates = ["es"]
        case .fr: candidates = ["fr"]
        case .de: candidates = ["de"]
        case .it: candidates = ["it"]
        case .ptBR: candidates = ["pt", "pt-br"]
        case .pl: candidates = ["pl"]
        case .tr: candidates = ["tr"]
        case .zhHans: candidates = ["zh-hans", "zh"]
        case .zhHant: candidates = ["zh-hant", "zh"]
        case .ja: candidates = ["ja"]
        case .ko: candidates = ["ko"]
        case .ar: candidates = ["ar"]
        }
        for candidate in candidates {
            if let hit = lookup[candidate] { return hit }
        }
        return codes.first
    }

    private static func deduplicated(_ codes: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in codes {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}
