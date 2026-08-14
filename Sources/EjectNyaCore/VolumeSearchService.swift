import Darwin
import Foundation

public enum VolumeSearchService: Sendable {
    public static let resultLimit = 10_000
    public static let progressBatchSize = 32

    public struct Query: Sendable, Equatable {
        public var rootPath: String
        public var term: String
        public var includeHidden: Bool
        public var includePackageContents: Bool
        public var limit: Int

        public init(
            rootPath: String,
            term: String,
            includeHidden: Bool,
            includePackageContents: Bool,
            limit: Int = VolumeSearchService.resultLimit
        ) {
            self.rootPath = rootPath
            self.term = term
            self.includeHidden = includeHidden
            self.includePackageContents = includePackageContents
            self.limit = limit
        }
    }

    public struct Hit: Sendable, Hashable, Identifiable {
        public let path: String
        public let name: String
        public let isDirectory: Bool
        public var id: String { path }

        public init(path: String, name: String, isDirectory: Bool) {
            self.path = path
            self.name = name
            self.isDirectory = isDirectory
        }
    }

    public struct Snapshot: Sendable {
        public var hits: [Hit]
        public var skippedUnreadable: Int
        public var reachedLimit: Bool
        public var rootMissing: Bool

        public init(
            hits: [Hit] = [],
            skippedUnreadable: Int = 0,
            reachedLimit: Bool = false,
            rootMissing: Bool = false
        ) {
            self.hits = hits
            self.skippedUnreadable = skippedUnreadable
            self.reachedLimit = reachedLimit
            self.rootMissing = rootMissing
        }
    }

    public struct WalkHooks: Sendable {
        public var onOpen: @Sendable () -> Void
        public var onClose: @Sendable () -> Void
        public var onEntry: @Sendable () -> Void

        public init(
            onOpen: @escaping @Sendable () -> Void = {},
            onClose: @escaping @Sendable () -> Void = {},
            onEntry: @escaping @Sendable () -> Void = {}
        ) {
            self.onOpen = onOpen
            self.onClose = onClose
            self.onEntry = onEntry
        }
    }

    public static func matches(name: String, term: String) -> Bool {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return name.localizedCaseInsensitiveContains(trimmed)
    }

    public static func search(
        _ query: Query,
        hooks: WalkHooks = WalkHooks(),
        onProgress: @Sendable (Snapshot) -> Void = { _ in }
    ) throws -> Snapshot {
        var snapshot = Snapshot()
        let term = query.term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return snapshot }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: query.rootPath, isDirectory: &isDirectory), isDirectory.boolValue else {
            snapshot.rootMissing = true
            return snapshot
        }

        guard let root = strdup(query.rootPath) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOMEM), userInfo: [
                NSLocalizedDescriptionKey: "検索用パスを確保できませんでした。"
            ])
        }

        var paths: [UnsafeMutablePointer<CChar>?] = [root, nil]
        let options = FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV
        guard let stream = fts_open(&paths, options, nil) else {
            let code = errno
            free(root)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                NSLocalizedDescriptionKey: String(cString: strerror(code))
            ])
        }

        var closed = false
        defer {
            if !closed {
                _ = fts_close(stream)
                closed = true
                hooks.onClose()
            }
            free(root)
        }

        hooks.onOpen()

        var sinceProgress = 0
        var entries = 0
        while let entry = fts_read(stream) {
            try Task.checkCancellation()
            hooks.onEntry()
            entries += 1
            if entries.isMultiple(of: 256), !FileManager.default.fileExists(atPath: query.rootPath) {
                snapshot.rootMissing = true
                snapshot.hits = []
                onProgress(snapshot)
                return snapshot
            }

            let info = entry.pointee.fts_info
            if info == FTS_DP || info == FTS_DC || info == FTS_DOT {
                continue
            }
            if info == FTS_DNR {
                snapshot.skippedUnreadable += 1
                continue
            }
            if info == FTS_ERR {
                if entry.pointee.fts_level <= 0 {
                    snapshot.rootMissing = true
                    snapshot.hits = []
                    onProgress(snapshot)
                    return snapshot
                }
                snapshot.skippedUnreadable += 1
                continue
            }

            let path = String(cString: entry.pointee.fts_path)
            let name = URL(fileURLWithPath: path).lastPathComponent
            let isDir = info == FTS_D
            let hidden = isHidden(name: name, entry: entry)

            if !query.includeHidden, hidden {
                if isDir, entry.pointee.fts_level > 0 {
                    _ = fts_set(stream, entry, FTS_SKIP)
                }
                continue
            }

            if entry.pointee.fts_level > 0, matches(name: name, term: term) {
                snapshot.hits.append(Hit(path: path, name: name, isDirectory: isDir || info == FTS_DNR))
                sinceProgress += 1
                if snapshot.hits.count >= query.limit {
                    snapshot.reachedLimit = true
                    if isDir { _ = fts_set(stream, entry, FTS_SKIP) }
                    onProgress(snapshot)
                    return snapshot
                }
                if sinceProgress >= progressBatchSize {
                    sinceProgress = 0
                    onProgress(snapshot)
                }
            }

            if isDir, !query.includePackageContents, entry.pointee.fts_level > 0, isFilePackage(at: path) {
                _ = fts_set(stream, entry, FTS_SKIP)
            }
        }

        onProgress(snapshot)
        return snapshot
    }

    private static func isHidden(name: String, entry: UnsafeMutablePointer<FTSENT>) -> Bool {
        if name.hasPrefix("."), name != ".", name != ".." { return true }
        guard let statp = entry.pointee.fts_statp else { return false }
        return (statp.pointee.st_flags & UInt32(bitPattern: Int32(UF_HIDDEN))) != 0
    }

    private static func isFilePackage(at path: String) -> Bool {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let values = try? url.resourceValues(forKeys: [.isPackageKey])
        return values?.isPackage == true
    }
}

@MainActor
public final class VolumeSearchSession {
    private var walkTask: Task<VolumeSearchService.Snapshot, Error>?
    private var runID = 0
    public private(set) var isRunning = false

    public init() {}

    public func cancelAndWait() async {
        walkTask?.cancel()
        _ = try? await walkTask?.value
        walkTask = nil
        isRunning = false
    }

    public func run(
        _ query: VolumeSearchService.Query,
        hooks: VolumeSearchService.WalkHooks = VolumeSearchService.WalkHooks(),
        onProgress: @escaping @Sendable (VolumeSearchService.Snapshot) -> Void
    ) async -> Result<VolumeSearchService.Snapshot, Error> {
        await cancelAndWait()
        runID += 1
        let currentID = runID
        isRunning = true
        let task = Task.detached(priority: .userInitiated) {
            try VolumeSearchService.search(query, hooks: hooks, onProgress: onProgress)
        }
        walkTask = task
        defer {
            if runID == currentID {
                isRunning = false
                walkTask = nil
            }
        }
        do {
            return .success(try await task.value)
        } catch {
            return .failure(error)
        }
    }
}
