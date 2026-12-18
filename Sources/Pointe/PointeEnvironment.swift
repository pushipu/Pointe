import AppKit
import Foundation
import PointeCore

/// Process-mode isolation boundary ensuring headless checks never touch personal preferences,
/// WindowServer cursor state, or live SkyLight / `CABackdropLayer` APIs.
enum PointeEnvironment {
    static let bundleIdentifier = Bundle.main.bundleIdentifier ?? "io.pointe.mac"
    static let privateOverlayID = NSUserInterfaceItemIdentifier("io.pointe.mac.privateOverlay")

    static let isIsolatedRun = RuntimeIsolationPolicy.usesIsolatedState(arguments: CommandLine.arguments)
    static let isRenderingSnapshots = CommandLine.arguments.contains("--render-snapshots")
    static let isStandaloneCheck = CommandLine.arguments.contains("--check-standalone")

    static let snapshotDataDirectory: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("pointe-isolated-\(UUID().uuidString)", isDirectory: true)

    static let defaults: UserDefaults = isIsolatedRun ? PointeMemoryDefaults() : .standard
}

final class PointeMemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    private var registered: [String: Any] = [:]

    init() {
        super.init(suiteName: "io.pointe.mac.isolated.\(UUID().uuidString)")!
    }

    override func object(forKey key: String) -> Any? { values[key] ?? registered[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values.removeValue(forKey: key) }
    override func register(defaults: [String: Any]) { registered.merge(defaults) { _, new in new } }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func bool(forKey key: String) -> Bool { (object(forKey: key) as? NSNumber)?.boolValue ?? false }
    override func integer(forKey key: String) -> Int { (object(forKey: key) as? NSNumber)?.intValue ?? 0 }
    override func double(forKey key: String) -> Double { (object(forKey: key) as? NSNumber)?.doubleValue ?? 0 }
    override func float(forKey key: String) -> Float { (object(forKey: key) as? NSNumber)?.floatValue ?? 0 }
    override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func dictionary(forKey key: String) -> [String: Any]? { object(forKey: key) as? [String: Any] }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func url(forKey key: String) -> URL? { object(forKey: key) as? URL }
    override func dictionaryRepresentation() -> [String: Any] { registered.merging(values) { _, new in new } }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func set(_ value: Int, forKey key: String) { values[key] = value }
    override func set(_ value: Double, forKey key: String) { values[key] = value }
    override func set(_ value: Float, forKey key: String) { values[key] = value }
    override func set(_ value: URL?, forKey key: String) { values[key] = value }
}
