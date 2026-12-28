import CoreGraphics
import Foundation

/// Active delivery mode selected when a dictation session starts (and dynamically downgraded if focus leaves).
public enum DictationDeliveryMode: Equatable, Sendable {
    /// Focused element is an editable non-secure text field and auto-paste is enabled:
    /// committed phrases stream directly into the field while live open words hover near the cursor.
    case streamingIntoField
    /// Focus is outside a text field (or Accessibility / auto-paste is off):
    /// displays a 3-line (~100 chars/line) glass card beside the cursor and copies the full text on finish.
    case cursorCardToClipboard
}

/// Pure policy helpers guarding text-field classification, terminal newline safety, and clipboard restoration.
public enum DictationTargetPolicy {
    private static let terminalBundleIDs: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp-stable",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
    ]

    private static let directTextRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField",
    ]

    public static func isTerminal(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return terminalBundleIDs.contains(bundleIdentifier.lowercased())
    }

    /// Evaluates whether an Accessibility element represents an editable text input surface.
    public static func isEditableTextElement(
        role: String?,
        subrole: String?,
        isSecure: Bool,
        isEnabled: Bool,
        isEditableFlag: Bool?,
        isValueSettable: Bool,
        isSelectedTextSettable: Bool,
        isSelectedRangeSettable: Bool,
        bundleIdentifier: String?
    ) -> Bool {
        guard !isSecure, isEnabled else { return false }
        if subrole == "AXSecureTextField" { return false }
        if let isEditableFlag, isEditableFlag {
            return true
        }
        if let role, directTextRoles.contains(role) {
            // Standard text fields/areas are editable unless explicitly read-only.
            if isValueSettable || isSelectedTextSettable || isSelectedRangeSettable {
                return true
            }
            // Terminal emulators frequently expose AXTextArea without settable AXValue.
            if isTerminal(bundleIdentifier: bundleIdentifier) {
                return true
            }
            return false
        }
        // Web/Electron contenteditable containers often report AXWebArea or AXGroup with settable selected text.
        if isSelectedTextSettable {
            return true
        }
        return false
    }

    /// Sanitizes text before typing/pasting into the target app (prevents accidental command execution in terminals).
    public static func insertionText(_ text: String, bundleIdentifier: String?) -> String {
        guard isTerminal(bundleIdentifier: bundleIdentifier) else { return text }
        return text.split { character in
            character.isWhitespace || character.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0)
            }
        }.joined(separator: " ")
    }

    /// Never overwrite clipboard content copied by the user while a paste event was in flight.
    public static func permitsClipboardRestore(insertedChangeCount: Int, currentChangeCount: Int) -> Bool {
        insertedChangeCount == currentChangeCount
    }
}

/// Computes strictly additive, duplicate-free text chunks for reliable live streaming into arbitrary macOS apps
/// without sending destructive synthetic Backspace (`⌫`) events.
public struct DictationStreamingDelta: Equatable, Sendable {
    public private(set) var emittedText: String = ""

    public init() {}

    public var hasEmittedAnyText: Bool { !emittedText.isEmpty }

    /// Consumes a live `committed` snapshot during ongoing speech and returns only the newly committed suffix.
    public mutating func consumeCommitted(_ committed: String) -> String {
        guard !committed.isEmpty else { return "" }
        if emittedText.isEmpty {
            emittedText = committed
            return committed
        }
        if committed.hasPrefix(emittedText) {
            let delta = String(committed.dropFirst(emittedText.count))
            if !delta.isEmpty {
                emittedText = committed
            }
            return delta
        }
        // Fallback if an upstream rewrite mutated earlier punctuation: emit only genuinely new trailing words.
        let suffix = Self.nonDuplicateWordSuffix(alreadyEmitted: emittedText, candidate: committed)
        if !suffix.isEmpty {
            emittedText.append(suffix)
        }
        return suffix
    }

    /// Consumes the final second-pass transcript on `session_finish` and returns the remaining unsent text
    /// without duplicating words already streamed into the field.
    public mutating func consumeFinal(_ finalText: String) -> String {
        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if emittedText.isEmpty {
            emittedText = trimmed
            return trimmed
        }
        if trimmed.hasPrefix(emittedText) {
            let delta = String(trimmed.dropFirst(emittedText.count))
            if !delta.isEmpty {
                emittedText = trimmed
            }
            return delta
        }
        let suffix = Self.nonDuplicateWordSuffix(alreadyEmitted: emittedText, candidate: trimmed)
        if !suffix.isEmpty {
            emittedText.append(suffix)
        }
        return suffix
    }

