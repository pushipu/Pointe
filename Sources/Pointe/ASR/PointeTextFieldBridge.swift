import AppKit
import ApplicationServices
import Carbon
import Foundation
import PointeCore

/// Snapshot of the frontmost target application and focused Accessibility element captured when dictation starts.
struct PointeDictationTarget {
    let pid: pid_t
    let bundleIdentifier: String?
    let element: AXUIElement?
    let isEditableTextField: Bool
    let isSecure: Bool

    @MainActor
    static func capture(autoPasteEnabled: Bool) -> PointeDictationTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        let bundleID = app.bundleIdentifier

        guard autoPasteEnabled, AXIsProcessTrusted() else {
            return PointeDictationTarget(
                pid: pid,
                bundleIdentifier: bundleID,
                element: nil,
                isEditableTextField: false,
                isSecure: false
            )
        }

        guard let focused = focusedElement(pid: pid) else {
            return PointeDictationTarget(
                pid: pid,
                bundleIdentifier: bundleID,
                element: nil,
                isEditableTextField: false,
                isSecure: false
            )
        }

        let inspection = inspect(element: focused, bundleIdentifier: bundleID)
        return PointeDictationTarget(
            pid: pid,
            bundleIdentifier: bundleID,
            element: focused,
            isEditableTextField: inspection.isEditable,
            isSecure: inspection.isSecure
        )
    }

    @MainActor
    func isStillEditableTarget() -> Bool {
        guard isEditableTextField, !isSecure, AXIsProcessTrusted() else { return false }
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier == pid else { return false }
        guard let currentFocused = Self.focusedElement(pid: pid) else { return false }

        let inspection = Self.inspect(element: currentFocused, bundleIdentifier: bundleIdentifier)
        guard inspection.isEditable, !inspection.isSecure else { return false }

        if let original = element, CFEqual(original, currentFocused) {
            return true
        }
        // Web/Electron editors (Slack, Notion, Chrome, VS Code) can replace the focused AX node while typing.
        let role = Self.stringAttribute(currentFocused, kAXRoleAttribute)
        return role == "AXWebArea" || role == "AXTextArea" || role == "AXTextField" || role == "AXGroup"
    }

    // MARK: - Accessibility Introspection

    private struct ElementInspection {
        let isEditable: Bool
        let isSecure: Bool
    }

    private static func inspect(element: AXUIElement, bundleIdentifier: String?) -> ElementInspection {
        let role = stringAttribute(element, kAXRoleAttribute)
        let subrole = stringAttribute(element, kAXSubroleAttribute)
        let isSecure = (subrole == kAXSecureTextFieldSubrole) || (role == "AXSecureTextField")
        let isEnabled = boolAttribute(element, kAXEnabledAttribute) ?? true
        let isEditableFlag = boolAttribute(element, "AXEditable")
        let valueSettable = isAttributeSettable(element, kAXValueAttribute)
        let selectedTextSettable = isAttributeSettable(element, kAXSelectedTextAttribute)
        let selectedRangeSettable = isAttributeSettable(element, kAXSelectedTextRangeAttribute)

        let editable = DictationTargetPolicy.isEditableTextElement(
            role: role,
            subrole: subrole,
            isSecure: isSecure,
            isEnabled: isEnabled,
            isEditableFlag: isEditableFlag,
            isValueSettable: valueSettable,
            isSelectedTextSettable: selectedTextSettable,
            isSelectedRangeSettable: selectedRangeSettable,
            bundleIdentifier: bundleIdentifier
        )
        return ElementInspection(isEditable: editable, isSecure: isSecure)
    }

    private static func focusedElement(pid: pid_t) -> AXUIElement? {
        var value: CFTypeRef?
        let appElement = AXUIElementCreateApplication(pid)
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return (value as! AXUIElement)
        }
        let systemWide = AXUIElementCreateSystemWide()
        if AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return (value as! AXUIElement)
        }
        return nil
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func boolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private static func isAttributeSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }
}

/// Inserts live dictation chunks reliably into any focused macOS text field:
/// - Single-line chunks (<= 240 UTF-16 units) type via `CGEventKeyboardSetUnicodeString` without touching the clipboard.
/// - Multi-line paragraph chunks (containing `\n`) or large final blocks paste via `⌘V` with safe clipboard restoration
///   so chat apps (Telegram/Slack) never accidentally send on Return.
@MainActor
final class PointeLiveTextInserter {
    private var pendingClipboardRestore: DispatchWorkItem?

    func insertChunk(_ rawText: String, into target: PointeDictationTarget) -> Bool {
        guard !PointeEnvironment.isIsolatedRun else { return false }
        guard target.isStillEditableTarget() else { return false }

        let sanitized = DictationTargetPolicy.insertionText(rawText, bundleIdentifier: target.bundleIdentifier)
        guard !sanitized.isEmpty else { return true }

        let utf16Count = sanitized.utf16.count
        let hasNewlines = sanitized.contains("\n") || sanitized.contains("\r")

        if !hasNewlines && utf16Count <= 240 {
            if typeUnicode(sanitized, toPID: target.pid) {
                return true
            }
        }
        return pastePreservingClipboard(sanitized, to: target)
    }

    private func typeUnicode(_ text: String, toPID pid: pid_t) -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        let utf16 = Array(text.utf16)
        guard !utf16.isEmpty else { return true }

        // macOS CGEventKeyboardSetUnicodeString safely accepts up to 20 UTF-16 units per event; chunk at 16.
        let chunkLimit = 16
        var offset = 0
        while offset < utf16.count {
            let end = min(utf16.count, offset + chunkLimit)
            var slice = Array(utf16[offset..<end])
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                return false
            }
            slice.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
            }
            down.postToPid(pid)
            up.postToPid(pid)
            offset = end
        }
        return true
    }

    private func pastePreservingClipboard(_ text: String, to target: PointeDictationTarget) -> Bool {
        guard target.isStillEditableTarget(),
              let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return false
        }

        let pb = NSPasteboard.general
        let savedItems = snapshotPasteboard(pb)

        pb.clearContents()
        guard pb.setString(text, forType: .string) else { return false }
        let insertedChangeCount = pb.changeCount

        guard target.isStillEditableTarget() else {
            restorePasteboard(pb, items: savedItems, expectedChangeCount: insertedChangeCount)
            return false
        }

        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(target.pid)
        up.postToPid(target.pid)

        pendingClipboardRestore?.cancel()
        if !savedItems.isEmpty {
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    self?.restorePasteboard(NSPasteboard.general, items: savedItems, expectedChangeCount: insertedChangeCount)
                }
            }
            pendingClipboardRestore = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
        }
        return true
    }

    private func snapshotPasteboard(_ pb: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = pb.pasteboardItems, !items.isEmpty else { return [] }
        var result: [[NSPasteboard.PasteboardType: Data]] = []
        for item in items {
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type), data.count <= 4 * 1024 * 1024 {
                    dict[type] = data
                }
            }
            if !dict.isEmpty { result.append(dict) }
        }
        return result
    }

    private func restorePasteboard(
        _ pb: NSPasteboard,
        items: [[NSPasteboard.PasteboardType: Data]],
        expectedChangeCount: Int
    ) {
        guard !items.isEmpty,
              DictationTargetPolicy.permitsClipboardRestore(
                insertedChangeCount: expectedChangeCount,
                currentChangeCount: pb.changeCount
              ) else { return }
        pb.clearContents()
        let restored: [NSPasteboardItem] = items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        pb.writeObjects(restored)
    }
}
