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
