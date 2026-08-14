import Foundation
import Testing
@testable import EjectNyaCore

struct VolumeSearchServiceTests {
    @Test func partialNameMatch() throws {
        let root = try Fixture.make {
            try $0.file("notes/hello.txt")
            try $0.file("notes/other.md")
        }
        defer { root.remove() }
        let snapshot = try search(root, term: "hello")
        #expect(snapshot.hits.map(\.name) == ["hello.txt"])
        #expect(snapshot.hits[0].isDirectory == false)
    }

    @Test func caseInsensitiveMatch() throws {
        let root = try Fixture.make {
            try $0.file("Report.PDF")
        }
        defer { root.remove() }
        let snapshot = try search(root, term: "report.pdf")
        #expect(snapshot.hits.map(\.name) == ["Report.PDF"])
    }

    @Test func matchesExtensionInFullName() throws {
        let root = try Fixture.make {
            try $0.file("report.pdf")
            try $0.file("notes.txt")
        }
        defer { root.remove() }
        let snapshot = try search(root, term: "pdf")
        #expect(snapshot.hits.map(\.name) == ["report.pdf"])
    }

    @Test func directoryAndFileClassification() throws {
        let root = try Fixture.make {
            try $0.directory("MatchDir")
            try $0.file("MatchFile.txt")
        }
        defer { root.remove() }
        let snapshot = try search(root, term: "Match")
        let byName = Dictionary(uniqueKeysWithValues: snapshot.hits.map { ($0.name, $0.isDirectory) })
        #expect(byName["MatchDir"] == true)
        #expect(byName["MatchFile.txt"] == false)
    }

    @Test func resultLimitStopsWalk() throws {
        let root = try Fixture.make {
            for index in 0..<8 { try $0.file("item-\(index).txt") }
        }
        defer { root.remove() }
        let snapshot = try search(root, term: "item", limit: 3)
        #expect(snapshot.hits.count == 3)
        #expect(snapshot.reachedLimit)
    }

    @Test func defaultLimitDoesNotStopAtFormerCap() throws {
        #expect(VolumeSearchService.resultLimit == 10_000)
        let root = try Fixture.make {
            for index in 0..<600 { try $0.file("many-\(index).txt") }
        }
        defer { root.remove() }
        let snapshot = try search(root, term: "many")
        #expect(snapshot.hits.count == 600)
        #expect(!snapshot.reachedLimit)
    }

    @Test func hiddenFilesExcludedByDefault() throws {
        let root = try Fixture.make {
            try $0.file("visible.txt")
            try $0.file(".secret.txt")
        }
        defer { root.remove() }
        let hiddenOff = try search(root, term: "txt", includeHidden: false)
        #expect(hiddenOff.hits.map(\.name) == ["visible.txt"])
        let hiddenOn = try search(root, term: "txt", includeHidden: true)
        #expect(Set(hiddenOn.hits.map(\.name)) == ["visible.txt", ".secret.txt"])
    }

    @Test func packageContentsExcludedByDefault() throws {
        let root = try Fixture.make {
            try $0.file("Visible.app/Contents/Resources/inside.txt")
            try $0.file("outside.txt")
        }
        defer { root.remove() }
        let skipped = try search(root, term: "inside", includePackageContents: false)
        #expect(skipped.hits.isEmpty)
        let included = try search(root, term: "inside", includePackageContents: true)
        #expect(included.hits.map(\.name) == ["inside.txt"])
        let packageItself = try search(root, term: "Visible.app", includePackageContents: false)
        #expect(packageItself.hits.map(\.name) == ["Visible.app"])
        #expect(packageItself.hits[0].isDirectory)
    }

    @Test func doesNotFollowSymlinks() throws {
        let root = try Fixture.make {
            try $0.file("outside/secret-outside.txt")
            try $0.file("inside/keep.txt")
            try $0.symlink("inside/escape", to: "outside")
        }
        defer { root.remove() }
        let snapshot = try search(root.url.appendingPathComponent("inside"), term: "secret-outside")
        #expect(snapshot.hits.isEmpty)
    }

    @Test func closeOnSuccess() throws {
        let root = try Fixture.make { try $0.file("ok.txt") }
        defer { root.remove() }
        let counter = CloseCounter()
        _ = try search(root, term: "ok", hooks: counter.hooks)
        #expect(counter.closes == 1)
        #expect(counter.opens == 1)
    }

