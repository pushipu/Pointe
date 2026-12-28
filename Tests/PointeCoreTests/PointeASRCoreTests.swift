import Foundation
import PointeCore
import XCTest

final class PointeASRCoreTests: XCTestCase {
    func testCatalogHasAll37UpstreamPacksWithValidHashesAndSizes() {
        XCTAssertEqual(TinyASRModelCatalog.allPacks.count, 37)
        XCTAssertEqual(TinyASRModelCatalog.featuredPacks.count, 9)
        let ids = Set(TinyASRModelCatalog.allPacks.map(\.id))
        XCTAssertEqual(ids.count, TinyASRModelCatalog.allPacks.count, "Duplicate model pack IDs")

        for pack in TinyASRModelCatalog.allPacks {
            XCTAssertFalse(pack.languages.isEmpty, "Pack \(pack.id) has no languages")
            XCTAssertGreaterThan(pack.compressedBytes, 25_000_000, "Unexpected size for \(pack.id)")
            XCTAssertEqual(pack.gitBlobSHA1.count, 40, "Expected 40-char SHA-1 for \(pack.id)")
            XCTAssertTrue(pack.downloadURL.absoluteString.hasSuffix("/models/\(pack.id).tzf.gz"))
            XCTAssertTrue(pack.downloadURL.absoluteString.contains(TinyASRUpstream.pinnedCommit))
        }

        // Every Pointe UI language maps to a featured pack.
        for uiLang in AppLanguage.allCases {
            let rec = TinyASRModelCatalog.recommendedPack(for: uiLang)
            XCTAssertTrue(rec.isFeatured, "Recommended pack for \(uiLang.rawValue) should be featured")
        }
    }

    func testGitBlobSHA1VerificationMatchesGitHashObject() {
        // `printf 'hello\n' | git hash-object --stdin` == ce013625030ba8dba906f756967f9e9ca394464a
        let sample = Data("hello\n".utf8)
        XCTAssertEqual(
            TinyASRModelCatalog.gitBlobSHA1(for: sample),
            "ce013625030ba8dba906f756967f9e9ca394464a"
        )
        XCTAssertTrue(TinyASRModelCatalog.verifyGitBlobSHA1(sample, expectedSHA1: "CE013625030BA8DBA906F756967F9E9CA394464A"))
        XCTAssertFalse(TinyASRModelCatalog.verifyGitBlobSHA1(Data("tampered\n".utf8), expectedSHA1: "ce013625030ba8dba906f756967f9e9ca394464a"))
    }

    func testLanguagePolicyPreservesCaseSensitiveUpstreamCodes() {
        let zhPack = TinyASRModelCatalog.pack(id: "zh")!
        let zhAuto = TinyASRLanguagePolicy.resolve(
            supportedCodes: zhPack.languages,
            selectedCodes: [],
            uiLanguage: .zhHant
        )
        XCTAssertTrue(zhAuto.isAuto)
        XCTAssertNil(zhAuto.langs)
        XCTAssertEqual(zhAuto.startLang, "zh-Hant")

        let zhPinned = TinyASRLanguagePolicy.resolve(
            supportedCodes: zhPack.languages,
            selectedCodes: ["zh-hans"],
            uiLanguage: .en
        )
        XCTAssertFalse(zhPinned.isAuto)
        XCTAssertEqual(zhPinned.langs, "zh-Hans")
        XCTAssertEqual(zhPinned.startLang, "zh-Hans")

        let ruEnPack = TinyASRModelCatalog.pack(id: "en-ru-uk")!
        let ruEn = TinyASRLanguagePolicy.resolve(
            supportedCodes: ruEnPack.languages,
            selectedCodes: ["ru", "en"],
            uiLanguage: .ru
        )
        XCTAssertEqual(ruEn.langs, "ru,en")
        XCTAssertEqual(ruEn.startLang, "ru")

        let single = TinyASRLanguagePolicy.resolve(
            supportedCodes: ["ko"],
            selectedCodes: [],
            uiLanguage: .en
        )
        XCTAssertEqual(single.langs, "ko")
        XCTAssertEqual(single.startLang, "ko")
    }

