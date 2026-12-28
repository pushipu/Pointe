import AppKit
import Combine
import Foundation
import OSLog
import PointeCore

/// Manages local `dkaraush/tinyasr` model packs: discovery (bundled + user-downloaded),
/// on-demand downloads from the pinned upstream commit with Git blob SHA-1 verification,
/// gzip extraction, cancellation, and deletion.
@MainActor
final class PointeTinyASRModelManager: ObservableObject {
    enum PackInstallState: Equatable {
        case notInstalled
        case downloading(progress: Double, receivedBytes: Int64, totalBytes: Int64)
        case verifying
        case installed(bundled: Bool, fileURL: URL)
        case failed(String)

        var isInstalled: Bool {
            if case .installed = self { return true }
            return false
        }

        var isBusy: Bool {
            switch self {
            case .downloading, .verifying: return true
            default: return false
            }
        }
    }

    static let shared = PointeTinyASRModelManager()
    private static let log = Logger(subsystem: PointeEnvironment.bundleIdentifier, category: "TinyASRModels")

    @Published private(set) var packStates: [String: PackInstallState] = [:]
    @Published private(set) var installedPackIDs: Set<String> = []

    let userModelsDirectory: URL
    private let runtime: PointeTinyASRRuntime
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var downloadDelegates: [String: DownloadProgressBridge] = [:]

