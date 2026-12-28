import CryptoKit
import Foundation

/// Upstream provenance and pinned commit for `dkaraush/tinyasr` (GPL-3.0-or-later).
public enum TinyASRUpstream {
    public static let repositoryURL = URL(string: "https://github.com/dkaraush/tinyasr")!
    public static let yodasDatasetURL = URL(string: "https://huggingface.co/datasets/espnet/yodas3")!
    public static let sileroVADURL = URL(string: "https://github.com/snakers4/silero-vad")!
    public static let kotibURL = URL(string: "https://kotib.ai/")!
    public static let gplV3URL = URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!

    public static let pinnedCommit = "fe093cb214523821999dc66caca0a5ba0d87c07e"
    public static let shortCommit = "fe093cb"
    public static let versionTag = "20261216-fe093cb"
    public static let abiVersion: UInt32 = 9
    public static let rawModelsBaseURL = "https://raw.githubusercontent.com/dkaraush/tinyasr/\(pinnedCommit)/models/"
}

/// Shared support model artifacts required/optional alongside any acoustic `.tzf` pack.
public struct TinyASRSupportArtifact: Equatable, Hashable, Sendable {
    public let fileName: String
    public let compressedFileName: String
    public let compressedBytes: Int64
    public let gitBlobSHA1: String
    public let isOptional: Bool

    public var downloadURL: URL {
        URL(string: TinyASRUpstream.rawModelsBaseURL + compressedFileName)!
    }

    public static let sileroVAD = TinyASRSupportArtifact(
        fileName: "silero_vad.onnx",
        compressedFileName: "silero_vad.onnx.gz",
        compressedBytes: 1_936_861,
        gitBlobSHA1: "a7c248644718ed29544de783889463a292995045",
        isOptional: false
    )

    public static let tinyPar = TinyASRSupportArtifact(
        fileName: "tinypar.tpar",
        compressedFileName: "tinypar.tpar.gz",
        compressedBytes: 714_848,
        gitBlobSHA1: "32979b5bb15f2d83da7d5de3a78cd2c402d41011",
        isOptional: true
    )

    public static let all: [TinyASRSupportArtifact] = [.sileroVAD, .tinyPar]
}

/// A downloadable quantized INT4 acoustic model pack from `dkaraush/tinyasr`.
public struct TinyASRModelPack: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let languages: [String]
    public let compressedBytes: Int64
    public let gitBlobSHA1: String
    public let isFeatured: Bool

    public init(
        id: String,
        displayName: String,
        languages: [String],
        compressedBytes: Int64,
        gitBlobSHA1: String,
        isFeatured: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.languages = languages
        self.compressedBytes = compressedBytes
        self.gitBlobSHA1 = gitBlobSHA1
        self.isFeatured = isFeatured
    }

    public var fileName: String { "\(id).tzf" }
    public var compressedFileName: String { "\(id).tzf.gz" }

    public var downloadURL: URL {
        URL(string: TinyASRUpstream.rawModelsBaseURL + compressedFileName)!
    }

    public var formattedDownloadSize: String {
        let megabytes = Double(compressedBytes) / 1_048_576.0
        return String(format: "%.1f MB", megabytes)
    }

    public func matches(searchQuery rawQuery: String, locale: Locale = .current) -> Bool {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return true }
        if id.lowercased().contains(query) || displayName.lowercased().contains(query) {
            return true
        }
        for code in languages {
            if code.lowercased().contains(query) {
                return true
            }
            if TinyASRModelCatalog.languageDisplayName(for: code, locale: locale).lowercased().contains(query) {
                return true
            }
            if TinyASRModelCatalog.languageDisplayName(for: code, locale: Locale(identifier: "en")).lowercased().contains(query) {
                return true
            }
        }
        return false
    }
}

/// Complete catalog of all 37 official quantized INT4 model packs at `dkaraush/tinyasr@fe093cb`.
public enum TinyASRModelCatalog {
    public static let defaultPackID = "en-ru-uk"

