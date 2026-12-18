import Foundation
import PointeCore
import XCTest

final class LocalizationTests: XCTestCase {
    func testAllFourteenLanguagesResolveAndFlagRTL() {
        XCTAssertEqual(AppLanguage.allCases.count, 14)
        XCTAssertEqual(AppLanguageChoice.allCases.count, 15)

        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["ru-RU"]), .ru)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["zh-Hant-TW"]), .zhHant)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["zh-HK"]), .zhHant)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["zh-Hans-CN"]), .zhHans)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["zh-CN"]), .zhHans)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["pt-PT"]), .ptBR)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["pt-BR"]), .ptBR)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["ar-SA"]), .ar)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["ja-JP"]), .ja)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["ko-KR"]), .ko)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["xx-XX", "de-DE"]), .de)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["xx-XX"]), .en)
        XCTAssertEqual(AppLanguage.resolve(.fr, preferredLanguages: ["ru-RU"]), .fr)

        XCTAssertTrue(AppLanguage.ar.isRightToLeft)
        for lang in AppLanguage.allCases where lang != .ar {
            XCTAssertFalse(lang.isRightToLeft, "\(lang.rawValue) should be LTR")
        }
    }

    func testAllFourteenTablesMatchEnglishKeysAndContainAllBuiltinPacks() {
        let english = AppLocalization.stringsTable(for: .en)
        XCTAssertFalse(english.isEmpty, "English Localizable.strings must load from PointeCore bundle")
        let expectedKeys = Set(english.keys)

        for pack in BuiltinCursorPacks.all {
            let slug = BuiltinCursorPacks.slug(for: pack.id) ?? ""
            XCTAssertTrue(expectedKeys.contains("pack.\(slug).name"), "Missing pack.\(slug).name in en")
            XCTAssertTrue(expectedKeys.contains("pack.\(slug).summary"), "Missing pack.\(slug).summary in en")
        }

        for lang in AppLanguage.allCases {
            let table = AppLocalization.stringsTable(for: lang)
            XCTAssertEqual(
                Set(table.keys),
                expectedKeys,
                "Key mismatch for \(lang.rawValue): missing=\(expectedKeys.subtracting(table.keys).sorted()) extra=\(Set(table.keys).subtracting(expectedKeys).sorted())"
            )
            for (key, value) in table {
                XCTAssertFalse(
                    value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "Empty translation for \(lang.rawValue).\(key)"
                )
            }
        }
    }

    func testExternalPromptUsesPointeBranding() {
        let enPrompt = CursorPackExternalImporter.buildPrompt(theme: "Glass", animated: true, language: .en)
        let ruPrompt = CursorPackExternalImporter.buildPrompt(theme: "Лёд", animated: true, language: .ru)
        let jaPrompt = CursorPackExternalImporter.buildPrompt(theme: "雪", animated: false, language: .ja)

        XCTAssertTrue(enPrompt.contains("Pointe"))
        XCTAssertTrue(ruPrompt.contains("Pointe"))
        XCTAssertTrue(jaPrompt.contains("Pointe"))
        XCTAssertTrue(jaPrompt.contains("Japanese"))
    }
}
