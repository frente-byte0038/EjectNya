import Foundation

struct ExternalVolume: Identifiable, Hashable {
    let id, name, mountPath, fileSystem: String
    let totalBytes: Int64
    let physicalDiskID: String
    let physicalDiskName: String
    var formattedCapacity: String { ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file) }
}

struct VolumeProcess: Identifiable, Hashable {
    let pid: Int32
    let name, user, command: String
    let startSec: Int64
    let startUsec: Int64
    let reasons: Set<HoldReason>
    var id: Int32 { pid }
    var reasonText: String { reasons.map(\.description).sorted().joined(separator: "、") }
}

struct ProcessIdentity: Hashable {
    let pid: Int32
    let name: String
    let command: String
    let startSec: Int64
    let startUsec: Int64

    init(_ process: VolumeProcess) {
        pid = process.pid
        name = process.name
        command = process.command
        startSec = process.startSec
        startUsec = process.startUsec
    }

    func matches(_ process: VolumeProcess) -> Bool {
        pid == process.pid
            && name == process.name
            && command == process.command
            && startSec == process.startSec
            && startUsec == process.startUsec
    }
}

enum HoldReason: Hashable {
    case currentDirectory, openFile, loadedLibrary, memoryMappedFile, other(String)
    var description: String {
        switch self {
        case .currentDirectory: "カレントディレクトリ (cwd)"
        case .openFile: "開いているファイル"
        case .loadedLibrary: "ロード済みライブラリ/実行ファイル (txt)"
        case .memoryMappedFile: "メモリマップ済みファイル (mem)"
        case .other(let value): value
        }
    }
    static func from(_ descriptor: String) -> HoldReason {
        switch descriptor { case "cwd": .currentDirectory; case "txt": .loadedLibrary; case "mem": .memoryMappedFile; case "rtd": .other("ルートディレクトリ"); default: .openFile }
    }
}