    /// Packs matching Pointe's 14 UI languages come first, followed by all remaining upstream packs.
    public static let allPacks: [TinyASRModelPack] = [
        // Featured packs (covering all 14 Pointe UI languages)
        TinyASRModelPack(
            id: "en-ru-uk",
            displayName: "English, Russian, Ukrainian",
            languages: ["en", "ru", "uk"],
            compressedBytes: 33_400_935,
            gitBlobSHA1: "b3c9fc7d8f0270eaeae847dfb85d43e81450308f",
            isFeatured: true
        ),
        TinyASRModelPack(
            id: "en-es-it-pt",
            displayName: "English, Spanish, Italian, Portuguese",
            languages: ["en", "es", "it", "pt"],
            compressedBytes: 32_201_841,
            gitBlobSHA1: "fa7fd4dd5521159511303a93b307cef17dfbd7b7",
            isFeatured: true
        ),
        TinyASRModelPack(
            id: "fr-de",
            displayName: "French, German",
            languages: ["fr", "de"],
            compressedBytes: 32_274_593,
            gitBlobSHA1: "12ade73014b8d33d2b7b12fa23b8e8fd5e9180e0",
            isFeatured: true
        ),
        TinyASRModelPack(
            id: "pl-cs-sk",
            displayName: "Polish, Czech, Slovak",
            languages: ["pl", "cs", "sk"],
            compressedBytes: 31_813_790,
            gitBlobSHA1: "793fdfaa21522e330f0e2d62b8bd8154be4d40df",
            isFeatured: true
        ),
        TinyASRModelPack(
            id: "tr-az",
            displayName: "Turkish, Azerbaijani",
            languages: ["tr", "az"],
            compressedBytes: 31_313_514,
            gitBlobSHA1: "1aaa2c366bd33dc6d269f126d5704a2b4aecc2c7",
            isFeatured: true
        ),
        TinyASRModelPack(
            id: "zh",
            displayName: "Chinese (Simplified, Traditional)",
            languages: ["zh-Hans", "zh-Hant"],
            compressedBytes: 37_248_441,
            gitBlobSHA1: "ba43ae0609a817720c61a403bf7f7dd3039740b4",
            isFeatured: true
        ),
        TinyASRModelPack(
            id: "ja",
            displayName: "Japanese (Standard, Hiragana, Katakana)",
            languages: ["ja", "ja-Hira", "ja-Kana"],
            compressedBytes: 38_764_152,
            gitBlobSHA1: "72c82e4d2acc91d8a00adabec8f50d2e7c1266e4",
            isFeatured: true
        ),
        TinyASRModelPack(
            id: "ko",
            displayName: "Korean",
            languages: ["ko"],
            compressedBytes: 37_771_646,
            gitBlobSHA1: "f9bdfb76ffc02fc10a2ae16b1b759f62f5679b08",
            isFeatured: true
        ),
        TinyASRModelPack(
            id: "ar",
            displayName: "Arabic (Standard + 11 Dialects)",
            languages: ["ar", "ar-EG", "ar-Levantine", "ar-Gulf", "ar-IQ", "ar-MA", "ar-DZ", "ar-TN", "ar-LY", "ar-SD", "ar-YE", "ar-MR"],
            compressedBytes: 31_288_207,
            gitBlobSHA1: "e5b5af55e1ffcb6a8810ac80c3f84070c519e02d",
            isFeatured: true
        ),

        // Additional global packs (covering all 75 upstream languages)
        TinyASRModelPack(
            id: "nl-sv-no-da-is-af",
            displayName: "Dutch, Swedish, Norwegian, Danish, Icelandic, Afrikaans",
            languages: ["nl", "sv", "no-Bokmål", "no-Nynorsk", "da", "is", "af"],
            compressedBytes: 38_278_216,
            gitBlobSHA1: "3899856af968762647f00c6d296a93497e87b93b"
        ),
        TinyASRModelPack(
            id: "bg-sr-hr-bs-sl-mk",
            displayName: "Bulgarian, Serbian, Croatian, Bosnian, Slovenian, Macedonian",
            languages: ["bg", "sr", "sr_latn", "hr", "bs", "sl", "mk"],
            compressedBytes: 36_792_926,
            gitBlobSHA1: "b9ac452fb4267758da0232cb4420d6fa2fa7e804"
        ),
        TinyASRModelPack(
            id: "hu-fi-et",
            displayName: "Hungarian, Finnish, Estonian",
            languages: ["hu", "fi", "et"],
            compressedBytes: 37_774_766,
            gitBlobSHA1: "06470ed242f8447ce4fbd9ff5474ab6a1bc18161"
        ),
        TinyASRModelPack(
            id: "ro-sq",
            displayName: "Romanian, Albanian",
            languages: ["ro", "sq"],
            compressedBytes: 36_809_390,
            gitBlobSHA1: "46092b338d97dc2892daa5025f33ea5ce5cccf6c"
        ),
        TinyASRModelPack(
            id: "el",
            displayName: "Greek",
            languages: ["el"],
            compressedBytes: 35_845_004,
            gitBlobSHA1: "5818dac493899ecc51719473660717419e3ff072"
        ),
        TinyASRModelPack(
            id: "lt-lv",
            displayName: "Lithuanian, Latvian",
            languages: ["lt", "lv"],
            compressedBytes: 36_807_639,
            gitBlobSHA1: "86b59bf69fd4cba0d93dbf651f8c6f20320f57d8"
        ),
        TinyASRModelPack(
            id: "be",
            displayName: "Belarusian",
            languages: ["be"],
            compressedBytes: 36_771_925,
            gitBlobSHA1: "4511fad2161cfce94c09f848f9a7ce9930f0c2af"
        ),
        TinyASRModelPack(
            id: "ka-hy",
            displayName: "Georgian, Armenian",
            languages: ["ka", "hy"],
            compressedBytes: 36_813_389,
            gitBlobSHA1: "912d07579523bce90740b97f6c34507873ecd3dd"
        ),
        TinyASRModelPack(
            id: "kk-ky",
            displayName: "Kazakh, Kyrgyz",
            languages: ["kk", "ky"],
            compressedBytes: 37_766_871,
            gitBlobSHA1: "2c7ee4f5d434a94861f4b47bc2fa406a59605ee1"
        ),
        TinyASRModelPack(
            id: "uz",
            displayName: "Uzbek (Latin, Mixed, Cyrillic)",
            languages: ["uz-Latn", "uz-Latin-Russian", "uz-Cyrl"],
            compressedBytes: 34_192_850,
            gitBlobSHA1: "c401f86636f691edb358866ac1deafed68cc812f"
        ),
        TinyASRModelPack(
            id: "tt-ba",
            displayName: "Tatar, Bashkir",
            languages: ["tt", "ba"],
            compressedBytes: 37_754_690,
            gitBlobSHA1: "a1416247f9cfb009222f5ae4fe6ee2463b132fdb"
        ),
        TinyASRModelPack(
            id: "tg",
            displayName: "Tajik",
            languages: ["tg"],
            compressedBytes: 36_742_404,
            gitBlobSHA1: "4890e8659d226ac50c34392eb592f522c1387aa7"
        ),
        TinyASRModelPack(
            id: "tk",
            displayName: "Turkmen",
            languages: ["tk"],
            compressedBytes: 36_778_359,
            gitBlobSHA1: "4747052681da3087fc354083ac8924fad98e2e24"
        ),
        TinyASRModelPack(
            id: "mn",
            displayName: "Mongolian",
            languages: ["mn"],
            compressedBytes: 36_715_471,
            gitBlobSHA1: "a41a44c3da359041fa0ba9e0a9220cd4bd11a799"
        ),
        TinyASRModelPack(
            id: "he",
            displayName: "Hebrew",
            languages: ["he"],
            compressedBytes: 37_799_563,
            gitBlobSHA1: "31950e1a4d12af7f8964f91aefaf7d0b8449eb45"
        ),
        TinyASRModelPack(
            id: "fa",
            displayName: "Persian",
            languages: ["fa"],
            compressedBytes: 35_815_700,
            gitBlobSHA1: "548616f1c77cf1bc24e23b851b1d4f83310f2871"
        ),
        TinyASRModelPack(
            id: "ku",
            displayName: "Kurdish (Kurmanji, Sorani)",
            languages: ["ku-Kurmanji", "ku-Sorani"],
            compressedBytes: 36_787_172,
            gitBlobSHA1: "de6b8d4792a4e1aaaba0ccf8cc228ff0fa72f65a"
        ),
        TinyASRModelPack(
            id: "hi-mr-ur",
            displayName: "Hindi, Marathi, Urdu",
            languages: ["hi", "hi-Deva", "mr", "mr-Deva", "ur"],
            compressedBytes: 31_845_599,
            gitBlobSHA1: "27176a4e7ca0cb5f1b4fe709a5c60c257c372aeb"
        ),
        TinyASRModelPack(
            id: "bn",
            displayName: "Bengali",
            languages: ["bn"],
            compressedBytes: 35_834_382,
            gitBlobSHA1: "ee34ebaeaf5d2688142e9a1fb9daab21744f19a0"
        ),
        TinyASRModelPack(
            id: "gu-bn-pa-si-or-as",
            displayName: "Gujarati, Bengali, Punjabi, Sinhala, Odia, Assamese",
            languages: ["gu", "bn", "pa", "si", "or", "as"],
            compressedBytes: 38_290_793,
            gitBlobSHA1: "55dd275c1bdfaf5ed1d01f5681bac8d145a0c1f2"
        ),
        TinyASRModelPack(
            id: "ta-te-kn-ml",
            displayName: "Tamil, Telugu, Kannada, Malayalam",
            languages: ["ta", "te", "kn", "ml"],
            compressedBytes: 38_749_394,
            gitBlobSHA1: "023013fca051f4992c716fc187a42eb3ffd15deb"
        ),
        TinyASRModelPack(
            id: "vi",
            displayName: "Vietnamese",
            languages: ["vi"],
            compressedBytes: 36_794_081,
            gitBlobSHA1: "eeb9ddeb0ea627bf6e808eb1381d3c5a2d6fd790"
        ),
        TinyASRModelPack(
            id: "id-ms",
            displayName: "Indonesian, Malay",
            languages: ["id", "ms"],
            compressedBytes: 31_307_751,
            gitBlobSHA1: "e62b09365ba24bfeb475a8704dd6c37104669bf6"
        ),
        TinyASRModelPack(
            id: "th-lo",
            displayName: "Thai, Lao",
            languages: ["th", "lo"],
            compressedBytes: 36_804_890,
            gitBlobSHA1: "63c26a1290c918b402e7cb198f3a9e934bc73ff5"
        ),
        TinyASRModelPack(
            id: "my",
            displayName: "Burmese",
            languages: ["my"],
            compressedBytes: 35_838_550,
            gitBlobSHA1: "43675ed1906ef782fd3e6638925d9512b7a50d9a"
        ),
        TinyASRModelPack(
            id: "en-km",
            displayName: "English, Khmer",
            languages: ["en", "km"],
            compressedBytes: 30_127_841,
            gitBlobSHA1: "d27d2c9df9ecf6fdb60a7a4f5a08e22a402c2264"
        ),
        TinyASRModelPack(
            id: "yue",
            displayName: "Cantonese",
            languages: ["yue"],
            compressedBytes: 39_728_127,
            gitBlobSHA1: "072482a3ba57013df0d1028769ff7af8dfa1e42d"
        ),
        TinyASRModelPack(
            id: "am",
            displayName: "Amharic",
            languages: ["am"],
            compressedBytes: 36_730_123,
            gitBlobSHA1: "16a7dd25be899759c681947841406842d7687f32"
        ),
    ]