    /// If focus left the text field mid-dictation, returns any undelivered portion of `fullText`
    /// (or the full transcript if nothing was emitted yet) so the user never loses speech.
    public func remainingUndelivered(from fullText: String) -> String {
        let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if emittedText.isEmpty { return trimmed }
        if trimmed.hasPrefix(emittedText) {
            return String(trimmed.dropFirst(emittedText.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return Self.nonDuplicateWordSuffix(alreadyEmitted: emittedText, candidate: trimmed)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Computes any truly new words appended after the word sequence already present in `alreadyEmitted`,
    /// resilient to second-pass punctuation/capitalization refinements.
    private static func nonDuplicateWordSuffix(alreadyEmitted: String, candidate: String) -> String {
        let emittedTokens = wordTokens(alreadyEmitted)
        let candidateTokens = wordTokens(candidate)
        guard !candidateTokens.isEmpty else { return "" }
        guard !emittedTokens.isEmpty else { return candidate }

        // Find longest prefix of normalized words shared between emitted and candidate.
        var matchedCount = 0
        let limit = min(emittedTokens.count, candidateTokens.count)
        while matchedCount < limit && emittedTokens[matchedCount].normalized == candidateTokens[matchedCount].normalized {
            matchedCount += 1
        }

        // If the second pass altered a single word inside the already-emitted prefix,
        // align by matching the last 1–2 emitted words inside candidate to avoid duplicating prior sentences.
        if matchedCount < emittedTokens.count {
            let tailCount = min(2, emittedTokens.count)
            let emittedTail = emittedTokens.suffix(tailCount).map(\.normalized)
            if candidateTokens.count >= tailCount {
                for start in stride(from: candidateTokens.count - tailCount, through: 0, by: -1) {
                    let slice = candidateTokens[start..<(start + tailCount)].map(\.normalized)
                    if slice == emittedTail {
                        matchedCount = start + tailCount
                        break
                    }
                }
            }
        }

        guard matchedCount < candidateTokens.count else { return "" }
        let startIndex = candidateTokens[matchedCount].range.lowerBound
        let rawTail = String(candidate[startIndex...])
        let needsLeadingSpace = !alreadyEmitted.isEmpty
            && !alreadyEmitted.hasSuffix(" ")
            && !alreadyEmitted.hasSuffix("\n")
            && !rawTail.hasPrefix(" ")
            && !rawTail.hasPrefix("\n")
        return needsLeadingSpace ? (" " + rawTail) : rawTail
    }

    private struct WordToken {
        let normalized: String
        let range: Range<String.Index>
    }

    private static func wordTokens(_ text: String) -> [WordToken] {
        var result: [WordToken] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            while idx < text.endIndex, text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            guard idx < text.endIndex else { break }
            var end = idx
            while end < text.endIndex, !text[end].isWhitespace {
                end = text.index(after: end)
            }
            let slice = String(text[idx..<end])
            let normalized = slice.unicodeScalars
                .filter { CharacterSet.alphanumerics.contains($0) }
                .map { Character($0) }
            let key = String(normalized).lowercased()
            result.append(WordToken(normalized: key.isEmpty ? slice.lowercased() : key, range: idx..<end))
            idx = end
        }
        return result
    }
}

/// Keeps the cursor-adjacent dictation card neatly beside the pointer, flipping above/left near screen edges
/// and ignoring tiny hand jitter via a configurable dead-zone.
public enum DictationHUDPlacement {
    public static func targetOrigin(
        anchor: CGPoint,
        panelSize: CGSize,
        visibleFrame: CGRect,
        verticalClearance: CGFloat = 34,
        screenMargin: CGFloat = 14
    ) -> CGPoint {
        let safeMinX = visibleFrame.minX + screenMargin
        let safeMaxX = max(safeMinX, visibleFrame.maxX - panelSize.width - screenMargin)
        let safeMinY = visibleFrame.minY + screenMargin
        let safeMaxY = max(safeMinY, visibleFrame.maxY - panelSize.height - screenMargin)

        // Slightly favor right-of-pointer alignment while centering cleanly on wide cards.
        let idealX = anchor.x - panelSize.width * 0.24
        let clampedX = min(safeMaxX, max(safeMinX, idealX))

        // Prefer placing cleanly below the pointer; flip above if near the bottom edge / Dock.
        let belowY = anchor.y - verticalClearance - panelSize.height
        let aboveY = anchor.y + verticalClearance
        let chosenY: CGFloat
        if belowY >= safeMinY {
            chosenY = belowY
        } else if aboveY <= safeMaxY {
            chosenY = aboveY
        } else {
            chosenY = min(safeMaxY, max(safeMinY, belowY))
        }

        return CGPoint(x: round(clampedX), y: round(chosenY))
    }

    /// Applies a spatial dead-zone around `currentAnchor` so subtle pointer micro-tremors never jitter the HUD.
    public static func stabilizedAnchor(
        pointer: CGPoint,
        currentAnchor: CGPoint?,
        deadZone: CGFloat = 16
    ) -> CGPoint {
        guard let currentAnchor else { return pointer }
        let dx = pointer.x - currentAnchor.x
        let dy = pointer.y - currentAnchor.y
        let dist = hypot(dx, dy)
        guard dist > deadZone else { return currentAnchor }
        // Advance only the excess beyond the dead-zone for silky, stick-free tracking.
        let ratio = (dist - deadZone) / dist
        return CGPoint(x: currentAnchor.x + dx * ratio, y: currentAnchor.y + dy * ratio)
    }

    /// Trims very long transcripts to a bounded trailing window (~360 chars, covering 3 × ~100-char lines with headroom)
    /// without slicing mid-word so live cursor cards stay instant even during 10-minute dictations.
    public static func trailingWindow(_ text: String, maxCharacters: Int = 380) -> String {
        guard text.count > maxCharacters else { return text }
        let cut = text.index(text.endIndex, offsetBy: -maxCharacters)
        var start = cut
        // Advance to the next whitespace boundary so the first visible line never starts mid-word.
        if let space = text[cut...].firstIndex(where: { $0.isWhitespace }) {
            let afterSpace = text.index(after: space)
            if afterSpace < text.endIndex {
                start = afterSpace
            }
        }
        return "…" + String(text[start...])
    }
}
