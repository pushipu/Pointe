import Foundation

/// Live or final transcript snapshot produced during streaming local dictation.
public struct DictationTranscriptSnapshot: Equatable, Sendable {
    public let text: String
    public let committed: String
    public let open: String
    public let openJoinsPrevious: Bool
    public let detectedLanguage: String?
    public let isFinal: Bool

    public init(
        text: String,
        committed: String = "",
        open: String = "",
        openJoinsPrevious: Bool = false,
        detectedLanguage: String? = nil,
        isFinal: Bool
    ) {
        self.text = text
        self.committed = committed
        self.open = open
        self.openJoinsPrevious = openJoinsPrevious
        self.detectedLanguage = detectedLanguage
        self.isFinal = isFinal
    }
}

/// Errors emitted by the local `tinyasr` dictation pipeline.
public enum DictationTranscriptionError: Error, Equatable, Sendable {
    case unavailable
    case invalidAudio
    case cancelled
    case failed
}

/// Reduces incremental JSON event arrays from `tinyasr_session_push` and `tinyasr_session_finish`
/// (`[{"type":"commit"|"replace"|"partial"|"language"|"eou", ...}]`) into a stable `DictationTranscriptSnapshot`.
public struct TinyASRTranscriptReducer: Equatable, Sendable {
    public enum DecodeError: Error, Equatable, Sendable {
        case invalidJSON
    }

    private struct Word: Equatable, Sendable {
        let text: String
        let join: Bool
    }

    private var committedWords: [Word] = []
    private var openWords: [Word] = []
    private var tailWords: [Word] = []

    public private(set) var detectedLanguage: String?
    public private(set) var lastEOUProbability: Double?

    public init() {}

    public mutating func consume(jsonData: Data) throws {
        guard let raw = try? JSONSerialization.jsonObject(with: jsonData),
              let events = raw as? [[String: Any]] else {
            throw DecodeError.invalidJSON
        }

        for event in events {
            guard let type = event["type"] as? String else { continue }
            switch type {
            case "commit":
                committedWords.append(contentsOf: Self.parseWords(event["words"]))
                openWords.removeAll(keepingCapacity: true)
                tailWords.removeAll(keepingCapacity: true)
            case "replace":
                committedWords = Self.parseWords(event["words"])
                openWords.removeAll(keepingCapacity: true)
                tailWords.removeAll(keepingCapacity: true)
            case "partial":
                openWords = Self.parseWords(event["open"])
                tailWords = Self.parseWords(event["tail"])
            case "language":
                if let lang = event["lang"] as? String, !lang.isEmpty {
                    detectedLanguage = lang
                }
            case "eou":
                if !(event["p"] is Bool), let probability = (event["p"] as? NSNumber)?.doubleValue {
                    lastEOUProbability = probability
                }
            default:
                break
            }
        }
    }

    public func snapshot(isFinal: Bool = false) -> DictationTranscriptSnapshot {
        let activeOpen = isFinal ? [] : (openWords + tailWords)
        let committedText = Self.render(words: committedWords)
        let openText = Self.render(words: activeOpen)
        let fullText = Self.render(words: committedWords + activeOpen)
        let joinsPrevious: Bool
        if let firstOpen = activeOpen.first {
            joinsPrevious = firstOpen.join || firstOpen.text == "\n" || firstOpen.text == "\n\n" || committedText.hasSuffix("\n")
        } else {
            joinsPrevious = true
        }
        return DictationTranscriptSnapshot(
            text: fullText,
            committed: committedText,
            open: openText,
            openJoinsPrevious: joinsPrevious,
            detectedLanguage: detectedLanguage,
            isFinal: isFinal
        )
    }

    public var text: String {
        snapshot(isFinal: false).text
    }

    private static func render(words: [Word]) -> String {
        var out = ""
        for word in words {
            if word.text == "\n" || word.text == "\n\n" {
                out.append(word.text)
            } else {
                if !out.isEmpty && !word.join && !out.hasSuffix("\n") {
                    out.append(" ")
                }
                out.append(word.text)
            }
        }
        return out
    }

    private static func parseWords(_ value: Any?) -> [Word] {
        guard let items = value as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let text = item["text"] as? String, !text.isEmpty else { return nil }
            let join = item["join"] as? Bool ?? false
            return Word(text: text, join: join)
        }
    }
}
