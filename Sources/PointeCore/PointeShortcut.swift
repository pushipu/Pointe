import Foundation

/// Platform-independent modifier flags used by both modifier-only chords and conventional key combos.
public struct PointeModifierFlags: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let control  = PointeModifierFlags(rawValue: 1 << 0)
    public static let option   = PointeModifierFlags(rawValue: 1 << 1)
    public static let command  = PointeModifierFlags(rawValue: 1 << 2)
    public static let shift    = PointeModifierFlags(rawValue: 1 << 3)
    public static let function = PointeModifierFlags(rawValue: 1 << 4)

    public var isEmptyChord: Bool { isEmpty }

    /// Standard modifiers usable with Carbon `RegisterEventHotKey` (excludes `Fn`).
    public var carbonCompatible: PointeModifierFlags {
        subtracting(.function)
    }

    public var symbols: [String] {
        var parts: [String] = []
        if contains(.function) { parts.append("Fn") }
        if contains(.control)  { parts.append("⌃") }
        if contains(.option)   { parts.append("⌥") }
        if contains(.command)  { parts.append("⌘") }
        if contains(.shift)    { parts.append("⇧") }
        return parts
    }

    public var displayString: String {
        symbols.joined(separator: " ")
    }
}

/// Modifier-only shortcut (hold `⌃ ⌥` or double-tap `⌃ ⌥ ×2`).
public struct PointeModifierShortcut: Equatable, Hashable, Sendable {
    public let modifiers: PointeModifierFlags
    public let doubleTap: Bool

    public init(modifiers: PointeModifierFlags, doubleTap: Bool = false) {
        self.modifiers = modifiers
        self.doubleTap = doubleTap
    }

    public init?(parsing raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isDouble = trimmed.contains("×2") || trimmed.lowercased().contains("x2")
        let cleaned = trimmed
            .replacingOccurrences(of: "×2", with: "")
            .replacingOccurrences(of: "x2", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "+", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var flags: PointeModifierFlags = []
        var sawUnknown = false

        let tokens = cleaned.split(whereSeparator: { $0.isWhitespace })
        if tokens.isEmpty { return nil }

        for token in tokens {
            let lower = token.lowercased()
            switch lower {
            case "fn", "function", "🌐":
                flags.insert(.function)
            case "⌃", "ctrl", "control":
                flags.insert(.control)
            case "⌥", "opt", "option", "alt":
                flags.insert(.option)
            case "⌘", "cmd", "command":
                flags.insert(.command)
            case "⇧", "shift":
                flags.insert(.shift)
            default:
                // Also support unspaced modifier symbols like "⌃⌥".
                var matchedAllChars = true
                for ch in token {
                    switch ch {
                    case "⌃": flags.insert(.control)
                    case "⌥": flags.insert(.option)
                    case "⌘": flags.insert(.command)
                    case "⇧": flags.insert(.shift)
                    default: matchedAllChars = false
                    }
                }
                if !matchedAllChars { sawUnknown = true }
            }
        }

        guard !sawUnknown, !flags.isEmpty else { return nil }
        self.modifiers = flags
        self.doubleTap = isDouble
    }

    public var displayString: String {
        doubleTap ? "\(modifiers.displayString) ×2" : modifiers.displayString
    }
}

/// Conventional global hotkey registered via Carbon `RegisterEventHotKey` (works without Accessibility).
public struct PointeKeyCombo: Equatable, Hashable, Sendable {
    public let keyCode: UInt32
    public let modifiers: PointeModifierFlags

    public init(keyCode: UInt32, modifiers: PointeModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.carbonCompatible
    }

    /// True if this combination can safely be registered as a global system hotkey.
    public var isValidGlobalHotKey: Bool {
        if Self.isFunctionKey(keyCode) {
            return true
        }
        return !modifiers.intersection([.command, .control, .option]).isEmpty
    }

    public var keyLabel: String {
        Self.label(for: keyCode)
    }

    public var displayString: String {
        let mods = modifiers.symbols
        return (mods + [keyLabel]).joined(separator: " ")
    }

    /// Lossless storage token, e.g. `combo:0x02:cmd+shift` for `⌘ ⇧ D`.
    public var storageString: String {
        var modParts: [String] = []
        if modifiers.contains(.control) { modParts.append("ctrl") }
        if modifiers.contains(.option)  { modParts.append("opt") }
        if modifiers.contains(.command) { modParts.append("cmd") }
        if modifiers.contains(.shift)   { modParts.append("shift") }
        return "combo:\(keyCode):\(modParts.joined(separator: "+"))"
    }

