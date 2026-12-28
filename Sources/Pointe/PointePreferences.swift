import Combine
import Foundation
import PointeCore

enum PointeAppearanceChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case dark
    case light

    var id: String { rawValue }
}

/// Persistent preferences backed by `UserDefaults` (or `PointeMemoryDefaults` during isolated checks).
final class PointePreferences: ObservableObject {
    static let shared = PointePreferences(defaults: PointeEnvironment.defaults)
    static let changedNotification = Notification.Name("io.pointe.mac.preferencesChanged")

    private enum Key {
        static let osCursorPackID = "pointe.pref.osCursorPackID"
        static let cursorSize = "pointe.pref.cursorSize"
        static let isCursorEnabled = "pointe.pref.isCursorEnabled"
        static let effectsEnabled = "pointe.pref.effectsEnabled"
        static let trailEnabled = "pointe.pref.trailEnabled"
        static let trailIntensity = "pointe.pref.trailIntensity"
        static let flashesAndSparksEnabled = "pointe.pref.flashesAndSparksEnabled"
        static let shakeLocatorEnabled = "pointe.pref.shakeLocatorEnabled"
        static let gesturesEnabled = "pointe.pref.gesturesEnabled"
        static let windowDragTrailEnabled = "pointe.pref.windowDragTrailEnabled"
        static let showInScreenRecordings = "pointe.pref.showInScreenRecordings"
        static let favoritePackIDs = "pointe.pref.favoritePackIDs"
        static let languageChoice = "pointe.pref.languageChoice"
        static let appearanceChoice = "pointe.pref.appearanceChoice"
        static let showInDockWhenOpen = "pointe.pref.showInDockWhenOpen"
        static let winterSnowEnabled = "pointe.pref.winterSnowEnabled"
        static let dictationEnabled = "pointe.pref.dictationEnabled"
        static let dictationHoldShortcut = "pointe.pref.dictationHoldShortcut"
        static let dictationHandsFreeShortcut = "pointe.pref.dictationHandsFreeShortcut"
        static let dictationModelPackID = "pointe.pref.dictationModelPackID"
        static let dictationSelectedLanguages = "pointe.pref.dictationSelectedLanguages"
        static let dictationAutoPaste = "pointe.pref.dictationAutoPaste"
        static let dictationMicrophoneUID = "pointe.pref.dictationMicrophoneUID"
        static let dictationHUDStyle = "pointe.pref.dictationHUDStyle"
        static let hasCompletedOnboarding = "pointe.pref.hasCompletedOnboarding"
    }

    private let defaults: UserDefaults
    private var _osCursorPackID: String
    private var _cursorSize: CursorSizeTier
    private var _isCursorEnabled: Bool
    private var _effectsEnabled: Bool
    private var _trailEnabled: Bool
    private var _trailIntensity: Double
    private var _flashesAndSparksEnabled: Bool
    private var _shakeLocatorEnabled: Bool
    private var _gesturesEnabled: Bool
    private var _windowDragTrailEnabled: Bool
    private var _showInScreenRecordings: Bool
    private var _favoritePackIDs: [String]
    private var _languageChoice: AppLanguageChoice
    private var _appearanceChoice: PointeAppearanceChoice
    private var _showInDockWhenOpen: Bool
    private var _winterSnowEnabled: Bool
    private var _dictationEnabled: Bool
    private var _dictationHoldShortcut: String
    private var _dictationHandsFreeShortcut: String
    private var _dictationModelPackID: String
    private var _dictationSelectedLanguages: [String]
    private var _dictationAutoPaste: Bool
    private var _dictationMicrophoneUID: String
    private var _dictationHUDStyle: DictationHUDStyle
    private var _hasCompletedOnboarding: Bool