    @Test func closeOnLimit() throws {
        let root = try Fixture.make {
            for index in 0..<6 { try $0.file("n-\(index).txt") }
        }
        defer { root.remove() }
        let counter = CloseCounter()
        let snapshot = try search(root, term: "n-", limit: 2, hooks: counter.hooks)
        #expect(snapshot.reachedLimit)
        #expect(counter.closes == 1)
    }

    @Test func closeOnUnreadableChild() throws {
        let root = try Fixture.make {
            try $0.file("open/ok.txt")
            try $0.directory("locked")
        }
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.url.appendingPathComponent("locked").path)
            root.remove()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.url.appendingPathComponent("locked").path)
        let counter = CloseCounter()
        let snapshot = try search(root, term: "ok", hooks: counter.hooks)
        #expect(snapshot.hits.map(\.name) == ["ok.txt"])
        #expect(snapshot.skippedUnreadable >= 1)
        #expect(counter.closes == 1)
    }

    @Test func closeOnMissingRootDoesNotOpenStream() throws {
        let counter = CloseCounter()
        let snapshot = try VolumeSearchService.search(
            VolumeSearchService.Query(
                rootPath: "/tmp/EjectNya-missing-\(UUID().uuidString)",
                term: "x",
                includeHidden: false,
                includePackageContents: false
            ),
            hooks: counter.hooks
        )
        #expect(snapshot.rootMissing)
        #expect(counter.opens == 0)
        #expect(counter.closes == 0)
    }

    @Test func closeOnCancel() async throws {
        let root = try Fixture.make {
            for index in 0..<400 { try $0.file("slow-\(index).txt") }
        }
        defer { root.remove() }
        let gate = CancelGate()
        let counter = CloseCounter()
        let query = VolumeSearchService.Query(
            rootPath: root.url.path,
            term: "slow",
            includeHidden: false,
            includePackageContents: false
        )
        let task = Task.detached {
            try VolumeSearchService.search(
                query,
                hooks: VolumeSearchService.WalkHooks(
                    onOpen: counter.hooks.onOpen,
                    onClose: counter.hooks.onClose,
                    onEntry: {
                        if gate.markEntered() {
                            Thread.sleep(forTimeInterval: 0.2)
                        }
                    }
                )
            )
        }
        await gate.waitForEntry()
        task.cancel()
        let result = await task.result
        #expect(counter.closes == 1)
        #expect(throws: CancellationError.self) {
            try result.get()
        }
    }

    @Test @MainActor func nextSearchStartsAfterPreviousClose() async throws {
        let root = try Fixture.make {
            for index in 0..<80 { try $0.file("seq-\(index).txt") }
        }
        defer { root.remove() }
        let order = WalkOrder()
        let session = VolumeSearchSession()
        let query = VolumeSearchService.Query(
            rootPath: root.url.path,
            term: "seq",
            includeHidden: false,
            includePackageContents: false
        )
        async let first = session.run(query, hooks: order.hooks(id: 1), onProgress: { _ in })
        async let second = session.run(query, hooks: order.hooks(id: 2), onProgress: { _ in })
        _ = await first
        _ = await second
        #expect(order.maxActive == 1)
        #expect(!order.events.contains("overlap"))
        #expect(order.events.contains("close-1") || order.events.contains("close-2"))
    }

    @Test func doesNotCrossFilesystemWhenPossible() throws {
        let root = try Fixture.make {
            try $0.file("keep-on-root.txt")
        }
        defer { root.remove() }
        guard let image = DiskImageMount.attach(in: root.url) else {
            Issue.record("hdiutil で別ファイルシステムを用意できなかったため、FTS_XDEV の実行時確認は未実施です。")
            return
        }
        defer { image.detach() }
        try "hidden-on-other-fs.txt".write(toFile: image.mountPoint.appendingPathComponent("hidden-on-other-fs.txt").path, atomically: true, encoding: .utf8)
        let snapshot = try search(root, term: "hidden-on-other-fs")
        #expect(snapshot.hits.isEmpty)
        let local = try search(root, term: "keep-on-root")
        #expect(local.hits.map(\.name) == ["keep-on-root.txt"])
    }
}