    public init?(storageString raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("combo:") else { return nil }
        let parts = trimmed.dropFirst("combo:".count).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let code = UInt32(parts[0]) else { return nil }
        var flags: PointeModifierFlags = []
        for token in parts[1].split(separator: "+") {
            switch token.lowercased() {
            case "ctrl":  flags.insert(.control)
            case "opt":   flags.insert(.option)
            case "cmd":   flags.insert(.command)
            case "shift": flags.insert(.shift)
            default: return nil
            }
        }
        let combo = PointeKeyCombo(keyCode: code, modifiers: flags)
        guard combo.isValidGlobalHotKey else { return nil }
        self = combo
    }

    public static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        switch keyCode {
        case 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111:
            return true
        default:
            return false
        }
    }

    /// ANSI virtual key code to readable macOS keycap label.
    public static func label(for keyCode: UInt32) -> String {
        switch keyCode {
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 24: return "="
        case 25: return "9"
        case 26: return "7"
        case 27: return "-"
        case 28: return "8"
        case 29: return "0"
        case 30: return "]"
        case 31: return "O"
        case 32: return "U"
        case 33: return "["
        case 34: return "I"
        case 35: return "P"
        case 36: return "↩"
        case 37: return "L"
        case 38: return "J"
        case 39: return "'"
        case 40: return "K"
        case 41: return ";"
        case 42: return "\\"
        case 43: return ","
        case 44: return "/"
        case 45: return "N"
        case 46: return "M"
        case 47: return "."
        case 48: return "⇥"
        case 49: return "Space"
        case 50: return "`"
        case 51: return "⌫"
        case 53: return "Esc"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 99: return "F3"
        case 100: return "F8"
        case 101: return "F9"
        case 103: return "F11"
        case 109: return "F10"
        case 111: return "F12"
        case 118: return "F4"
        case 120: return "F2"
        case 122: return "F1"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default: return "#\(keyCode)"
        }
    }
}

/// Unified configurable shortcut for Pointe dictation actions.
public enum PointeShortcut: Equatable, Hashable, Sendable {
    case modifier(PointeModifierShortcut)
    case keyCombo(PointeKeyCombo)
    case disabled

    public static let defaultHoldToDictate = PointeShortcut.modifier(
        PointeModifierShortcut(modifiers: [.control, .option], doubleTap: false)
    )

    public static let defaultHandsFree = PointeShortcut.modifier(
        PointeModifierShortcut(modifiers: [.control, .option], doubleTap: true)
    )

    public var isDisabled: Bool {
        if case .disabled = self { return true }
        return false
    }

    public var requiresModifierMonitoring: Bool {
        if case .modifier = self { return true }
        return false
    }

    public var usesCarbonHotKey: Bool {
        if case .keyCombo = self { return true }
        return false
    }

    public var displayString: String {
        switch self {
        case .modifier(let mod): return mod.displayString
        case .keyCombo(let combo): return combo.displayString
        case .disabled: return "—"
        }
    }

    public var storageValue: String {
        switch self {
        case .modifier(let mod): return mod.displayString
        case .keyCombo(let combo): return combo.storageString
        case .disabled: return ""
        }
    }

    public init(storageValue raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            self = .disabled
        } else if let combo = PointeKeyCombo(storageString: trimmed) {
            self = .keyCombo(combo)
        } else if let mod = PointeModifierShortcut(parsing: trimmed) {
            self = .modifier(mod)
        } else {
            self = .disabled
        }
    }
}

/// Pure, time-injected state machine for detecting hold vs double-tap modifier chords
/// without firing false positives when typing ordinary shortcuts like `⌃⌥A`.
public struct PointeModifierGestureDetector: Sendable {
    public struct Action: Equatable, Sendable {
        public let id: String
        public let shortcut: PointeModifierShortcut

        public init(id: String, shortcut: PointeModifierShortcut) {
            self.id = id
            self.shortcut = shortcut
        }
    }

    public enum Event: Equatable, Sendable {
        case holdBegan(String)
        case holdEnded(String)
        case doubleTapTriggered(String)
    }

    private let actions: [Action]
    private let holdThreshold: TimeInterval
    private let doubleTapWindow: TimeInterval

    private var candidateChord: PointeModifierFlags?
    private var candidateDownAt: TimeInterval = 0
    private var isChordCurrentlyHeld = false
    private var activeHoldID: String?
    private var cancelledByKey = false
    private var lastTapChord: PointeModifierFlags?
    private var lastTapUpAt: TimeInterval = -.infinity

    public init(
        actions: [Action],
        holdThreshold: TimeInterval = 0.24,
        doubleTapWindow: TimeInterval = 0.42
    ) {
        self.actions = actions
        self.holdThreshold = holdThreshold
        self.doubleTapWindow = doubleTapWindow
    }

    public var pendingHoldDeadline: TimeInterval? {
        guard activeHoldID == nil, !cancelledByKey, isChordCurrentlyHeld, let chord = candidateChord,
              holdAction(for: chord) != nil else {
            return nil
        }
        return candidateDownAt + holdThreshold
    }