    init(defaults: UserDefaults = PointeEnvironment.defaults) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.osCursorPackID: "builtin.frost_crystal",
            Key.cursorSize: CursorSizeTier.standard.rawValue,
            Key.isCursorEnabled: true,
            Key.effectsEnabled: true,
            Key.trailEnabled: true,
            Key.trailIntensity: 0.90,
            Key.flashesAndSparksEnabled: true,
            Key.shakeLocatorEnabled: true,
            Key.gesturesEnabled: true,
            Key.windowDragTrailEnabled: true,
            Key.showInScreenRecordings: true,
            Key.favoritePackIDs: [
                "builtin.frost_crystal",
                "builtin.winter_pine",
                "builtin.aurora_prism",
                "builtin.midnight_sparkler",
            ],
            Key.languageChoice: AppLanguageChoice.system.rawValue,
            Key.appearanceChoice: PointeAppearanceChoice.system.rawValue,
            Key.showInDockWhenOpen: true,
            Key.winterSnowEnabled: true,
            Key.dictationEnabled: true,
            Key.dictationHoldShortcut: PointeShortcut.defaultHoldToDictate.storageValue,
            Key.dictationHandsFreeShortcut: PointeShortcut.defaultHandsFree.storageValue,
            Key.dictationModelPackID: "",
            Key.dictationSelectedLanguages: [String](),
            Key.dictationAutoPaste: true,
            Key.dictationMicrophoneUID: "",
            Key.dictationHUDStyle: DictationHUDStyle.pocketRecorder.rawValue,
            Key.hasCompletedOnboarding: false,
        ])
        _osCursorPackID = defaults.string(forKey: Key.osCursorPackID) ?? ""
        _cursorSize = defaults.string(forKey: Key.cursorSize).flatMap(CursorSizeTier.init(rawValue:)) ?? .standard
        _isCursorEnabled = defaults.bool(forKey: Key.isCursorEnabled)
        _effectsEnabled = defaults.bool(forKey: Key.effectsEnabled)
        _trailEnabled = defaults.bool(forKey: Key.trailEnabled)
        let rawIntensity = defaults.double(forKey: Key.trailIntensity)
        _trailIntensity = (rawIntensity.isFinite && rawIntensity > 0) ? min(1.25, max(0.25, rawIntensity)) : 0.90
        _flashesAndSparksEnabled = defaults.bool(forKey: Key.flashesAndSparksEnabled)
        _shakeLocatorEnabled = defaults.bool(forKey: Key.shakeLocatorEnabled)
        _gesturesEnabled = defaults.bool(forKey: Key.gesturesEnabled)
        _windowDragTrailEnabled = defaults.bool(forKey: Key.windowDragTrailEnabled)
        _showInScreenRecordings = defaults.bool(forKey: Key.showInScreenRecordings)
        _favoritePackIDs = defaults.stringArray(forKey: Key.favoritePackIDs) ?? []
        _languageChoice = defaults.string(forKey: Key.languageChoice).flatMap(AppLanguageChoice.init(rawValue:)) ?? .system
        _appearanceChoice = defaults.string(forKey: Key.appearanceChoice).flatMap(PointeAppearanceChoice.init(rawValue:)) ?? .system
        _showInDockWhenOpen = defaults.bool(forKey: Key.showInDockWhenOpen)
        _winterSnowEnabled = defaults.bool(forKey: Key.winterSnowEnabled)
        _dictationEnabled = defaults.bool(forKey: Key.dictationEnabled)
        _dictationHoldShortcut = defaults.string(forKey: Key.dictationHoldShortcut) ?? PointeShortcut.defaultHoldToDictate.storageValue
        _dictationHandsFreeShortcut = defaults.string(forKey: Key.dictationHandsFreeShortcut) ?? PointeShortcut.defaultHandsFree.storageValue
        _dictationModelPackID = defaults.string(forKey: Key.dictationModelPackID) ?? ""
        _dictationSelectedLanguages = defaults.stringArray(forKey: Key.dictationSelectedLanguages) ?? []
        _dictationAutoPaste = defaults.bool(forKey: Key.dictationAutoPaste)
        _dictationMicrophoneUID = defaults.string(forKey: Key.dictationMicrophoneUID) ?? ""
        _dictationHUDStyle = defaults.string(forKey: Key.dictationHUDStyle)
            .flatMap(DictationHUDStyle.init(rawValue:)) ?? .pocketRecorder
        _hasCompletedOnboarding = defaults.bool(forKey: Key.hasCompletedOnboarding)
    }

    var osCursorPackID: String {
        get { _osCursorPackID }
        set { update(Key.osCursorPackID, value: newValue, keyPath: \._osCursorPackID) }
    }

    var cursorSize: CursorSizeTier {
        get { _cursorSize }
        set {
            guard _cursorSize != newValue else { return }
            _cursorSize = newValue
            defaults.set(newValue.rawValue, forKey: Key.cursorSize)
            notifyChanged()
        }
    }

    /// Temporarily pauses the custom OS cursor override without discarding `osCursorPackID`.
    var isCursorEnabled: Bool {
        get { _isCursorEnabled }
        set { update(Key.isCursorEnabled, value: newValue, keyPath: \._isCursorEnabled) }
    }

    var effectsEnabled: Bool {
        get { _effectsEnabled }
        set { update(Key.effectsEnabled, value: newValue, keyPath: \._effectsEnabled) }
    }

    var trailEnabled: Bool {
        get { _trailEnabled }
        set { update(Key.trailEnabled, value: newValue, keyPath: \._trailEnabled) }
    }

    /// Clamped multiplier `0.25...1.25` governing ribbon, flash, and spark opacity.
    var trailIntensity: Double {
        get { _trailIntensity }
        set {
            let clamped = min(1.25, max(0.25, newValue.isFinite ? newValue : 0.90))
            update(Key.trailIntensity, value: clamped, keyPath: \._trailIntensity)
        }
    }

    var flashesAndSparksEnabled: Bool {
        get { _flashesAndSparksEnabled }
        set { update(Key.flashesAndSparksEnabled, value: newValue, keyPath: \._flashesAndSparksEnabled) }
    }

    var shakeLocatorEnabled: Bool {
        get { _shakeLocatorEnabled }
        set { update(Key.shakeLocatorEnabled, value: newValue, keyPath: \._shakeLocatorEnabled) }
    }

    var gesturesEnabled: Bool {
        get { _gesturesEnabled }
        set { update(Key.gesturesEnabled, value: newValue, keyPath: \._gesturesEnabled) }
    }

    var windowDragTrailEnabled: Bool {
        get { _windowDragTrailEnabled }
        set { update(Key.windowDragTrailEnabled, value: newValue, keyPath: \._windowDragTrailEnabled) }
    }

    var showInScreenRecordings: Bool {
        get { _showInScreenRecordings }
        set { update(Key.showInScreenRecordings, value: newValue, keyPath: \._showInScreenRecordings) }
    }

    var favoritePackIDs: [String] {
        get { _favoritePackIDs }
        set { update(Key.favoritePackIDs, value: newValue, keyPath: \._favoritePackIDs) }
    }

    var languageChoice: AppLanguageChoice {
        get { _languageChoice }
        set {
            guard _languageChoice != newValue else { return }
            _languageChoice = newValue
            defaults.set(newValue.rawValue, forKey: Key.languageChoice)
            AppLocalization.shared.configure(preference: newValue)
            notifyChanged()
        }
    }

    var appearanceChoice: PointeAppearanceChoice {
        get { _appearanceChoice }
        set {
            guard _appearanceChoice != newValue else { return }
            _appearanceChoice = newValue
            defaults.set(newValue.rawValue, forKey: Key.appearanceChoice)
            notifyChanged()
        }
    }

    var showInDockWhenOpen: Bool {
        get { _showInDockWhenOpen }
        set { update(Key.showInDockWhenOpen, value: newValue, keyPath: \._showInDockWhenOpen) }
    }

    var winterSnowEnabled: Bool {
        get { _winterSnowEnabled }
        set { update(Key.winterSnowEnabled, value: newValue, keyPath: \._winterSnowEnabled) }
    }

    var dictationEnabled: Bool {
        get { _dictationEnabled }
        set { update(Key.dictationEnabled, value: newValue, keyPath: \._dictationEnabled) }
    }

    var dictationHoldShortcut: String {
        get { _dictationHoldShortcut }
        set { update(Key.dictationHoldShortcut, value: newValue, keyPath: \._dictationHoldShortcut) }
    }

    var dictationHandsFreeShortcut: String {
        get { _dictationHandsFreeShortcut }
        set { update(Key.dictationHandsFreeShortcut, value: newValue, keyPath: \._dictationHandsFreeShortcut) }
    }

    var dictationModelPackID: String {
        get { _dictationModelPackID }
        set { update(Key.dictationModelPackID, value: newValue, keyPath: \._dictationModelPackID) }
    }

    var dictationSelectedLanguages: [String] {
        get { _dictationSelectedLanguages }
        set { update(Key.dictationSelectedLanguages, value: newValue, keyPath: \._dictationSelectedLanguages) }
    }

    var dictationAutoPaste: Bool {
        get { _dictationAutoPaste }
        set { update(Key.dictationAutoPaste, value: newValue, keyPath: \._dictationAutoPaste) }
    }

    var dictationMicrophoneUID: String {
        get { _dictationMicrophoneUID }
        set { update(Key.dictationMicrophoneUID, value: newValue, keyPath: \._dictationMicrophoneUID) }
    }

    var dictationHUDStyle: DictationHUDStyle {
        get { _dictationHUDStyle }
        set {
            guard _dictationHUDStyle != newValue else { return }
            _dictationHUDStyle = newValue
            defaults.set(newValue.rawValue, forKey: Key.dictationHUDStyle)
            notifyChanged()
        }
    }

    var hasCompletedOnboarding: Bool {
        get { _hasCompletedOnboarding }
        set { update(Key.hasCompletedOnboarding, value: newValue, keyPath: \._hasCompletedOnboarding) }
    }

    var resolvedHoldShortcut: PointeShortcut {
        PointeShortcut(storageValue: _dictationHoldShortcut)
    }

    var resolvedHandsFreeShortcut: PointeShortcut {
        PointeShortcut(storageValue: _dictationHandsFreeShortcut)
    }

    func resetDictationShortcuts() {
        dictationHoldShortcut = PointeShortcut.defaultHoldToDictate.storageValue
        dictationHandsFreeShortcut = PointeShortcut.defaultHandsFree.storageValue
    }

    func isFavorite(packID: String) -> Bool {
        _favoritePackIDs.contains(packID)
    }

    func toggleFavorite(packID: String) {
        var current = _favoritePackIDs
        if let idx = current.firstIndex(of: packID) {
            current.remove(at: idx)
        } else {
            current.insert(packID, at: 0)
        }
        favoritePackIDs = current
    }

    func removeFavorite(packID: String) {
        var current = _favoritePackIDs
        current.removeAll { $0 == packID }
        favoritePackIDs = current
    }

    /// Writes via key path (not `inout`) so synchronous `changedNotification` observers can
    /// safely read the updated property back without triggering a Swift exclusivity trap.
    private func update<T: Equatable>(
        _ key: String,
        value: T,
        keyPath: ReferenceWritableKeyPath<PointePreferences, T>
    ) {
        guard value != self[keyPath: keyPath] else { return }
        self[keyPath: keyPath] = value
        defaults.set(value, forKey: key)
        notifyChanged()
    }

    private func notifyChanged() {
        let send = { [self] in
            self.objectWillChange.send()
            NotificationCenter.default.post(name: Self.changedNotification, object: self)
        }
        if Thread.isMainThread {
            send()
        } else {
            DispatchQueue.main.async(execute: send)
        }
    }
}
