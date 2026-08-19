import Darwin
import Foundation
#if canImport(EjectNyaCore)
import EjectNyaCore
#endif

enum SystemServices {
    static func volumes() throws -> [ExternalVolume] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey], options: [.skipHiddenVolumes]) ?? []
        var diskNames: [String: String] = [:]
        return try urls.compactMap { url in
            guard try url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true else { return nil }
            let result = try run("/usr/sbin/diskutil", ["info", "-plist", url.path])
            guard result.status == 0, let data = result.out.data(using: .utf8), let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], (info["Internal"] as? Bool) == false, let path = info["MountPoint"] as? String, (info["Protocol"] as? String) != "Disk Image" else { return nil }
            let stores = ((info["APFSPhysicalStores"] as? [[String: Any]]) ?? []).compactMap { $0["APFSPhysicalStore"] as? String }
            guard let physicalDiskID = DiskIdentifier.physicalDiskID(
                deviceIdentifier: (info["DeviceIdentifier"] as? String) ?? "",
                parentWholeDisk: info["ParentWholeDisk"] as? String,
                apfsPhysicalStores: stores
            ) else { return nil }
            let physicalDiskName = try physicalDiskName(for: physicalDiskID, cache: &diskNames)
            return ExternalVolume(
                id: (info["DeviceIdentifier"] as? String) ?? path,
                name: (info["VolumeName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? URL(fileURLWithPath: path).lastPathComponent,
                mountPath: path,
                fileSystem: (info["FilesystemType"] as? String) ?? "不明",
                totalBytes: (info["TotalSize"] as? NSNumber)?.int64Value ?? 0,
                physicalDiskID: physicalDiskID,
                physicalDiskName: physicalDiskName
            )
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func holders(for volume: ExternalVolume) throws -> [VolumeProcess] {
        let result = try run("/usr/sbin/lsof", ["-n", "-P", "-FpcuLftn", volume.mountPath])
        // lsof: 0 = found, 1 = no matching processes, >1 = error
        if result.out.isEmpty {
            if result.status == 0 || result.status == 1 { return [] }
            let detail = result.err.isEmpty ? "lsof が終了コード \(result.status) で失敗しました。" : result.err
            throw NSError(domain: "EjectNya", code: Int(result.status), userInfo: [NSLocalizedDescriptionKey: detail])
        }
        var records: [Int32: (name: String, user: String, reasons: Set<HoldReason>)] = [:]
        var pid: Int32?; var name = "不明"; var user = "不明"; var descriptor = ""
        for line in result.out.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let key = line.first else { continue }; let value = String(line.dropFirst())
            switch key {
            case "p": pid = Int32(value); name = "不明"; user = "不明"
            case "c": name = value
            case "u": user = value
            case "f": descriptor = value
            case "n":
                guard let pid, value == volume.mountPath || value.hasPrefix(volume.mountPath + "/") else { continue }
                if name == "lsof" { continue }
                let old = records[pid] ?? (name, user, [])
                records[pid] = (old.name, old.user, old.reasons.union([HoldReason.from(descriptor)]))
            default: continue
            }
        }
        let commands = try commandLines(for: Array(records.keys))
        return records.map { pid, record in
            let start = processStart(pid) ?? (0, 0)
            return VolumeProcess(pid: pid, name: record.name, user: record.user, command: commands[pid] ?? record.name, startSec: start.sec, startUsec: start.usec, reasons: record.reasons)
        }.sorted { $0.pid < $1.pid }
    }

    /// Returns true when the live process still matches the inspected identity (guards against PID reuse).
    static func matchesLiveProcess(_ process: VolumeProcess) -> Bool {
        let commands = (try? commandLines(for: [process.pid])) ?? [:]
        let command = commands[process.pid] ?? process.name
        guard command == process.command else { return false }
        if let start = processStart(process.pid) {
            // If start time was unavailable at inspect time, fall back to command match only.
            if process.startSec == 0 && process.startUsec == 0 { return true }
            return start.sec == process.startSec && start.usec == process.startUsec
        }
        return process.startSec == 0 && process.startUsec == 0
    }

    static func terminate(_ process: VolumeProcess, force: Bool) throws {
        guard matchesLiveProcess(process) else {
            throw NSError(domain: "EjectNya", code: 1, userInfo: [NSLocalizedDescriptionKey: "対象プロセスの正体が変わったため終了を中止しました（PID の再利用の可能性）。再検査してください。"])
        }
        guard kill(process.pid, force ? SIGKILL : SIGTERM) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))]) }
    }

    private static func processStart(_ pid: Int32) -> (sec: Int64, usec: Int64)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let got = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard got == size else { return nil }
        return (Int64(info.pbi_start_tvsec), Int64(info.pbi_start_tvusec))
    }

    static func unmount(_ volume: ExternalVolume) throws {
        let result = try run("/usr/sbin/diskutil", ["unmount", volume.mountPath])
        guard result.status == 0 else { throw NSError(domain: "EjectNya", code: Int(result.status), userInfo: [NSLocalizedDescriptionKey: result.err]) }
    }

    static func ejectPhysicalDisk(_ diskID: String) throws {
        guard let whole = DiskIdentifier.wholeDisk(from: diskID), whole == diskID else {
            throw NSError(domain: "EjectNya", code: 1, userInfo: [NSLocalizedDescriptionKey: "物理ディスク識別子が不正なため取り外しを中止しました。"])
        }
        let result = try run("/usr/sbin/diskutil", ["eject", whole])
        guard result.status == 0 else { throw NSError(domain: "EjectNya", code: Int(result.status), userInfo: [NSLocalizedDescriptionKey: result.err]) }
    }

    static func timeMachineActivity() -> TimeMachineActivity {
        do {
            let result = try run("/usr/bin/tmutil", ["status", "-X"])
            guard result.status == 0, let data = result.out.data(using: .utf8) else { return .unknown }
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
            guard let info = plist as? [String: Any] else { return .unknown }
            return VolumeEjectSafetyClassifier.parseTimeMachineStatus(info)
        } catch {
            return .unknown
        }
    }

    private static func physicalDiskName(for diskID: String, cache: inout [String: String]) throws -> String {
        if let cached = cache[diskID], !cached.isEmpty { return cached }
        let result = try run("/usr/sbin/diskutil", ["info", "-plist", diskID])
        guard result.status == 0, let data = result.out.data(using: .utf8), let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            cache[diskID] = diskID
            return diskID
        }
        let name = (info["MediaName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (info["IORegistryEntryName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? diskID
        cache[diskID] = name
        return name
    }

    private static func commandLines(for pids: [Int32]) throws -> [Int32: String] {
        guard !pids.isEmpty else { return [:] }
        let result = try run("/bin/ps", ["-ww", "-p", pids.map(String.init).joined(separator: ","), "-o", "pid=", "-o", "command="])
        guard result.status == 0 else { return [:] }
        return result.out.split(separator: "\n").reduce(into: [:]) { output, line in
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard fields.count == 2, let pid = Int32(fields[0]) else { return }
            output[pid] = String(fields[1])
        }
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> (out: String, err: String, status: Int32) {
        let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
        let stdout = Pipe(); let stderr = Pipe(); process.standardOutput = stdout; process.standardError = stderr
        try process.run(); process.waitUntilExit()
        return (String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), process.terminationStatus)
    }
}