    func testTranscriptReducerConsumesUpstreamEventArraySchema() throws {
        var reducer = TinyASRTranscriptReducer()

        // Exact payload emitted by real `libtinyasr.dylib` ABI v9 on silence / startup.
        try reducer.consume(jsonData: Data(#"[{"type":"language","lang":"ru"},{"type":"partial","open":[{"text":"Привет","join":false}],"tail":[{"text":"мир","join":false}]}]"#.utf8))
        XCTAssertEqual(reducer.detectedLanguage, "ru")
        let partial = reducer.snapshot(isFinal: false)
        XCTAssertEqual(partial.text, "Привет мир")
        XCTAssertEqual(partial.committed, "")
        XCTAssertEqual(partial.open, "Привет мир")

        // Commit sentence with joined punctuation + new partial tail.
        try reducer.consume(jsonData: Data(#"[{"type":"commit","words":[{"text":"Привет","join":false},{"text":",","join":true},{"text":"мир!","join":false}]},{"type":"partial","open":[{"text":"Как","join":false}],"tail":[]}]"#.utf8))
        let mid = reducer.snapshot(isFinal: false)
        XCTAssertEqual(mid.committed, "Привет, мир!")
        XCTAssertEqual(mid.open, "Как")
        XCTAssertEqual(mid.text, "Привет, мир! Как")

        // Second-pass replace event with paragraph break and eou probability.
        try reducer.consume(jsonData: Data(#"[{"type":"eou","p":0.92},{"type":"replace","words":[{"text":"Привет,","join":false},{"text":"мир!","join":false},{"text":"\n\n","join":true},{"text":"Как","join":false},{"text":"дела?","join":false}]}]"#.utf8))
        XCTAssertEqual(reducer.lastEOUProbability, 0.92)
        let final = reducer.snapshot(isFinal: true)
        XCTAssertEqual(final.text, "Привет, мир!\n\nКак дела?")
        XCTAssertTrue(final.open.isEmpty)
        XCTAssertEqual(final.detectedLanguage, "ru")

        // CJK joined characters never get unwanted spaces.
        var jaReducer = TinyASRTranscriptReducer()
        try jaReducer.consume(jsonData: Data(#"[{"type":"commit","words":[{"text":"今日","join":true},{"text":"は","join":true},{"text":"晴れ","join":true}]}]"#.utf8))
        XCTAssertEqual(jaReducer.snapshot(isFinal: true).text, "今日は晴れ")

        XCTAssertThrowsError(try reducer.consume(jsonData: Data("not-json".utf8)))
        XCTAssertThrowsError(try reducer.consume(jsonData: Data(#"{"not":"array"}"#.utf8)))
    }

    func testShortcutSerializationAndParsing() {
        let hold = PointeShortcut.defaultHoldToDictate
        XCTAssertEqual(hold.displayString, "⌃ ⌥")
        XCTAssertEqual(PointeShortcut(storageValue: hold.storageValue), hold)

        let handsFree = PointeShortcut.defaultHandsFree
        XCTAssertEqual(handsFree.displayString, "⌃ ⌥ ×2")
        XCTAssertEqual(PointeShortcut(storageValue: handsFree.storageValue), handsFree)

        let combo = PointeShortcut.keyCombo(PointeKeyCombo(keyCode: 2, modifiers: [.command, .shift]))
        XCTAssertEqual(combo.displayString, "⌘ ⇧ D")
        XCTAssertEqual(combo.storageValue, "combo:2:cmd+shift")
        XCTAssertEqual(PointeShortcut(storageValue: combo.storageValue), combo)
        XCTAssertTrue(combo.usesCarbonHotKey)
        XCTAssertFalse(combo.requiresModifierMonitoring)

        let f5 = PointeKeyCombo(keyCode: 96, modifiers: [])
        XCTAssertTrue(f5.isValidGlobalHotKey)
        XCTAssertEqual(f5.displayString, "F5")

        let bareLetter = PointeKeyCombo(keyCode: 2, modifiers: [])
        XCTAssertFalse(bareLetter.isValidGlobalHotKey)
        XCTAssertNil(PointeKeyCombo(storageString: "combo:2:"))

        XCTAssertEqual(PointeShortcut(storageValue: ""), .disabled)
    }

    func testModifierGestureDetectorDistinguishesHoldDoubleTapAndCancelledChord() {
        let chord: PointeModifierFlags = [.control, .option]
        var detector = PointeModifierGestureDetector(actions: [
            .init(id: "hold", shortcut: .init(modifiers: chord, doubleTap: false)),
            .init(id: "handsfree", shortcut: .init(modifiers: chord, doubleTap: true)),
        ], holdThreshold: 0.25, doubleTapWindow: 0.40)

        // Hold for 0.30s -> holdBegan + holdEnded on release.
        XCTAssertEqual(detector.handleFlagsChanged(chord, at: 1.00), [])
        XCTAssertEqual(detector.tick(at: 1.20), [])
        XCTAssertEqual(detector.tick(at: 1.26), [.holdBegan("hold")])
        XCTAssertEqual(detector.handleFlagsChanged([], at: 1.80), [.holdEnded("hold")])

        // Quick double-tap -> doubleTapTriggered.
        XCTAssertEqual(detector.handleFlagsChanged(chord, at: 3.00), [])
        XCTAssertEqual(detector.handleFlagsChanged([], at: 3.08), [])
        XCTAssertEqual(detector.handleFlagsChanged(chord, at: 3.20), [])
        XCTAssertEqual(detector.handleFlagsChanged([], at: 3.28), [.doubleTapTriggered("handsfree")])

        // Realistic staggered press/release (⌃ down -> ⌃⌥ down -> ⌃ still down -> all up) × 2.
        XCTAssertEqual(detector.handleFlagsChanged([.control], at: 4.00), [])
        XCTAssertEqual(detector.handleFlagsChanged(chord, at: 4.02), [])
        XCTAssertEqual(detector.handleFlagsChanged([.option], at: 4.08), [])
        XCTAssertNil(detector.pendingHoldDeadline, "Partial release should cancel pending hold timer")
        XCTAssertEqual(detector.handleFlagsChanged([], at: 4.10), [])
        XCTAssertEqual(detector.handleFlagsChanged([.option], at: 4.22), [])
        XCTAssertEqual(detector.handleFlagsChanged(chord, at: 4.24), [])
        XCTAssertEqual(detector.handleFlagsChanged([.control], at: 4.30), [])
        XCTAssertEqual(detector.handleFlagsChanged([], at: 4.32), [.doubleTapTriggered("handsfree")])

        // Partial release held longer than holdThreshold must not trigger holdBegan.
        XCTAssertEqual(detector.handleFlagsChanged(chord, at: 4.60), [])
        XCTAssertEqual(detector.handleFlagsChanged([.control], at: 4.68), [])
        XCTAssertEqual(detector.tick(at: 4.95), [])
        XCTAssertEqual(detector.handleFlagsChanged([], at: 5.00), [])

        // Pressing an ordinary key while holding modifiers cancels the gesture.
        XCTAssertEqual(detector.handleFlagsChanged(chord, at: 6.00), [])
        detector.handleOtherKeyDown()
        XCTAssertEqual(detector.tick(at: 6.40), [])
        XCTAssertEqual(detector.handleFlagsChanged([], at: 6.50), [])
    }

    func testDictationLifecycleStateGuardsStaleGenerations() {
        var state = DictationLifecycleState()
        let g1 = state.begin(handsFree: false)
        XCTAssertNotNil(g1)
        XCTAssertNil(state.begin(handsFree: true), "Cannot begin while awaiting permission")
        XCTAssertFalse(state.permissionResolved(generation: 999, granted: true))
        XCTAssertTrue(state.permissionResolved(generation: g1!, granted: true))
        XCTAssertEqual(state.phase, .recording)
        XCTAssertTrue(state.release())
        XCTAssertEqual(state.phase, .finishing)
        XCTAssertTrue(state.finish(generation: g1!))
        XCTAssertEqual(state.phase, .idle)

        let g2 = state.begin(handsFree: true)!
        state.cancel()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(state.permissionResolved(generation: g2, granted: true))
    }

    func testStreamingDeltaEmitsAdditiveChunksAndHandlesSecondPassWithoutDuplicates() {
        var delta = DictationStreamingDelta()

        // Monotonic live commits produce exact additive deltas with spaces intact.
        XCTAssertEqual(delta.consumeCommitted("Привет, мир."), "Привет, мир.")
        XCTAssertEqual(delta.consumeCommitted("Привет, мир."), "")
        XCTAssertEqual(delta.consumeCommitted("Привет, мир. Как дела?"), " Как дела?")
        XCTAssertEqual(delta.emittedText, "Привет, мир. Как дела?")

        // Second-pass replace refines punctuation in earlier text and appends a final phrase ->
        // emits only the genuinely new trailing words without duplicating earlier sentences.
        let tail = delta.consumeFinal("Привет мир! Как дела? Всё отлично.")
        XCTAssertEqual(tail, " Всё отлично.")

        // Fresh short dictation (no live commits before finish) delivers entire refined text at once.
        var shortDelta = DictationStreamingDelta()
        XCTAssertEqual(shortDelta.consumeFinal("Короткая фраза."), "Короткая фраза.")
    }

    func testDictationTargetPolicyProtectsSecureFieldsAndTerminals() {
        XCTAssertFalse(DictationTargetPolicy.isEditableTextElement(
            role: "AXTextField", subrole: "AXSecureTextField", isSecure: true, isEnabled: true,
            isEditableFlag: true, isValueSettable: true, isSelectedTextSettable: true, isSelectedRangeSettable: true,
            bundleIdentifier: "com.apple.Safari"
        ))
        XCTAssertTrue(DictationTargetPolicy.isEditableTextElement(
            role: "AXTextArea", subrole: nil, isSecure: false, isEnabled: true,
            isEditableFlag: nil, isValueSettable: true, isSelectedTextSettable: false, isSelectedRangeSettable: true,
            bundleIdentifier: "com.apple.Notes"
        ))
        XCTAssertTrue(DictationTargetPolicy.isEditableTextElement(
            role: "AXWebArea", subrole: nil, isSecure: false, isEnabled: true,
            isEditableFlag: true, isValueSettable: false, isSelectedTextSettable: false, isSelectedRangeSettable: false,
            bundleIdentifier: "com.google.Chrome"
        ))
        XCTAssertFalse(DictationTargetPolicy.isEditableTextElement(
            role: "AXButton", subrole: nil, isSecure: false, isEnabled: true,
            isEditableFlag: nil, isValueSettable: false, isSelectedTextSettable: false, isSelectedRangeSettable: false,
            bundleIdentifier: "com.apple.finder"
        ))

        // Terminal apps flatten newlines to spaces so commands are never accidentally executed.
        XCTAssertEqual(
            DictationTargetPolicy.insertionText("ls -la\n\nrm -rf", bundleIdentifier: "com.apple.Terminal"),
            "ls -la rm -rf"
        )
        XCTAssertEqual(
            DictationTargetPolicy.insertionText("Line 1\n\nLine 2", bundleIdentifier: "com.apple.Notes"),
            "Line 1\n\nLine 2"
        )
    }

    func testHUDPlacementFlipsAboveBottomEdgeAndRespectsDeadZone() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cardSize = CGSize(width: 620, height: 112)

        // Normal center anchor -> placed below pointer.
        let midOrigin = DictationHUDPlacement.targetOrigin(anchor: CGPoint(x: 700, y: 500), panelSize: cardSize, visibleFrame: screen)
        XCTAssertLessThan(midOrigin.y + cardSize.height, 500)
        XCTAssertGreaterThanOrEqual(midOrigin.x, 14)

        // Near bottom edge -> flips cleanly above pointer.
        let bottomOrigin = DictationHUDPlacement.targetOrigin(anchor: CGPoint(x: 700, y: 80), panelSize: cardSize, visibleFrame: screen)
        XCTAssertGreaterThan(bottomOrigin.y, 80)

        // Near right edge -> clamped inside screen margin.
        let rightOrigin = DictationHUDPlacement.targetOrigin(anchor: CGPoint(x: 1410, y: 500), panelSize: cardSize, visibleFrame: screen)
        XCTAssertLessThanOrEqual(rightOrigin.x + cardSize.width, screen.maxX - 14)

        // Micro-jitter inside deadZone leaves anchor unchanged.
        let anchor = CGPoint(x: 500, y: 500)
        XCTAssertEqual(DictationHUDPlacement.stabilizedAnchor(pointer: CGPoint(x: 506, y: 504), currentAnchor: anchor, deadZone: 16), anchor)
        let moved = DictationHUDPlacement.stabilizedAnchor(pointer: CGPoint(x: 540, y: 500), currentAnchor: anchor, deadZone: 16)
        XCTAssertEqual(moved.x, 524, accuracy: 0.01)

        // Trailing window caps long transcripts cleanly on a word boundary.
        let longText = (1...80).map { "слово\($0)" }.joined(separator: " ")
        let windowed = DictationHUDPlacement.trailingWindow(longText, maxCharacters: 120)
        XCTAssertTrue(windowed.hasPrefix("…"))
        XCTAssertLessThanOrEqual(windowed.count, 122)
    }

    func testDictationHUDPalettePreservesPhysicalMaterialsAcrossAllCursorPacks() {
        var distinctAccents = Set<String>()
        for pack in BuiltinCursorPacks.all {
            let trail = CursorTrailTheme.extract(from: pack)
            for isDark in [false, true] {
                let palette = DictationHUDPalette.make(pack: pack, trailTheme: trail, isDark: isDark)

                // Pocket Recorder ABS/anodized chassis must keep physical lightness and restrained saturation.
                let chassisLum = palette.recorderChassis.luminance
                if isDark {
                    XCTAssertLessThan(chassisLum, 0.20, "\(pack.id) dark anodized chassis lost dark metal look")
                } else {
                    XCTAssertGreaterThan(chassisLum, 0.80, "\(pack.id) light ABS chassis lost matte warm-bone look")
                }

                // OLED glass stays dark enough for crisp WCAG AAA cream text contrast.
                XCTAssertLessThan(palette.recorderOLED.luminance, 0.14, "\(pack.id) OLED glass became too bright")

                // Ink & Slip paper stays authentic archival rag in light mode and warm inkstone in dark mode.
                if isDark {
                    XCTAssertLessThan(palette.paperBase.luminance, 0.16, "\(pack.id) dark paper lost inkstone depth")
                } else {
                    XCTAssertGreaterThan(palette.paperBase.luminance, 0.85, "\(pack.id) light paper lost cotton warmth")
                    // Print-calibrated fountain-pen pigment must remain legible on light cotton paper.
                    XCTAssertLessThan(palette.editorialInk.luminance, 0.48, "\(pack.id) editorial ink too pale on paper")
                }

                // Studio Aperture lens remains deep smoked neutral optical glass.
                XCTAssertLessThan(palette.apertureLensTint.luminance, 0.16, "\(pack.id) aperture lens too bright")
            }

            let lightPalette = DictationHUDPalette.make(pack: pack, trailTheme: trail, isDark: false)
            let sigKey = String(
                format: "%.1f:%.1f:%.1f",
                lightPalette.signalAccent.red,
                lightPalette.signalAccent.green,
                lightPalette.signalAccent.blue
            )
            distinctAccents.insert(sigKey)
        }

        // Cursor packs should visibly differentiate HUD accents while preserving physical substrates.
        XCTAssertGreaterThanOrEqual(distinctAccents.count, 6, "Expected distinct cursor-pack HUD accents")
    }

    func testDictationAudioDynamicsTracksBallisticVUPeakWheelInertiaAndHistory() {
        var dynamics = DictationAudioDynamics()
        XCTAssertEqual(dynamics.history.count, DictationAudioDynamics.historyCount)
        XCTAssertEqual(dynamics.formattedElapsed, "00:00")

        // Speak loudly for 0.6s -> VU rises, peak holds, wheel accelerates, history fills.
        for _ in 0..<36 {
            dynamics.pushAudioLevel(0.85)
            dynamics.advance(dt: 1.0 / 60.0, isListening: true, isFinishing: false, reducedMotion: false)
        }
        XCTAssertGreaterThan(dynamics.vuLevel, 0.6)
        XCTAssertGreaterThanOrEqual(dynamics.vuPeakHold, dynamics.vuLevel)
        XCTAssertGreaterThan(dynamics.wheelVelocity, 1.5)
        XCTAssertGreaterThan(dynamics.history.last ?? 0, 0.5)

        let peakRightAfterSpeech = dynamics.vuPeakHold
        dynamics.triggerWordImpulse(progressHint: 0.72)
        XCTAssertGreaterThan(dynamics.stringExcitation, 0.5)

        // Silence for 0.25s -> vuLevel drops while peak hold lingers near peak.
        for _ in 0..<15 {
            dynamics.advance(dt: 1.0 / 60.0, isListening: true, isFinishing: false, reducedMotion: false)
        }
        XCTAssertLessThan(dynamics.vuLevel, peakRightAfterSpeech * 0.65)
        XCTAssertGreaterThanOrEqual(dynamics.vuPeakHold, peakRightAfterSpeech * 0.95)

        // Reduced motion stops wheel spin cleanly.
        dynamics.advance(dt: 1.0 / 60.0, isListening: true, isFinishing: false, reducedMotion: true)
        XCTAssertEqual(dynamics.wheelVelocity, 0)
    }
}