    nonisolated static var defaultUserModelsDirectory: URL {
        if PointeEnvironment.isIsolatedRun {
            return PointeEnvironment.snapshotDataDirectory.appendingPathComponent("tinyasr-models", isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Pointe", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("tinyasr", isDirectory: true)
    }

    init(
        userModelsDirectory: URL = PointeTinyASRModelManager.defaultUserModelsDirectory,
        runtime: PointeTinyASRRuntime = .shared
    ) {
        self.userModelsDirectory = userModelsDirectory
        self.runtime = runtime
        refreshInstalledPacks()
    }

    func state(for packID: String) -> PackInstallState {
        packStates[packID] ?? .notInstalled
    }

    func refreshInstalledPacks() {
        var nextStates = packStates
        var installed = Set<String>()

        for pack in TinyASRModelCatalog.allPacks {
            // Preserve active download/verifying states in flight.
            if let existing = nextStates[pack.id], existing.isBusy {
                continue
            }
            if let resolved = runtime.resolveModelFile(forPackID: pack.id) {
                nextStates[pack.id] = .installed(bundled: resolved.bundled, fileURL: resolved.url)
                installed.insert(pack.id)
            } else {
                if case .failed = nextStates[pack.id] {
                    // Keep visible error until user retries or dismisses.
                } else {
                    nextStates[pack.id] = .notInstalled
                }
            }
        }

        packStates = nextStates
        installedPackIDs = installed
    }

    /// Returns the first installed pack ID (preferring `preferredID`, then UI-recommended, then any installed).
    func bestAvailablePackID(preferred preferredID: String, uiLanguage: AppLanguage) -> String? {
        if installedPackIDs.contains(preferredID) {
            return preferredID
        }
        let recommended = TinyASRModelCatalog.recommendedPack(for: uiLanguage).id
        if installedPackIDs.contains(recommended) {
            return recommended
        }
        return TinyASRModelCatalog.allPacks.first { installedPackIDs.contains($0.id) }?.id
    }

    func downloadPack(_ pack: TinyASRModelPack, activateOnComplete: Bool = true) {
        guard !PointeEnvironment.isIsolatedRun else { return }
        guard activeTasks[pack.id] == nil else { return }

        packStates[pack.id] = .downloading(progress: 0, receivedBytes: 0, totalBytes: pack.compressedBytes)

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeTasks[pack.id] = nil
                self.downloadDelegates[pack.id] = nil
            }

            do {
                try FileManager.default.createDirectory(at: self.userModelsDirectory, withIntermediateDirectories: true)

                // Ensure required Silero VAD and optional tinypar support models exist (bundled or in user dir).
                try await self.ensureSupportArtifacts(forPackID: pack.id)
                try Task.checkCancellation()

                // Download the language pack `.tzf.gz` with live progress.
                let compressedData = try await self.downloadFile(
                    from: pack.downloadURL,
                    expectedBytes: pack.compressedBytes,
                    packID: pack.id
                )
                try Task.checkCancellation()

                self.packStates[pack.id] = .verifying

                guard compressedData.count == Int(pack.compressedBytes) else {
                    throw ModelDownloadError.sizeMismatch(expected: pack.compressedBytes, actual: Int64(compressedData.count))
                }
                guard TinyASRModelCatalog.verifyGitBlobSHA1(compressedData, expectedSHA1: pack.gitBlobSHA1) else {
                    throw ModelDownloadError.checksumMismatch
                }

                let finalURL = self.userModelsDirectory.appendingPathComponent(pack.fileName, isDirectory: false)
                let tmpURL = self.userModelsDirectory.appendingPathComponent(".\(pack.fileName).\(UUID().uuidString).tmp", isDirectory: false)

                try await Task.detached(priority: .userInitiated) {
                    defer { try? FileManager.default.removeItem(at: tmpURL) }
                    try PointeGzipDecompressor.decompress(compressedData, to: tmpURL)
                    let fm = FileManager.default
                    if fm.fileExists(atPath: finalURL.path) {
                        _ = try fm.replaceItemAt(finalURL, withItemAt: tmpURL)
                    } else {
                        try fm.moveItem(at: tmpURL, to: finalURL)
                    }
                }.value

                self.packStates[pack.id] = .installed(bundled: false, fileURL: finalURL)
                self.refreshInstalledPacks()
                self.runtime.notifyInventoryChanged()

                if activateOnComplete {
                    let prefs = PointePreferences.shared
                    prefs.dictationModelPackID = pack.id
                    prefs.dictationSelectedLanguages = []
                    self.runtime.warmInBackgroundIfNeeded(packID: pack.id)
                }
                Self.log.info("Downloaded and verified tinyasr model pack \(pack.id, privacy: .public)")
            } catch is CancellationError {
                self.packStates[pack.id] = .notInstalled
                self.refreshInstalledPacks()
            } catch {
                Self.log.error("Failed downloading tinyasr pack \(pack.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                self.packStates[pack.id] = .failed(error.localizedDescription)
            }
        }
        activeTasks[pack.id] = task
    }

    func cancelDownload(packID: String) {
        downloadDelegates[packID]?.cancel()
        activeTasks[packID]?.cancel()
        activeTasks[packID] = nil
        downloadDelegates[packID] = nil
        packStates[packID] = .notInstalled
        refreshInstalledPacks()
    }

    /// Deletes a user-downloaded `.tzf` model file (bundled app files are read-only and never removed).
    func deleteUserPack(packID: String) {
        guard !PointeEnvironment.isIsolatedRun else { return }
        guard let pack = TinyASRModelCatalog.pack(id: packID) else { return }
        let userFile = userModelsDirectory.appendingPathComponent(pack.fileName, isDirectory: false)
        if FileManager.default.fileExists(atPath: userFile.path) {
            try? FileManager.default.removeItem(at: userFile)
        }
        runtime.unloadIfMatching(packID: packID)
        packStates[packID] = .notInstalled
        refreshInstalledPacks()
        runtime.notifyInventoryChanged()
    }

    func canDeleteUserPack(packID: String) -> Bool {
        guard let pack = TinyASRModelCatalog.pack(id: packID) else { return false }
        let userFile = userModelsDirectory.appendingPathComponent(pack.fileName, isDirectory: false)
        return FileManager.default.fileExists(atPath: userFile.path)
    }

    func openModelsFolder() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        try? FileManager.default.createDirectory(at: userModelsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(userModelsDirectory)
    }

    // MARK: - Support Artifact & HTTP Download Helpers

    private func ensureSupportArtifacts(forPackID packID: String) async throws {
        for artifact in TinyASRSupportArtifact.all {
            if runtime.resolveSupportFile(named: artifact.fileName) != nil {
                continue
            }
            do {
                let data = try await downloadSimpleData(from: artifact.downloadURL)
                guard data.count == Int(artifact.compressedBytes),
                      TinyASRModelCatalog.verifyGitBlobSHA1(data, expectedSHA1: artifact.gitBlobSHA1) else {
                    throw ModelDownloadError.checksumMismatch
                }
                let finalURL = userModelsDirectory.appendingPathComponent(artifact.fileName, isDirectory: false)
                let tmpURL = userModelsDirectory.appendingPathComponent(".\(artifact.fileName).\(UUID().uuidString).tmp", isDirectory: false)
                try await Task.detached(priority: .userInitiated) {
                    defer { try? FileManager.default.removeItem(at: tmpURL) }
                    try PointeGzipDecompressor.decompress(data, to: tmpURL)
                    let fm = FileManager.default
                    if fm.fileExists(atPath: finalURL.path) {
                        _ = try fm.replaceItemAt(finalURL, withItemAt: tmpURL)
                    } else {
                        try fm.moveItem(at: tmpURL, to: finalURL)
                    }
                }.value
            } catch {
                if artifact.isOptional {
                    Self.log.warning("Optional support artifact \(artifact.fileName, privacy: .public) skipped: \(error.localizedDescription, privacy: .public)")
                } else {
                    throw error
                }
            }
        }
    }

    private func downloadSimpleData(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        request.setValue("Pointe-macOS", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw ModelDownloadError.httpStatus(code)
        }
        return data
    }

    private func downloadFile(from url: URL, expectedBytes: Int64, packID: String) async throws -> Data {
        let bridge = DownloadProgressBridge(expectedBytes: expectedBytes) { [weak self] received, total in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let denom = max(total, expectedBytes, 1)
                let progress = min(0.99, max(0.0, Double(received) / Double(denom)))
                self.packStates[packID] = .downloading(
                    progress: progress,
                    receivedBytes: received,
                    totalBytes: denom
                )
            }
        }
        downloadDelegates[packID] = bridge
        return try await bridge.download(url: url)
    }

