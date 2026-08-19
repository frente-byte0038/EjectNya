import Foundation

public enum DiskIdentifier {
    /// `disk6s2` / `disk7s1s1` / `disk12` → `disk6` / `disk7` / `disk12`
    public static func wholeDisk(from identifier: String) -> String? {
        guard identifier.hasPrefix("disk") else { return nil }
        var digits = ""
        for character in identifier.dropFirst(4) {
            guard character.isNumber else { break }
            digits.append(character)
        }
        guard !digits.isEmpty else { return nil }
        return "disk" + digits
    }

    public static func physicalDiskID(
        deviceIdentifier: String,
        parentWholeDisk: String?,
        apfsPhysicalStores: [String]
    ) -> String? {
        if let store = apfsPhysicalStores.first, let whole = wholeDisk(from: store) {
            return whole
        }
        if let parentWholeDisk, let whole = wholeDisk(from: parentWholeDisk) {
            return whole
        }
        return wholeDisk(from: deviceIdentifier)
    }
}

public enum VolumeEjectSafety: Equatable, Sendable {
    case safe
    case releasable
    case unsafe
}

public enum TimeMachineActivity: Equatable, Sendable {
    case idle
    case backingUp(destinationMountPoint: String)
    case backingUpUnknownDestination
    case unknown
}

public enum VolumeEjectSafetyClassifier {
    public static let releasableProcessNames: Set<String> = [
        "mds",
        "mds_stores",
        "mdworker",
        "mdworker_shared",
        "mdbulkimport",
    ]

    public static func isReleasable(processName: String) -> Bool {
        releasableProcessNames.contains(processName)
    }

    public static func classify(processNames: [String]) -> VolumeEjectSafety {
        if processNames.isEmpty { return .safe }
        var sawReleasable = false
        for name in processNames {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "不明" { return .unsafe }
            if isReleasable(processName: trimmed) {
                sawReleasable = true
            } else {
                return .unsafe
            }
        }
        return sawReleasable ? .releasable : .safe
    }

    /// Spotlight-only (`releasable`) is an eject candidate; processes are not terminated first.
    public static func shouldAttemptEject(_ safety: VolumeEjectSafety) -> Bool {
        switch safety {
        case .safe, .releasable: return true
        case .unsafe: return false
        }
    }

    public static func allowsEjectAttempt(
        holderInspectionSucceeded: Bool,
        processNames: [String],
        timeMachine: TimeMachineActivity,
        volumeMountPaths: [String]
    ) -> Bool {
        guard holderInspectionSucceeded else { return false }
        if timeMachineBlocksEject(timeMachine, volumeMountPaths: volumeMountPaths) { return false }
        return shouldAttemptEject(classify(processNames: processNames))
    }

    public static func parseTimeMachineStatus(_ plist: [String: Any]) -> TimeMachineActivity {
        guard let running = bool(from: plist["Running"]) else { return .unknown }
        guard running else { return .idle }
        if let mount = plist["DestinationMountPoint"] as? String {
            let trimmed = mount.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return .backingUp(destinationMountPoint: trimmed)
            }
        }
        return .backingUpUnknownDestination
    }

    public static func timeMachineBlocksEject(
        _ activity: TimeMachineActivity,
        volumeMountPaths: [String]
    ) -> Bool {
        switch activity {
        case .idle:
            return false
        case .unknown, .backingUpUnknownDestination:
            return true
        case .backingUp(let destination):
            return volumeMountPaths.contains { mount in
                destination == mount || destination.hasPrefix(mount + "/")
            }
        }
    }

    private static func bool(from value: Any?) -> Bool? {
        switch value {
        case let flag as Bool:
            return flag
        case let number as NSNumber:
            return number.boolValue
        case let text as String:
            switch text.lowercased() {
            case "1", "true", "yes": return true
            case "0", "false", "no": return false
            default: return nil
            }
        default:
            return nil
        }
    }
}