private func search(
    _ root: Fixture,
    term: String,
    includeHidden: Bool = false,
    includePackageContents: Bool = false,
    limit: Int = VolumeSearchService.resultLimit,
    hooks: VolumeSearchService.WalkHooks = VolumeSearchService.WalkHooks()
) throws -> VolumeSearchService.Snapshot {
    try search(root.url, term: term, includeHidden: includeHidden, includePackageContents: includePackageContents, limit: limit, hooks: hooks)
}

private func search(
    _ url: URL,
    term: String,
    includeHidden: Bool = false,
    includePackageContents: Bool = false,
    limit: Int = VolumeSearchService.resultLimit,
    hooks: VolumeSearchService.WalkHooks = VolumeSearchService.WalkHooks()
) throws -> VolumeSearchService.Snapshot {
    try VolumeSearchService.search(
        VolumeSearchService.Query(
            rootPath: url.path,
            term: term,
            includeHidden: includeHidden,
            includePackageContents: includePackageContents,
            limit: limit
        ),
        hooks: hooks
    )
}

private final class CloseCounter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var opens = 0
    private(set) var closes = 0
    var hooks: VolumeSearchService.WalkHooks {
        VolumeSearchService.WalkHooks(
            onOpen: { [self] in
                lock.lock(); opens += 1; lock.unlock()
            },
            onClose: { [self] in
                lock.lock(); closes += 1; lock.unlock()
            }
        )
    }
}

private final class CancelGate: @unchecked Sendable {
    private let lock = NSCondition()
    private var didEnter = false

    func markEntered() -> Bool {
        lock.lock()
        let first = !didEnter
        didEnter = true
        lock.unlock()
        return first
    }

    func hasEntered() -> Bool {
        lock.lock()
        let ready = didEnter
        lock.unlock()
        return ready
    }

    func waitForEntry() async {
        while !hasEntered() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

private final class WalkOrder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var events: [String] = []
    private var active = 0
    private(set) var maxActive = 0

    func hooks(id: Int) -> VolumeSearchService.WalkHooks {
        VolumeSearchService.WalkHooks(
            onOpen: { [self] in
                lock.lock()
                if active > 0 { events.append("overlap") }
                active += 1
                maxActive = max(maxActive, active)
                events.append("open-\(id)")
                lock.unlock()
            },
            onClose: { [self] in
                lock.lock()
                active -= 1
                events.append("close-\(id)")
                lock.unlock()
            }
        )
    }
}

private struct Fixture {
    let url: URL

    static func make(_ build: (Fixture) throws -> Void) throws -> Fixture {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("EjectNyaSearch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let fixture = Fixture(url: url)
        try build(fixture)
        return fixture
    }

    func file(_ relative: String) throws {
        let fileURL = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: fileURL)
    }

    func directory(_ relative: String) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent(relative), withIntermediateDirectories: true)
    }

    func symlink(_ relative: String, to destination: String) throws {
        let linkURL = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: url.appendingPathComponent(destination).path)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

private struct DiskImageMount {
    let device: String
    let mountPoint: URL

    static func attach(in directory: URL) -> DiskImageMount? {
        let imageURL = directory.appendingPathComponent("xdev.dmg")
        let mountPoint = directory.appendingPathComponent("otherfs", isDirectory: true)
        try? FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let create = Process()
        create.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        create.arguments = ["create", "-size", "2m", "-fs", "APFS", "-volname", "EjectNyaXDEV", imageURL.path]
        create.standardOutput = FileHandle.nullDevice
        create.standardError = FileHandle.nullDevice
        let attach = Process()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        attach.arguments = ["attach", imageURL.path, "-mountpoint", mountPoint.path, "-nobrowse", "-plist"]
        do {
            try create.run(); create.waitUntilExit()
            guard create.terminationStatus == 0 else { return nil }
            let pipe = Pipe()
            attach.standardOutput = pipe
            attach.standardError = FileHandle.nullDevice
            try attach.run(); attach.waitUntilExit()
            guard attach.terminationStatus == 0 else { return nil }
            return DiskImageMount(device: imageURL.path, mountPoint: mountPoint)
        } catch {
            return nil
        }
    }

    func detach() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["detach", mountPoint.path, "-force"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}