    enum ModelDownloadError: Error, LocalizedError {
        case httpStatus(Int)
        case sizeMismatch(expected: Int64, actual: Int64)
        case checksumMismatch

        var errorDescription: String? {
            switch self {
            case .httpStatus(let code):
                return L("dictation.error.downloadHTTP", code)
            case .sizeMismatch:
                return L("dictation.error.downloadCorrupt")
            case .checksumMismatch:
                return L("dictation.error.downloadCorrupt")
            }
        }
    }
}

private final class DownloadProgressBridge: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let expectedBytes: Int64
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var finished = false

    init(expectedBytes: Int64, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.expectedBytes = expectedBytes
        self.onProgress = onProgress
    }

    func download(url: URL) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.withLock {
                    continuation = cont
                }
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 60
                config.timeoutIntervalForResource = 600
                let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                var request = URLRequest(url: url)
                request.setValue("Pointe-macOS", forHTTPHeaderField: "User-Agent")
                let downloadTask = urlSession.downloadTask(with: request)
                lock.withLock {
                    session = urlSession
                    task = downloadTask
                }
                downloadTask.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        let (activeTask, activeSession, cont) = lock.withLock { () -> (URLSessionDownloadTask?, URLSession?, CheckedContinuation<Data, Error>?) in
            guard !finished else { return (nil, nil, nil) }
            finished = true
            let t = task
            let s = session
            let c = continuation
            task = nil
            session = nil
            continuation = nil
            return (t, s, c)
        }
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    private func complete(_ result: Result<Data, Error>) {
        let (activeSession, cont) = lock.withLock { () -> (URLSession?, CheckedContinuation<Data, Error>?) in
            guard !finished else { return (nil, nil) }
            finished = true
            let s = session
            let c = continuation
            task = nil
            session = nil
            continuation = nil
            return (s, c)
        }
        activeSession?.finishTasksAndInvalidate()
        switch result {
        case .success(let data): cont?.resume(returning: data)
        case .failure(let error): cont?.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedBytes
        onProgress(totalBytesWritten, total)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            complete(.failure(PointeTinyASRModelManager.ModelDownloadError.httpStatus(http.statusCode)))
            return
        }
        do {
            let data = try Data(contentsOf: location)
            complete(.success(data))
        } catch {
            complete(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                complete(.failure(CancellationError()))
            } else {
                complete(.failure(error))
            }
        }
    }
}
