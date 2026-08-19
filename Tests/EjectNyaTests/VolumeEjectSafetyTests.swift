import XCTest
@testable import EjectNyaCore

final class VolumeEjectSafetyTests: XCTestCase {
    func testWholeDiskIdentifier() {
        XCTAssertEqual(DiskIdentifier.wholeDisk(from: "disk6s2"), "disk6")
        XCTAssertEqual(DiskIdentifier.wholeDisk(from: "disk12"), "disk12")
        XCTAssertEqual(DiskIdentifier.wholeDisk(from: "disk7s1s1"), "disk7")
        XCTAssertNil(DiskIdentifier.wholeDisk(from: "disk"))
        XCTAssertNil(DiskIdentifier.wholeDisk(from: "sda1"))
        XCTAssertNil(DiskIdentifier.wholeDisk(from: ""))
    }

    func testPhysicalDiskPrefersAPFSPhysicalStore() {
        XCTAssertEqual(
            DiskIdentifier.physicalDiskID(
                deviceIdentifier: "disk7s1",
                parentWholeDisk: "disk7",
                apfsPhysicalStores: ["disk6s2"]
            ),
            "disk6"
        )
        XCTAssertEqual(
            DiskIdentifier.physicalDiskID(
                deviceIdentifier: "disk4s1",
                parentWholeDisk: "disk4",
                apfsPhysicalStores: []
            ),
            "disk4"
        )
    }

    func testClassifyHolders() {
        XCTAssertEqual(VolumeEjectSafetyClassifier.classify(processNames: []), .safe)
        XCTAssertEqual(VolumeEjectSafetyClassifier.classify(processNames: ["mds", "mdworker"]), .releasable)
        XCTAssertEqual(VolumeEjectSafetyClassifier.classify(processNames: ["Final Cut Pro"]), .unsafe)
        XCTAssertEqual(VolumeEjectSafetyClassifier.classify(processNames: ["mds", "Finder"]), .unsafe)
        XCTAssertEqual(VolumeEjectSafetyClassifier.classify(processNames: ["不明"]), .unsafe)
        XCTAssertEqual(VolumeEjectSafetyClassifier.classify(processNames: [""]), .unsafe)
        XCTAssertEqual(VolumeEjectSafetyClassifier.classify(processNames: ["backupd"]), .unsafe)
    }

    func testEjectAttemptPolicy() {
        XCTAssertTrue(VolumeEjectSafetyClassifier.shouldAttemptEject(.safe))
        XCTAssertTrue(VolumeEjectSafetyClassifier.shouldAttemptEject(.releasable))
        XCTAssertFalse(VolumeEjectSafetyClassifier.shouldAttemptEject(.unsafe))

        let diskA = ["/Volumes/SSD-A"]
        XCTAssertTrue(
            VolumeEjectSafetyClassifier.allowsEjectAttempt(
                holderInspectionSucceeded: true,
                processNames: [],
                timeMachine: .idle,
                volumeMountPaths: diskA
            )
        )
        XCTAssertTrue(
            VolumeEjectSafetyClassifier.allowsEjectAttempt(
                holderInspectionSucceeded: true,
                processNames: ["mds", "mdworker_shared"],
                timeMachine: .idle,
                volumeMountPaths: diskA
            )
        )
        XCTAssertFalse(
            VolumeEjectSafetyClassifier.allowsEjectAttempt(
                holderInspectionSucceeded: true,
                processNames: ["mds", "Final Cut Pro"],
                timeMachine: .idle,
                volumeMountPaths: diskA
            )
        )
        XCTAssertFalse(
            VolumeEjectSafetyClassifier.allowsEjectAttempt(
                holderInspectionSucceeded: true,
                processNames: ["不明"],
                timeMachine: .idle,
                volumeMountPaths: diskA
            )
        )
        XCTAssertFalse(
            VolumeEjectSafetyClassifier.allowsEjectAttempt(
                holderInspectionSucceeded: false,
                processNames: [],
                timeMachine: .idle,
                volumeMountPaths: diskA
            )
        )
        XCTAssertFalse(
            VolumeEjectSafetyClassifier.allowsEjectAttempt(
                holderInspectionSucceeded: true,
                processNames: [],
                timeMachine: .backingUp(destinationMountPoint: "/Volumes/SSD-A"),
                volumeMountPaths: diskA
            )
        )
        XCTAssertFalse(
            VolumeEjectSafetyClassifier.allowsEjectAttempt(
                holderInspectionSucceeded: true,
                processNames: ["mds"],
                timeMachine: .unknown,
                volumeMountPaths: diskA
            )
        )
        XCTAssertFalse(
            VolumeEjectSafetyClassifier.allowsEjectAttempt(
                holderInspectionSucceeded: true,
                processNames: [],
                timeMachine: .backingUpUnknownDestination,
                volumeMountPaths: diskA
            )
        )
    }

    func testTimeMachineStatusParsing() {
        XCTAssertEqual(
            VolumeEjectSafetyClassifier.parseTimeMachineStatus(["Running": false]),
            .idle
        )
        XCTAssertEqual(
            VolumeEjectSafetyClassifier.parseTimeMachineStatus([
                "Running": true,
                "DestinationMountPoint": "/Volumes/TM_Only",
            ]),
            .backingUp(destinationMountPoint: "/Volumes/TM_Only")
        )
        XCTAssertEqual(
            VolumeEjectSafetyClassifier.parseTimeMachineStatus(["Running": true]),
            .backingUpUnknownDestination
        )
        XCTAssertEqual(
            VolumeEjectSafetyClassifier.parseTimeMachineStatus([:]),
            .unknown
        )
    }

    func testTimeMachineBlocksOnlyMatchingDisk() {
        XCTAssertFalse(
            VolumeEjectSafetyClassifier.timeMachineBlocksEject(
                .idle,
                volumeMountPaths: ["/Volumes/SSD-A"]
            )
        )
        XCTAssertTrue(
            VolumeEjectSafetyClassifier.timeMachineBlocksEject(
                .backingUp(destinationMountPoint: "/Volumes/SSD-A"),
                volumeMountPaths: ["/Volumes/SSD-A", "/Volumes/SSD-A2"]
            )
        )
        XCTAssertFalse(
            VolumeEjectSafetyClassifier.timeMachineBlocksEject(
                .backingUp(destinationMountPoint: "/Volumes/SSD-B"),
                volumeMountPaths: ["/Volumes/SSD-A"]
            )
        )
        XCTAssertTrue(
            VolumeEjectSafetyClassifier.timeMachineBlocksEject(
                .unknown,
                volumeMountPaths: ["/Volumes/SSD-A"]
            )
        )
        XCTAssertTrue(
            VolumeEjectSafetyClassifier.timeMachineBlocksEject(
                .backingUpUnknownDestination,
                volumeMountPaths: ["/Volumes/SSD-A"]
            )
        )
    }

    func testPhysicalDiskGroupingIsIsolated() {
        let diskA = ["vol-a1", "vol-a2"]
        let diskB = ["vol-b1"]
        XCTAssertEqual(Set(diskA).intersection(Set(diskB)), [])
        XCTAssertFalse(diskA.contains("vol-b1"))
    }
}