    public static var featuredPacks: [TinyASRModelPack] {
        allPacks.filter(\.isFeatured)
    }

    public static func pack(id: String) -> TinyASRModelPack? {
        allPacks.first { $0.id == id }
    }

    public static func recommendedPack(for uiLanguage: AppLanguage) -> TinyASRModelPack {
        let preferredID: String
        switch uiLanguage {
        case .en, .ru:
            preferredID = "en-ru-uk"
        case .es, .it, .ptBR:
            preferredID = "en-es-it-pt"
        case .fr, .de:
            preferredID = "fr-de"
        case .pl:
            preferredID = "pl-cs-sk"
        case .tr:
            preferredID = "tr-az"
        case .zhHans, .zhHant:
            preferredID = "zh"
        case .ja:
            preferredID = "ja"
        case .ko:
            preferredID = "ko"
        case .ar:
            preferredID = "ar"
        }
        return pack(id: preferredID) ?? allPacks[0]
    }

    /// Maps upstream language/script codes (including dialect variants) to a friendly display label.
    public static func languageDisplayName(for code: String, locale: Locale = .current) -> String {
        switch code {
        case "zh-Hans":
            return locale.localizedString(forIdentifier: "zh-Hans") ?? "Chinese (Simplified)"
        case "zh-Hant":
            return locale.localizedString(forIdentifier: "zh-Hant") ?? "Chinese (Traditional)"
        case "ja-Hira":
            return "日本語 (Hiragana)"
        case "ja-Kana":
            return "日本語 (Katakana)"
        case "sr_latn":
            return "Srpski (Latin)"
        case "uz-Latn":
            return "Uzbek (Latin)"
        case "uz-Latin-Russian":
            return "Uzbek (Mixed)"
        case "uz-Cyrl":
            return "Uzbek (Cyrillic)"
        case "no-Bokmål":
            return "Norsk (Bokmål)"
        case "no-Nynorsk":
            return "Norsk (Nynorsk)"
        case "hi-Deva":
            return "Hindi (Devanagari)"
        case "mr-Deva":
            return "Marathi (Devanagari)"
        case "ku-Kurmanji":
            return "Kurdish (Kurmanji)"
        case "ku-Sorani":
            return "Kurdish (Sorani)"
        case "ar-Levantine":
            return "Arabic (Levantine)"
        case "ar-Gulf":
            return "Arabic (Gulf)"
        default:
            if let localized = locale.localizedString(forIdentifier: code), !localized.isEmpty {
                return localized.prefix(1).uppercased(with: locale) + localized.dropFirst()
            }
            if let base = code.split(separator: "-").first.map(String.init),
               let localized = locale.localizedString(forLanguageCode: base), !localized.isEmpty {
                let titled = localized.prefix(1).uppercased(with: locale) + localized.dropFirst()
                return base == code ? titled : "\(titled) (\(code))"
            }
            return code
        }
    }

    /// Computes Git's canonical blob SHA-1 (`SHA1("blob <size>\0" + data)`) to verify
    /// downloads fetched from `raw.githubusercontent.com/dkaraush/tinyasr/<commit>/models/`.
    public static func gitBlobSHA1(for data: Data) -> String {
        var hasher = Insecure.SHA1()
        let header = Data("blob \(data.count)\0".utf8)
        hasher.update(data: header)
        hasher.update(data: data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func verifyGitBlobSHA1(_ data: Data, expectedSHA1: String) -> Bool {
        gitBlobSHA1(for: data).caseInsensitiveCompare(expectedSHA1.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }
}
