import Darwin
import Foundation
import OSLog
import PointeCore

enum PointeTinyASRAvailability: Equatable, Sendable {
    case ready(packID: String, modelURL: URL, bundled: Bool)
    case missingModel(packID: String)
    case missingRuntime(reason: String)
}

enum PointeTinyASRLoadError: Error, LocalizedError, Equatable, Sendable {
    case loadFailed(String)

    var errorDescription: String? {
        switch self {
        case .loadFailed:
            return L("dictation.error.loadFailed")
        }
    }
}

/// Dynamic `dlopen`-based runtime for `dkaraush/tinyasr` (C ABI v9).
/// Keeps SwiftPM/CI pure Swift with zero compile-time Rust dependency and supports hot-switching
/// between any downloaded language `.tzf` model packs without restarting Pointe.
final class PointeTinyASRRuntime: @unchecked Sendable {
    struct BundleLocations: Sendable {
        let bundleURL: URL?
        let privateFrameworksURL: URL?
        let resourceURL: URL?
        let executableURL: URL?

        init(
            bundleURL: URL? = nil,
            privateFrameworksURL: URL? = nil,
            resourceURL: URL? = nil,
            executableURL: URL? = nil
        ) {
            self.bundleURL = bundleURL
            self.privateFrameworksURL = privateFrameworksURL
            self.resourceURL = resourceURL
            self.executableURL = executableURL
        }

        static var main: BundleLocations {
            BundleLocations(
                bundleURL: Bundle.main.bundleURL,
                privateFrameworksURL: Bundle.main.privateFrameworksURL,
                resourceURL: Bundle.main.resourceURL,
                executableURL: Bundle.main.executableURL ?? CommandLine.arguments.first.map { URL(fileURLWithPath: $0) }
            )
        }
    }

    struct ResolvedModelFile: Equatable, Sendable {
        let url: URL
        let bundled: Bool
    }

    struct ResolvedLoadPaths: Equatable, Sendable {
        let packID: String
        let dylibURL: URL
        let mainModelURL: URL
        let vadModelURL: URL
        let paraModelURL: URL?
        let bundled: Bool
    }

    struct TinyASRCAPI: Sendable {
        typealias VersionFn = @convention(c) () -> UInt32
        typealias LoadFn = @convention(c) (
            UnsafePointer<UInt8>?, Int,
            UnsafePointer<UInt8>?, Int,
            UnsafeMutablePointer<CChar>?, Int
        ) -> OpaquePointer?
        typealias SetParaFn = @convention(c) (
            OpaquePointer?,
            UnsafePointer<UInt8>?, Int,
            UnsafeMutablePointer<CChar>?, Int
        ) -> Int32
        typealias FreeFn = @convention(c) (OpaquePointer?) -> Void
        typealias LangCountFn = @convention(c) (OpaquePointer?) -> UInt32
        typealias LangFn = @convention(c) (OpaquePointer?, UInt32) -> UnsafePointer<CChar>?
        typealias SetThreadsFn = @convention(c) (OpaquePointer?, UInt32) -> Void
        typealias SessionNewFn = @convention(c) (
            OpaquePointer?,
            UnsafePointer<CChar>?,
            UnsafePointer<CChar>?,
            (@convention(c) () -> Double)?,
            UInt32,
            Int32
        ) -> OpaquePointer?
        typealias SessionPushFn = @convention(c) (OpaquePointer?, UnsafePointer<Float>?, Int) -> UnsafePointer<CChar>?
        typealias SessionFinishFn = @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
        typealias SessionFreeFn = @convention(c) (OpaquePointer?) -> Void

        let version: VersionFn
        let load: LoadFn
        let setPara: SetParaFn
        let free: FreeFn
        let langCount: LangCountFn
        let lang: LangFn
        let setThreads: SetThreadsFn
        let sessionNew: SessionNewFn
        let sessionPush: SessionPushFn
        let sessionFinish: SessionFinishFn
        let sessionFree: SessionFreeFn
    }

    final class LoadedDylibBox: @unchecked Sendable {
        let dylibPath: String
        let handle: UnsafeMutableRawPointer
        let api: TinyASRCAPI

        init(dylibPath: String, handle: UnsafeMutableRawPointer, api: TinyASRCAPI) {
            self.dylibPath = dylibPath
            self.handle = handle
            self.api = api
        }

        deinit {
            dlclose(handle)
        }
    }

    final class LoadedModelBox: @unchecked Sendable {
        let packID: String
        let modelPath: String
        let dylib: LoadedDylibBox
        let models: OpaquePointer
        let supportedLanguageCodes: [String]