    public mutating func handleFlagsChanged(_ flags: PointeModifierFlags, at now: TimeInterval) -> [Event] {
        var events: [Event] = []

        if let activeID = activeHoldID {
            let expected = actions.first { $0.id == activeID }?.shortcut.modifiers
            if let expected, !flags.isSuperset(of: expected) {
                activeHoldID = nil
                candidateChord = nil
                isChordCurrentlyHeld = false
                cancelledByKey = false
                events.append(.holdEnded(activeID))
            }
            return events
        }

        if flags.isEmpty {
            defer {
                candidateChord = nil
                isChordCurrentlyHeld = false
                cancelledByKey = false
            }
            guard !cancelledByKey, let chord = candidateChord else { return events }
            let elapsed = now - candidateDownAt
            if elapsed < holdThreshold {
                if let doubleAction = doubleTapAction(for: chord) {
                    if lastTapChord == chord, (now - lastTapUpAt) <= doubleTapWindow {
                        lastTapChord = nil
                        lastTapUpAt = -.infinity
                        events.append(.doubleTapTriggered(doubleAction.id))
                    } else {
                        lastTapChord = chord
                        lastTapUpAt = now
                    }
                }
            }
            return events
        }

        if let matching = matchingChord(for: flags) {
            if candidateChord != matching || !isChordCurrentlyHeld {
                candidateChord = matching
                candidateDownAt = now
                isChordCurrentlyHeld = true
                cancelledByKey = false
            }
        } else if let candidate = candidateChord {
            if !flags.isSubset(of: candidate) {
                // Extra unexpected modifier pressed -> invalidate this chord.
                candidateChord = nil
                isChordCurrentlyHeld = false
                cancelledByKey = true
            } else {
                // Partial staggered release (e.g. ⌥ lifted before ⌃): stop any pending hold
                // while keeping candidateChord briefly so a double-tap release can still complete.
                isChordCurrentlyHeld = false
            }
        }

        return events
    }

    public mutating func handleOtherKeyDown() {
        cancelledByKey = true
        candidateChord = nil
        isChordCurrentlyHeld = false
        lastTapChord = nil
        lastTapUpAt = -.infinity
    }

    public mutating func tick(at now: TimeInterval) -> [Event] {
        guard activeHoldID == nil, !cancelledByKey, isChordCurrentlyHeld, let chord = candidateChord,
              let action = holdAction(for: chord),
              (now - candidateDownAt) >= holdThreshold else {
            return []
        }
        activeHoldID = action.id
        lastTapChord = nil
        lastTapUpAt = -.infinity
        return [.holdBegan(action.id)]
    }

    public mutating func reset() -> [Event] {
        var events: [Event] = []
        if let active = activeHoldID {
            events.append(.holdEnded(active))
        }
        activeHoldID = nil
        candidateChord = nil
        isChordCurrentlyHeld = false
        cancelledByKey = false
        lastTapChord = nil
        lastTapUpAt = -.infinity
        return events
    }

    private func matchingChord(for flags: PointeModifierFlags) -> PointeModifierFlags? {
        for action in actions where action.shortcut.modifiers == flags {
            return flags
        }
        return nil
    }

    private func holdAction(for chord: PointeModifierFlags) -> Action? {
        actions.first { !$0.shortcut.doubleTap && $0.shortcut.modifiers == chord }
    }

    private func doubleTapAction(for chord: PointeModifierFlags) -> Action? {
        actions.first { $0.shortcut.doubleTap && $0.shortcut.modifiers == chord }
    }
}

/// Generation-stamped lifecycle state machine preventing races between rapid shortcut events,
/// async microphone permission dialogs, and streaming local transcription finish/cancel paths.
public struct DictationLifecycleState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case awaitingPermission
        case recording
        case finishing
    }

    public private(set) var phase: Phase = .idle
    public private(set) var generation: UInt64 = 0
    public private(set) var isHandsFree: Bool = false

    public init() {}

    public var isActive: Bool { phase != .idle }

    public mutating func begin(handsFree: Bool) -> UInt64? {
        guard phase == .idle else { return nil }
        generation &+= 1
        phase = .awaitingPermission
        isHandsFree = handsFree
        return generation
    }

    public mutating func permissionResolved(generation gen: UInt64, granted: Bool) -> Bool {
        guard phase == .awaitingPermission, generation == gen else { return false }
        if granted {
            phase = .recording
            return true
        }
        phase = .idle
        isHandsFree = false
        return false
    }

    public mutating func release() -> Bool {
        switch phase {
        case .recording:
            phase = .finishing
            return true
        case .awaitingPermission:
            phase = .idle
            isHandsFree = false
            return false
        case .idle, .finishing:
            return false
        }
    }

    public mutating func finish(generation gen: UInt64) -> Bool {
        guard phase == .finishing, generation == gen else { return false }
        phase = .idle
        isHandsFree = false
        return true
    }

    public mutating func cancel() {
        generation &+= 1
        phase = .idle
        isHandsFree = false
    }
}
