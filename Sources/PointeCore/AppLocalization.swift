import Combine
import Foundation

/// User-selectable language preference for Pointe (system default or explicit locale).
public enum AppLanguageChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case en
    case ru
    case es
    case fr
    case de
    case it
    case ptBR = "pt-BR"
    case pl
    case tr
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja
    case ko
    case ar

    public var id: String { rawValue }

    public var explicitLanguage: AppLanguage? {
        switch self {
        case .system: return nil
        default: return AppLanguage(rawValue: rawValue)
        }
    }
}

/// Supported concrete localizations bundled in `PointeCore` (`*.lproj/Localizable.strings`).
public enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case en
    case ru
    case es
    case fr
    case de
    case it
    case ptBR = "pt-BR"
    case pl
    case tr
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja
    case ko
    case ar

    public var id: String { rawValue }

    /// Native autonym displayed in the language picker regardless of the active UI language.
    public var nativeDisplayName: String {
        switch self {
        case .en: return "English"
        case .ru: return "Русский"
        case .es: return "Español"
        case .fr: return "Français"
        case .de: return "Deutsch"
        case .it: return "Italiano"
        case .ptBR: return "Português (Brasil)"
        case .pl: return "Polski"
        case .tr: return "Türkçe"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .ar: return "العربية"
        }
    }

    /// English name used when instructing external AI models.
    public var englishName: String {
        switch self {
        case .en: return "English"
        case .ru: return "Russian"
        case .es: return "Spanish"
        case .fr: return "French"
        case .de: return "German"
        case .it: return "Italian"
        case .ptBR: return "Brazilian Portuguese"
        case .pl: return "Polish"
        case .tr: return "Turkish"
        case .zhHans: return "Simplified Chinese"
        case .zhHant: return "Traditional Chinese"
        case .ja: return "Japanese"
        case .ko: return "Korean"
        case .ar: return "Arabic"
        }
    }

    /// `true` for right-to-left scripts so SwiftUI and AppKit mirror layout automatically.
    public var isRightToLeft: Bool {
        self == .ar
    }

    public static func resolve(_ choice: AppLanguageChoice, preferredLanguages: [String]) -> AppLanguage {
        if let explicit = choice.explicitLanguage {
            return explicit
        }
        for rawIdentifier in preferredLanguages {
            let normalized = rawIdentifier.lowercased().replacingOccurrences(of: "_", with: "-")
            if normalized.hasPrefix("zh-hant") || normalized.hasPrefix("zh-tw")
                || normalized.hasPrefix("zh-hk") || normalized.hasPrefix("zh-mo") {
                return .zhHant
            }
            if normalized.hasPrefix("zh") {
                return .zhHans
            }
            if normalized.hasPrefix("pt") {
                return .ptBR
            }
            let base = String(normalized.split(separator: "-").first ?? "")
            if let match = AppLanguage(rawValue: base) {
                return match
            }
        }
        return .en
    }
}

/// Central localization coordinator backing live in-app language switching (including RTL)
/// via standard `.lproj/Localizable.strings` bundles inside `PointeCore`.
public final class AppLocalization: ObservableObject, @unchecked Sendable {
    public static let shared = AppLocalization()
    public static let changedNotification = Notification.Name("io.pointe.mac.languageChanged")

    public let objectWillChange = ObservableObjectPublisher()

    private let lock = NSLock()
    private var choice: AppLanguageChoice = .system
    private var language: AppLanguage
    private let preferredLanguages: @Sendable () -> [String]
    private var localeObserver: NSObjectProtocol?

    private static let tablesByLanguage: [AppLanguage: [String: String]] = {
        var result: [AppLanguage: [String: String]] = [:]
        for lang in AppLanguage.allCases {
            if let table = loadStringsTable(for: lang) {
                result[lang] = table
            }
        }
        return result
    }()

    public init(preferredLanguages: @escaping @Sendable () -> [String] = { Locale.preferredLanguages }) {
        self.preferredLanguages = preferredLanguages
        self.language = AppLanguage.resolve(.system, preferredLanguages: preferredLanguages())
        self.localeObserver = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.preference == .system else { return }
            self.configure(preference: .system)
        }
    }

    public var preference: AppLanguageChoice { lock.withLock { choice } }
    public var resolvedLanguage: AppLanguage { lock.withLock { language } }
    public var locale: Locale { Locale(identifier: resolvedLanguage.rawValue) }
    public var isRightToLeft: Bool { resolvedLanguage.isRightToLeft }

    public func configure(preference: AppLanguageChoice) {
        let resolved = AppLanguage.resolve(preference, preferredLanguages: preferredLanguages())
        let changed = lock.withLock {
            let changed = choice != preference || language != resolved
            choice = preference
            language = resolved
            return changed
        }
        guard changed else { return }
        let notify = { [self] in
            objectWillChange.send()
            NotificationCenter.default.post(name: Self.changedNotification, object: self)
        }
        if Thread.isMainThread {
            notify()
        } else {
            DispatchQueue.main.async(execute: notify)
        }
    }

    public func text(_ key: String, arguments: [CVarArg] = []) -> String {
        let lang = resolvedLanguage
        let template = Self.tablesByLanguage[lang]?[key]
            ?? Self.tablesByLanguage[.en]?[key]
            ?? key
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    public static func stringsTable(for language: AppLanguage) -> [String: String] {
        tablesByLanguage[language] ?? [:]
    }

    private static func loadStringsTable(for language: AppLanguage) -> [String: String]? {
        let candidates = [language.rawValue, language.rawValue.lowercased(), language.rawValue.replacingOccurrences(of: "-", with: "_")]
        for name in candidates {
            if let url = Bundle.module.url(forResource: "Localizable", withExtension: "strings", subdirectory: "\(name).lproj"),
               let dict = NSDictionary(contentsOf: url) as? [String: String] {
                return dict
            }
            if let lprojPath = Bundle.module.path(forResource: name, ofType: "lproj"),
               let bundle = Bundle(path: lprojPath),
               let url = bundle.url(forResource: "Localizable", withExtension: "strings"),
               let dict = NSDictionary(contentsOf: url) as? [String: String] {
                return dict
            }
        }
        return nil
    }

    deinit {
        if let localeObserver {
            NotificationCenter.default.removeObserver(localeObserver)
        }
    }
}

public func L(_ key: String, _ arguments: CVarArg...) -> String {
    AppLocalization.shared.text(key, arguments: arguments)
}