        init(
            packID: String,
            modelPath: String,
            dylib: LoadedDylibBox,
            models: OpaquePointer,
            supportedLanguageCodes: [String]
        ) {
            self.packID = packID
            self.modelPath = modelPath
            self.dylib = dylib
            self.models = models
            self.supportedLanguageCodes = supportedLanguageCodes
        }

        var api: TinyASRCAPI { dylib.api }

        deinit {
            dylib.api.free(models)
        }
    }

    enum LoadResult {
        case success(LoadedModelBox)
        case missingModel(String)
        case missingRuntime(String)
        case failure(String)
    }

    static let shared = PointeTinyASRRuntime()
    static let statusChangedNotification = Notification.Name("io.pointe.mac.tinyASRStatusChanged")
    static let expectedABIVersion: UInt32 = TinyASRUpstream.abiVersion
    static let requiredDylibName = "libtinyasr.dylib"
    static let requiredVADModelName = TinyASRSupportArtifact.sileroVAD.fileName
    static let optionalParaModelName = TinyASRSupportArtifact.tinyPar.fileName
    private static let log = Logger(subsystem: PointeEnvironment.bundleIdentifier, category: "TinyASR")

    let queue = DispatchQueue(label: "io.pointe.mac.tinyasr", qos: .userInitiated)

    private let searchRoots: [URL]?
    private let userModelsDirectoryProvider: @Sendable () -> URL
    private let environmentProvider: @Sendable () -> [String: String]
    private let isIsolatedRunProvider: @Sendable () -> Bool
    private let isRenderingSnapshotsProvider: @Sendable () -> Bool
    private let bundleProvider: @Sendable () -> BundleLocations
    private let currentDirectoryProvider: @Sendable () -> String

    private let stateLock = NSLock()
    private var _supportedLanguageCodesByPack: [String: [String]] = [:]
    private var _loadedPackID: String?
    private var _loadAttemptCount = 0
    private var _warmingPackID: String?
    private var lastLoadFailure: String?

    // Owned exclusively by `queue`.
    private var loadedDylib: LoadedDylibBox?
    private var loadedModel: LoadedModelBox?

