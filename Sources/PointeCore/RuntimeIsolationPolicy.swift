import Foundation

/// Shared process-mode boundary for headless diagnostics and unit tests so they never
/// touch personal preferences, WindowServer cursors, or live SkyLight / backdrop APIs.
public enum RuntimeIsolationPolicy {
    public static func usesIsolatedState(arguments: [String]) -> Bool {
        let modes: Set<String> = [
            "--check-standalone",
            "--render-snapshots",
        ]
        if arguments.contains(where: { modes.contains($0) }) { return true }
        guard let executable = arguments.first else { return false }
        let components = executable.split(separator: "/")
        return components.last == "xctest" || components.contains(where: { $0.hasSuffix(".xctest") })
    }
}
