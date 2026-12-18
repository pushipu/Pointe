import Foundation

/// Errors thrown by `CursorPackStore` when persisting or deleting custom cursor packs.
public enum CursorPackStoreError: Error, Equatable, Sendable, LocalizedError {
    case invalidPackID
    case capacityExceeded(Int)
    case ioFailure

    public var errorDescription: String? {
        switch self {
        case .invalidPackID:
            return "Некорректный идентификатор пользовательского курсор-пака."
        case .capacityExceeded(let limit):
            return "Достигнут лимит пользовательских курсор-паков (\(limit))."
        case .ioFailure:
            return "Не удалось выполнить операцию с файлом курсор-пака."
        }
    }
}

/// Persistent atomic JSON store for user-generated `custom.*` OS cursor packs.
public final class CursorPackStore: @unchecked Sendable {
    public static let maxCustomPacks = 40

    private let directory: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    public init(directory: URL) {
        self.directory = directory
    }

    /// Loads all valid custom packs in `directory`, sorted newest-first by `createdAt`.
    /// Dotfiles and corrupt/invalid JSON files are ignored without modification.
    public func loadAll() -> [CursorPack] {
        locked {
            loadAllUnlocked()
        }
    }

    /// Returns the validated custom pack matching `id`, or `nil` if absent, invalid, or unsafe.
    public func pack(id: String) -> CursorPack? {
        guard Self.isValidCustomPackID(id) else { return nil }
        return locked {
            loadPackUnlocked(at: fileURL(for: id), expectedID: id)
        }
    }

    /// Validates, normalizes, and atomically writes `pack` as `<id>.json`.
    @discardableResult
    public func save(_ pack: CursorPack) throws -> CursorPack {
        guard Self.isValidCustomPackID(pack.id) else {
            throw CursorPackStoreError.invalidPackID
        }

        let normalized = try CursorPackValidator.validateAndNormalize(pack)

        return try locked {
            let existing = loadAllUnlocked()
            let alreadyExists = existing.contains { $0.id == normalized.id }
            if !alreadyExists, existing.count >= Self.maxCustomPacks {
                throw CursorPackStoreError.capacityExceeded(Self.maxCustomPacks)
            }

            let data: Data
            do {
                data = try encoder.encode(normalized)
            } catch {
                throw CursorPackStoreError.ioFailure
            }

            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
                try data.write(to: fileURL(for: normalized.id), options: .atomic)
            } catch {
                throw CursorPackStoreError.ioFailure
            }

            return normalized
        }
    }

    /// Deletes `<id>.json` for a valid custom pack ID; absent files are a safe no-op.
    public func delete(id: String) throws {
        guard Self.isValidCustomPackID(id) else {
            throw CursorPackStoreError.invalidPackID
        }

        try locked {
            let url = fileURL(for: id)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw CursorPackStoreError.ioFailure
            }
        }
    }

    // MARK: - Private Helpers

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func fileURL(for id: String) -> URL {
        directory.appendingPathComponent("\(id).json", isDirectory: false)
    }

    private func loadAllUnlocked() -> [CursorPack] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return []
        }

        var loaded: [CursorPack] = []
        for url in urls {
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), url.pathExtension == "json" else { continue }
            if let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
               values.isDirectory == true {
                continue
            }

            let stem = url.deletingPathExtension().lastPathComponent
            guard Self.isValidCustomPackID(stem),
                  let pack = loadPackUnlocked(at: url, expectedID: stem)
            else {
                continue
            }
            loaded.append(pack)
        }

        return loaded.sorted { lhs, rhs in
            let lhsDate = Self.createdAt(for: lhs)
            let rhsDate = Self.createdAt(for: rhs)
            if lhsDate != rhsDate {
                return lhsDate > rhsDate
            }
            return lhs.id < rhs.id
        }
    }

    private func loadPackUnlocked(at url: URL, expectedID: String) -> CursorPack? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(CursorPack.self, from: data),
              let normalized = try? CursorPackValidator.validateAndNormalize(decoded),
              normalized.id == expectedID,
              Self.isValidCustomPackID(normalized.id)
        else {
            return nil
        }
        return normalized
    }

    private static func createdAt(for pack: CursorPack) -> Date {
        switch pack.source {
        case .generated(_, let createdAt):
            return createdAt
        case .builtin:
            return .distantPast
        }
    }

    private static func isValidCustomPackID(_ id: String) -> Bool {
        let prefix = "custom."
        guard id.hasPrefix(prefix) else { return false }
        let slug = id.dropFirst(prefix.count)
        guard (4...64).contains(slug.count) else { return false }
        return slug.unicodeScalars.allSatisfy { scalar in
            ("a"..."z").contains(scalar)
                || ("A"..."Z").contains(scalar)
                || ("0"..."9").contains(scalar)
                || scalar == "_"
                || scalar == "-"
        }
    }
}