    init(
        searchRoots: [URL]? = nil,
        userModelsDirectoryProvider: @escaping @Sendable () -> URL = { PointeTinyASRRuntime.defaultUserModelsDirectory },
        environmentProvider: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment },
        isIsolatedRunProvider: @escaping @Sendable () -> Bool = { PointeEnvironment.isIsolatedRun },
        isRenderingSnapshotsProvider: @escaping @Sendable () -> Bool = { PointeEnvironment.isRenderingSnapshots },
        bundleProvider: @escaping @Sendable () -> BundleLocations = { .main },
        currentDirectoryProvider: @escaping @Sendable () -> String = { FileManager.default.currentDirectoryPath }
    ) {
        self.searchRoots = searchRoots
        self.userModelsDirectoryProvider = userModelsDirectoryProvider
        self.environmentProvider = environmentProvider
        self.isIsolatedRunProvider = isIsolatedRunProvider
        self.isRenderingSnapshotsProvider = isRenderingSnapshotsProvider
        self.bundleProvider = bundleProvider
        self.currentDirectoryProvider = currentDirectoryProvider
    }

    static var defaultUserModelsDirectory: URL {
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

    var isRuntimeLibraryAvailable: Bool {
        guard !isRenderingSnapshotsProvider() else { return false }
        return resolveDylibURL() != nil
    }

    func availability(forPackID packID: String) -> PointeTinyASRAvailability {
        if isRenderingSnapshotsProvider() {
            return .missingRuntime(reason: "Snapshot rendering disables local tinyasr")
        }
        guard resolveDylibURL() != nil else {
            return .missingRuntime(reason: "libtinyasr.dylib not found")
        }
        guard let model = resolveModelFile(forPackID: packID),
              resolveSupportFile(named: Self.requiredVADModelName) != nil else {
            return .missingModel(packID: packID)
        }
        return .ready(packID: packID, modelURL: model.url, bundled: model.bundled)
    }

    func supportedLanguageCodes(forPackID packID: String) -> [String] {
        let cached = stateLock.withLock { _supportedLanguageCodesByPack[packID] }
        if let cached, !cached.isEmpty { return cached }
        return TinyASRModelCatalog.pack(id: packID)?.languages ?? ["en", "ru", "uk"]
    }

    var loadAttemptCount: Int {
        stateLock.withLock { _loadAttemptCount }
    }

    var lastLoadError: String? {
        guard !isIsolatedRunProvider(), !isRenderingSnapshotsProvider() else { return nil }
        return stateLock.withLock { lastLoadFailure }
    }

    func notifyInventoryChanged() {
        postStatusChangedNotification()
    }

    func warmInBackgroundIfNeeded(packID: String) {
        guard !isIsolatedRunProvider(), !isRenderingSnapshotsProvider() else { return }
        guard case .ready = availability(forPackID: packID) else { return }
        let shouldStart = stateLock.withLock { () -> Bool in
            if _loadedPackID == packID || _warmingPackID == packID { return false }
            _warmingPackID = packID
            return true
        }
        guard shouldStart else { return }
        queue.async { [self] in
            defer {
                self.stateLock.withLock {
                    if self._warmingPackID == packID { self._warmingPackID = nil }
                }
            }
            switch self.loadModelOnQueue(packID: packID) {
            case .success:
                break
            case .missingModel(let reason), .missingRuntime(let reason), .failure(let reason):
                Self.log.warning("Background tinyasr warmup skipped (\(packID, privacy: .public)): \(reason, privacy: .public)")
            }
        }
    }

    func unloadIfMatching(packID: String) {
        queue.async { [self] in
            if self.loadedModel?.packID == packID {
                self.loadedModel = nil
                self.stateLock.withLock {
                    if self._loadedPackID == packID { self._loadedPackID = nil }
                }
            }
        }
    }

    func makeSession(
        packID: String,
        langs: String?,
        startLang: String?,
        onUpdate: @escaping @Sendable (DictationTranscriptSnapshot) -> Void
    ) -> PointeTinyASRSession {
        PointeTinyASRSession(runtime: self, packID: packID, langs: langs, startLang: startLang, onUpdate: onUpdate)
    }

    func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Path Resolution

    func resolveModelFile(forPackID packID: String) -> ResolvedModelFile? {
        guard let pack = TinyASRModelCatalog.pack(id: packID) else { return nil }
        return resolveModelAsset(named: pack.fileName, preferUserDirectory: true)
    }

    func resolveSupportFile(named fileName: String) -> URL? {
        resolveModelAsset(named: fileName, preferUserDirectory: false)?.url
    }

    private func resolveDylibURL() -> URL? {
        guard !isRenderingSnapshotsProvider() else { return nil }
        if let searchRoots {
            for root in searchRoots {
                let candidate = root.appendingPathComponent(Self.requiredDylibName, isDirectory: false)
                if Self.isExistingFile(candidate) { return candidate }
            }
            return nil
        }

        let bundle = bundleProvider()
        let isAppBundle = bundle.bundleURL?.pathExtension.caseInsensitiveCompare("app") == .orderedSame

        // 1. Bundled inside Pointe.app/Contents/Frameworks/libtinyasr.dylib
        if let frameworksURL = bundle.privateFrameworksURL {
            let candidate = frameworksURL.appendingPathComponent(Self.requiredDylibName, isDirectory: false)
            if Self.isExistingFile(candidate) { return candidate }
        }

        // 2. Explicit environment override POINTE_TINYASR_DIR
        let env = environmentProvider()
        if let rawEnvDir = env["POINTE_TINYASR_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawEnvDir.isEmpty {
            let candidate = URL(fileURLWithPath: rawEnvDir, isDirectory: true)
                .appendingPathComponent(Self.requiredDylibName, isDirectory: false)
            if Self.isExistingFile(candidate) { return candidate }
        }

        // 3. Dev repo walk-up (disabled inside .app bundles)
        if !isAppBundle {
            for dir in devProvisionedDirectories() {
                let candidate = dir.appendingPathComponent(Self.requiredDylibName, isDirectory: false)
                if Self.isExistingFile(candidate) { return candidate }
            }
        }

        return nil
    }

    private func resolveModelAsset(named fileName: String, preferUserDirectory: Bool) -> ResolvedModelFile? {
        guard !isRenderingSnapshotsProvider() else { return nil }
        if let searchRoots {
            for root in searchRoots {
                let candidate = root.appendingPathComponent(fileName, isDirectory: false)
                if Self.isExistingFile(candidate) {
                    return ResolvedModelFile(url: candidate, bundled: false)
                }
            }
            return nil
        }

        let bundle = bundleProvider()
        let isAppBundle = bundle.bundleURL?.pathExtension.caseInsensitiveCompare("app") == .orderedSame
        let userDir = userModelsDirectoryProvider()
        let userCandidate = userDir.appendingPathComponent(fileName, isDirectory: false)
        let bundleCandidate = bundle.resourceURL?
            .appendingPathComponent("tinyasr", isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)

        if preferUserDirectory {
            if Self.isExistingFile(userCandidate) {
                return ResolvedModelFile(url: userCandidate, bundled: false)
            }
            if let bundleCandidate, Self.isExistingFile(bundleCandidate) {
                return ResolvedModelFile(url: bundleCandidate, bundled: true)
            }
        } else {
            if let bundleCandidate, Self.isExistingFile(bundleCandidate) {
                return ResolvedModelFile(url: bundleCandidate, bundled: true)
            }
            if Self.isExistingFile(userCandidate) {
                return ResolvedModelFile(url: userCandidate, bundled: false)
            }
        }

        let env = environmentProvider()
        if let rawEnvDir = env["POINTE_TINYASR_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawEnvDir.isEmpty {
            let candidate = URL(fileURLWithPath: rawEnvDir, isDirectory: true)
                .appendingPathComponent(fileName, isDirectory: false)
            if Self.isExistingFile(candidate) {
                return ResolvedModelFile(url: candidate, bundled: false)
            }
        }

        if !isAppBundle {
            for dir in devProvisionedDirectories() {
                let candidate = dir.appendingPathComponent(fileName, isDirectory: false)
                if Self.isExistingFile(candidate) {
                    return ResolvedModelFile(url: candidate, bundled: false)
                }
            }
        }

        return nil
    }

    private func devProvisionedDirectories() -> [URL] {
        let bundle = bundleProvider()
        let anchors: [URL] = [
            bundle.executableURL?.deletingLastPathComponent(),
            bundle.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent(),
            URL(fileURLWithPath: currentDirectoryProvider(), isDirectory: true),
            URL(fileURLWithPath: currentDirectoryProvider(), isDirectory: true).resolvingSymlinksInPath(),
        ].compactMap { $0 }

        var result: [URL] = []
        var visitedRoots = Set<String>()
        for anchor in anchors {
            var current = anchor.standardizedFileURL
            for _ in 0..<12 {
                if visitedRoots.insert(current.path).inserted {
                    let manifestURL = current.appendingPathComponent("assets/tinyasr/manifest.json", isDirectory: false)
                    if Self.isExistingFile(manifestURL),
                       let version = Self.parseVersion(fromManifest: manifestURL) {
                        result.append(
                            current
                                .appendingPathComponent("assets/tinyasr", isDirectory: true)
                                .appendingPathComponent(version, isDirectory: true)
                        )
                    }
                }
                let parent = current.deletingLastPathComponent()
                if parent.path == current.path { break }
                current = parent
            }
        }
        return result
    }

    // MARK: - Loading on Serial Queue

    func loadModelOnQueue(packID: String) -> LoadResult {
        dispatchPrecondition(condition: .onQueue(queue))

        guard !isRenderingSnapshotsProvider() else {
            return .missingRuntime("Snapshot rendering disables local tinyasr")
        }
        guard let dylibURL = resolveDylibURL() else {
            setLastLoadFailure(nil)
            return .missingRuntime("libtinyasr.dylib not found")
        }
        guard let modelFile = resolveModelFile(forPackID: packID),
              let vadURL = resolveSupportFile(named: Self.requiredVADModelName) else {
            setLastLoadFailure(nil)
            return .missingModel("Model pack '\(packID)' or silero_vad.onnx is not installed")
        }
        let paraURL = resolveSupportFile(named: Self.optionalParaModelName)

        if let loadedModel,
           loadedModel.packID == packID,
           loadedModel.modelPath == modelFile.url.path,
           loadedModel.dylib.dylibPath == dylibURL.path {
            setLastLoadFailure(nil)
            return .success(loadedModel)
        }

        stateLock.withLock { _loadAttemptCount += 1 }

        // Reuse open dylib handle if path matches, otherwise dlopen fresh.
        let dylibBox: LoadedDylibBox
        if let existing = loadedDylib, existing.dylibPath == dylibURL.path {
            dylibBox = existing
        } else {
            loadedModel = nil
            loadedDylib = nil
            switch openDylibOnQueue(at: dylibURL) {
            case .success(let opened):
                dylibBox = opened
                loadedDylib = opened
            case .failure(let reason):
                return failLoad(reason)
            }
        }

        // Free any previously loaded model pack before loading the new one to keep RAM ~46 MB.
        loadedModel = nil
        stateLock.withLock { _loadedPackID = nil }

        let tzfData: Data
        let vadData: Data
        do {
            tzfData = try Data(contentsOf: modelFile.url, options: .mappedIfSafe)
            vadData = try Data(contentsOf: vadURL, options: .mappedIfSafe)
        } catch {
            Self.log.error("Failed to read tinyasr model files: \(error.localizedDescription, privacy: .public)")
            return failLoad("Failed to read tinyasr model files: \(error.localizedDescription)")
        }

        guard !tzfData.isEmpty, !vadData.isEmpty else {
            return failLoad("tinyasr model file is empty")
        }

        var loadErr = [CChar](repeating: 0, count: 512)
        let models: OpaquePointer? = tzfData.withUnsafeBytes { tzfRaw in
            vadData.withUnsafeBytes { vadRaw in
                loadErr.withUnsafeMutableBufferPointer { errBuf in
                    dylibBox.api.load(
                        tzfRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        tzfData.count,
                        vadRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        vadData.count,
                        errBuf.baseAddress,
                        errBuf.count
                    )
                }
            }
        }

        guard let models else {
            loadErr[loadErr.count - 1] = 0
            let detail = String(cString: loadErr)
            Self.log.error("tinyasr_load failed for \(packID, privacy: .public): \(detail, privacy: .public)")
            return failLoad(detail.isEmpty ? "tinyasr_load failed" : "tinyasr_load failed: \(detail)")
        }

        dylibBox.api.setThreads(models, Self.recommendedThreadCount())

        if let paraURL, Self.isExistingFile(paraURL) {
            do {
                let paraData = try Data(contentsOf: paraURL, options: .mappedIfSafe)
                if !paraData.isEmpty {
                    var paraErr = [CChar](repeating: 0, count: 512)
                    let ok = paraData.withUnsafeBytes { paraRaw in
                        paraErr.withUnsafeMutableBufferPointer { errBuf in
                            dylibBox.api.setPara(
                                models,
                                paraRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                paraData.count,
                                errBuf.baseAddress,
                                errBuf.count
                            )
                        }
                    }
                    if ok != 1 {
                        paraErr[paraErr.count - 1] = 0
                        Self.log.warning("Optional tinypar.tpar failed to load: \(String(cString: paraErr), privacy: .public)")
                    }
                }
            } catch {
                Self.log.warning("Optional tinypar.tpar unreadable: \(error.localizedDescription, privacy: .public)")
            }
        }

        // Preserve exact case returned by `tinyasr_lang` (e.g. `zh-Hans`, `ja-Hira`, `ar-EG`, `no-Bokmål`).
        let count = dylibBox.api.langCount(models)
        var discoveredLanguages: [String] = []
        discoveredLanguages.reserveCapacity(Int(count))
        for index in 0..<count {
            if let ptr = dylibBox.api.lang(models, index) {
                let code = String(cString: ptr).trimmingCharacters(in: .whitespacesAndNewlines)
                if !code.isEmpty, !discoveredLanguages.contains(code) {
                    discoveredLanguages.append(code)
                }
            }
        }

        let box = LoadedModelBox(
            packID: packID,
            modelPath: modelFile.url.path,
            dylib: dylibBox,
            models: models,
            supportedLanguageCodes: discoveredLanguages
        )
        loadedModel = box

        let canTrackStatus = !isIsolatedRunProvider() && !isRenderingSnapshotsProvider()
        let notify = stateLock.withLock { () -> Bool in
            _loadedPackID = packID
            if !discoveredLanguages.isEmpty {
                _supportedLanguageCodesByPack[packID] = discoveredLanguages
            }
            guard canTrackStatus, lastLoadFailure != nil else { return false }
            lastLoadFailure = nil
            return true
        }
        if notify {
            postStatusChangedNotification()
        }
        return .success(box)
    }

    private enum DylibOpenOutcome {
        case success(LoadedDylibBox)
        case failure(String)
    }

    private func openDylibOnQueue(at dylibURL: URL) -> DylibOpenOutcome {
        _ = dlerror()
        guard let handle = dlopen(dylibURL.path, RTLD_NOW | RTLD_LOCAL) else {
            let err = dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
            Self.log.error("Failed to open tinyasr library at \(dylibURL.path, privacy: .public): \(err, privacy: .public)")
            return .failure("Failed to open libtinyasr.dylib: \(err)")
        }

        var missingSymbol: String?
        func resolveSymbol<T>(_ name: String) -> T? {
            guard let symbol = dlsym(handle, name) else {
                if missingSymbol == nil { missingSymbol = name }
                return nil
            }
            return unsafeBitCast(symbol, to: T.self)
        }

        guard let versionFn: TinyASRCAPI.VersionFn = resolveSymbol("tinyasr_version"),
              let loadFn: TinyASRCAPI.LoadFn = resolveSymbol("tinyasr_load"),
              let setParaFn: TinyASRCAPI.SetParaFn = resolveSymbol("tinyasr_set_para"),
              let freeFn: TinyASRCAPI.FreeFn = resolveSymbol("tinyasr_free"),
              let langCountFn: TinyASRCAPI.LangCountFn = resolveSymbol("tinyasr_lang_count"),
              let langFn: TinyASRCAPI.LangFn = resolveSymbol("tinyasr_lang"),
              let setThreadsFn: TinyASRCAPI.SetThreadsFn = resolveSymbol("tinyasr_set_threads"),
              let sessionNewFn: TinyASRCAPI.SessionNewFn = resolveSymbol("tinyasr_session_new"),
              let sessionPushFn: TinyASRCAPI.SessionPushFn = resolveSymbol("tinyasr_session_push"),
              let sessionFinishFn: TinyASRCAPI.SessionFinishFn = resolveSymbol("tinyasr_session_finish"),
              let sessionFreeFn: TinyASRCAPI.SessionFreeFn = resolveSymbol("tinyasr_session_free") else {
            dlclose(handle)
            let name = missingSymbol ?? "unknown"
            return .failure("Missing required symbol '\(name)' in libtinyasr.dylib")
        }

        let abiVersion = versionFn()
        guard abiVersion == Self.expectedABIVersion else {
            dlclose(handle)
            return .failure("Unsupported tinyasr ABI version \(abiVersion) (expected \(Self.expectedABIVersion))")
        }

        let api = TinyASRCAPI(
            version: versionFn,
            load: loadFn,
            setPara: setParaFn,
            free: freeFn,
            langCount: langCountFn,
            lang: langFn,
            setThreads: setThreadsFn,
            sessionNew: sessionNewFn,
            sessionPush: sessionPushFn,
            sessionFinish: sessionFinishFn,
            sessionFree: sessionFreeFn
        )
        return .success(LoadedDylibBox(dylibPath: dylibURL.path, handle: handle, api: api))
    }

    private func setLastLoadFailure(_ failure: String?) {
        guard !isIsolatedRunProvider(), !isRenderingSnapshotsProvider() else { return }
        let changed = stateLock.withLock { () -> Bool in
            guard lastLoadFailure != failure else { return false }
            lastLoadFailure = failure
            return true
        }
        if changed {
            postStatusChangedNotification()
        }
    }

    private func failLoad(_ reason: String) -> LoadResult {
        setLastLoadFailure(reason)
        return .failure(reason)
    }

    private func postStatusChangedNotification() {
        let post = { [self] in
            NotificationCenter.default.post(name: Self.statusChangedNotification, object: self)
        }
        if Thread.isMainThread {
            post()
        } else {
            DispatchQueue.main.async(execute: post)
        }
    }

    private static func parseVersion(fromManifest manifestURL: URL) -> String? {
        guard let data = try? Data(contentsOf: manifestURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["version"] as? String else { return nil }
        let version = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty, !version.contains("/"), !version.contains("\\"), version != ".", version != ".." else {
            return nil
        }
        return version
    }

    private static func isExistingFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && !isDirectory.boolValue
    }

    private static func recommendedThreadCount() -> UInt32 {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0,
           size == MemoryLayout<Int32>.size,
           count > 0 {
            return UInt32(min(max(count, 1), 4))
        }
        return UInt32(min(max(ProcessInfo.processInfo.activeProcessorCount, 1), 4))
    }

    /// Inert headless checks run inside `--check-standalone` (no real dylib loading or network I/O).
    static func verifyInvariants() {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("pointe-tinyasr-check-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let missingDir = tempRoot.appendingPathComponent("missing", isDirectory: true)
        let missingRuntime = PointeTinyASRRuntime(
            searchRoots: [missingDir],
            isIsolatedRunProvider: { false },
            isRenderingSnapshotsProvider: { false }
        )
        if case .missingRuntime = missingRuntime.availability(forPackID: "en-ru-uk") {
            // Expected
        } else {
            preconditionFailure("Missing directory should report .missingRuntime")
        }

        // Dylib present but model absent -> .missingModel
        let runtimeOnlyDir = tempRoot.appendingPathComponent("runtime-only", isDirectory: true)
        try? FileManager.default.createDirectory(at: runtimeOnlyDir, withIntermediateDirectories: true)
        try? Data("fake-macho".utf8).write(to: runtimeOnlyDir.appendingPathComponent("libtinyasr.dylib"))
        let runtimeOnly = PointeTinyASRRuntime(
            searchRoots: [runtimeOnlyDir],
            isIsolatedRunProvider: { false },
            isRenderingSnapshotsProvider: { false }
        )
        precondition(
            runtimeOnly.availability(forPackID: "en-ru-uk") == .missingModel(packID: "en-ru-uk"),
            "Runtime without models should report .missingModel"
        )

        // Snapshot mode disables runtime cleanly
        let snapshotRuntime = PointeTinyASRRuntime(
            searchRoots: [runtimeOnlyDir],
            isIsolatedRunProvider: { true },
            isRenderingSnapshotsProvider: { true }
        )
        precondition(!snapshotRuntime.isRuntimeLibraryAvailable, "Snapshot mode must disable tinyasr")
    }
}

/// Thread-safe streaming session over `PointeTinyASRRuntime`.
final class PointeTinyASRSession: @unchecked Sendable {
    private enum State {
        case idle
        case starting
        case running
        case finishing
        case finished
        case cancelled
        case failed(Error)
    }

    private static let log = Logger(subsystem: PointeEnvironment.bundleIdentifier, category: "TinyASRSession")

    private let runtime: PointeTinyASRRuntime
    let packID: String
    let langs: String?
    let startLang: String?
    private let onUpdate: @Sendable (DictationTranscriptSnapshot) -> Void
    private let lock = NSLock()
    private var state: State = .idle
    private var everQueued = false
    private var lastEmittedText = ""

    // Owned exclusively by `runtime.queue` while active.
    private var loadedModel: PointeTinyASRRuntime.LoadedModelBox?
    private var rawSession: OpaquePointer?
    private var reducer = TinyASRTranscriptReducer()

    init(
        runtime: PointeTinyASRRuntime,
        packID: String,
        langs: String?,
        startLang: String?,
        onUpdate: @escaping @Sendable (DictationTranscriptSnapshot) -> Void
    ) {
        self.runtime = runtime
        self.packID = packID
        self.langs = langs
        self.startLang = startLang
        self.onUpdate = onUpdate
    }

    deinit {
        if let rawSession, let loadedModel {
            runtime.queue.async {
                loadedModel.api.sessionFree(rawSession)
            }
        }
    }

    func start() async throws {
        if Task.isCancelled {
            lock.withLock { if case .idle = state { state = .cancelled } }
            throw DictationTranscriptionError.cancelled
        }

        let startError: Error? = lock.withLock {
            switch state {
            case .idle:
                state = .starting
                everQueued = true
                return nil
            case .cancelled:
                return DictationTranscriptionError.cancelled
            case .failed(let error):
                return error
            case .starting, .running, .finishing, .finished:
                return DictationTranscriptionError.unavailable
            }
        }
        if let startError { throw startError }

        try await runtime.onQueue {
            if self.isCancelled { throw DictationTranscriptionError.cancelled }

            let box: PointeTinyASRRuntime.LoadedModelBox
            switch self.runtime.loadModelOnQueue(packID: self.packID) {
            case .success(let loaded):
                box = loaded
            case .missingModel, .missingRuntime:
                self.lock.withLock {
                    if case .starting = self.state {
                        self.state = .failed(DictationTranscriptionError.unavailable)
                    }
                }
                throw DictationTranscriptionError.unavailable
            case .failure(let reason):
                let loadError = PointeTinyASRLoadError.loadFailed(reason)
                self.lock.withLock {
                    if case .starting = self.state {
                        self.state = .failed(loadError)
                    }
                }
                throw loadError
            }

            if self.isCancelled { throw DictationTranscriptionError.cancelled }

            let created: OpaquePointer? = Self.withOptionalCString(self.langs) { langsPtr in
                Self.withOptionalCString(self.startLang) { startLangPtr in
                    box.api.sessionNew(box.models, langsPtr, startLangPtr, nil, 0, 0)
                }
            }
            guard let created else {
                self.lock.withLock {
                    if case .starting = self.state {
                        self.state = .failed(DictationTranscriptionError.unavailable)
                    }
                }
                Self.log.error("tinyasr_session_new returned NULL")
                throw DictationTranscriptionError.unavailable
            }

            let shouldAbort = self.lock.withLock { () -> Bool in
                if case .cancelled = self.state { return true }
                self.state = .running
                return false
            }
            if shouldAbort {
                box.api.sessionFree(created)
                throw DictationTranscriptionError.cancelled
            }

            self.loadedModel = box
            self.rawSession = created
        }

        if Task.isCancelled {
            await cancel()
            throw DictationTranscriptionError.cancelled
        }
    }

    func append(float16k: Data) async throws {
        let precheckError: Error? = lock.withLock {
            switch state {
            case .cancelled: return DictationTranscriptionError.cancelled
            case .failed(let error): return error
            case .finishing, .finished: return DictationTranscriptionError.unavailable
            case .idle, .starting, .running: return nil
            }
        }
        if let precheckError { throw precheckError }
        if Task.isCancelled {
            await cancel()
            throw DictationTranscriptionError.cancelled
        }

        guard !float16k.isEmpty, float16k.count % MemoryLayout<Float>.stride == 0 else {
            throw DictationTranscriptionError.invalidAudio
        }

        let isRunning = lock.withLock {
            if case .running = state { return true }
            return false
        }
        guard isRunning else { throw DictationTranscriptionError.unavailable }

        try await runtime.onQueue {
            if self.isCancelled { throw DictationTranscriptionError.cancelled }
            guard let box = self.loadedModel, let rawSession = self.rawSession else {
                throw self.terminalErrorOrUnavailable()
            }

            let sampleCount = float16k.count / MemoryLayout<Float>.stride
            var samples = [Float](repeating: 0, count: sampleCount)
            _ = samples.withUnsafeMutableBytes { dst in float16k.copyBytes(to: dst) }

            let cJSONPtr = samples.withUnsafeBufferPointer { buf in
                box.api.sessionPush(rawSession, buf.baseAddress, sampleCount)
            }
            guard let jsonData = Self.copyCStringData(cJSONPtr) else { return }
            try self.consumeJSONOnQueue(jsonData, context: "tinyasr_session_push")

            let snapshot = self.reducer.snapshot(isFinal: false)
            let shouldEmit = self.lock.withLock { () -> Bool in
                guard case .running = self.state else { return false }
                guard snapshot.text != self.lastEmittedText else { return false }
                self.lastEmittedText = snapshot.text
                return true
            }
            if shouldEmit { self.onUpdate(snapshot) }
        }
    }

    func finish() async throws -> String {
        let transitionError: Error? = lock.withLock {
            switch state {
            case .cancelled: return DictationTranscriptionError.cancelled
            case .failed(let error): return error
            case .idle, .starting, .finishing, .finished: return DictationTranscriptionError.unavailable
            case .running:
                state = .finishing
                return nil
            }
        }
        if let transitionError { throw transitionError }
        if Task.isCancelled {
            await cancel()
            throw DictationTranscriptionError.cancelled
        }

        return try await runtime.onQueue {
            if self.isCancelled {
                self.freeSessionOnQueue()
                throw DictationTranscriptionError.cancelled
            }
            guard let box = self.loadedModel, let rawSession = self.rawSession else {
                throw self.terminalErrorOrUnavailable()
            }

            let cJSONPtr = box.api.sessionFinish(rawSession)
            let jsonData = Self.copyCStringData(cJSONPtr)
            self.freeSessionOnQueue()
            try self.consumeJSONOnQueue(jsonData, context: "tinyasr_session_finish")

            let finalSnapshot = self.reducer.snapshot(isFinal: true)
            enum FinishOutcome { case cancelled, emit(DictationTranscriptSnapshot), silent }
            let outcome = self.lock.withLock { () -> FinishOutcome in
                if case .cancelled = self.state { return .cancelled }
                guard case .finishing = self.state else { return .silent }
                self.state = .finished
                guard finalSnapshot.text != self.lastEmittedText else { return .silent }
                self.lastEmittedText = finalSnapshot.text
                return .emit(finalSnapshot)
            }

            switch outcome {
            case .cancelled:
                throw DictationTranscriptionError.cancelled
            case .emit(let snapshot):
                self.onUpdate(snapshot)
                return snapshot.text
            case .silent:
                return finalSnapshot.text
            }
        }
    }

    func cancel() async {
        let shouldWaitOnQueue = lock.withLock { () -> Bool in
            switch state {
            case .finished: return false
            case .cancelled: return everQueued
            case .idle:
                state = .cancelled
                return false
            case .starting, .running, .finishing, .failed:
                state = .cancelled
                return everQueued
            }
        }
        guard shouldWaitOnQueue else { return }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            runtime.queue.async {
                self.freeSessionOnQueue()
                continuation.resume()
            }
        }
    }

    private var isCancelled: Bool {
        lock.withLock {
            if case .cancelled = state { return true }
            return false
        }
    }

    private func terminalErrorOrUnavailable() -> Error {
        lock.withLock {
            switch state {
            case .cancelled: return DictationTranscriptionError.cancelled
            case .failed(let error): return error
            default: return DictationTranscriptionError.unavailable
            }
        }
    }

    private func consumeJSONOnQueue(_ jsonData: Data?, context: String) throws {
        guard let jsonData else { return }
        do {
            try reducer.consume(jsonData: jsonData)
        } catch {
            lock.withLock {
                if case .running = state { state = .failed(DictationTranscriptionError.failed) }
                else if case .finishing = state { state = .failed(DictationTranscriptionError.failed) }
            }
            Self.log.error("\(context, privacy: .public) returned invalid JSON")
            throw DictationTranscriptionError.failed
        }
    }

    private func freeSessionOnQueue() {
        dispatchPrecondition(condition: .onQueue(runtime.queue))
        if let rawSession, let loadedModel {
            loadedModel.api.sessionFree(rawSession)
        }
        rawSession = nil
        loadedModel = nil
    }

    private static func copyCStringData(_ pointer: UnsafePointer<CChar>?) -> Data? {
        guard let pointer else { return nil }
        let length = strlen(pointer)
        guard length > 0 else { return nil }
        return Data(bytes: pointer, count: length)
    }

    private static func withOptionalCString<R>(
        _ string: String?,
        _ body: (UnsafePointer<CChar>?) throws -> R
    ) rethrows -> R {
        if let string {
            return try string.withCString { try body($0) }
        }
        return try body(nil)
    }
}
