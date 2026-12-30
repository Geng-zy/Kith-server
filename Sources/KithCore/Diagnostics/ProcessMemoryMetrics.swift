// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts

/// Sanitized current-process physical memory and platform tier snapshot.
/// Never records hostnames, serial numbers, personal hardware identifiers, or usernames.
public struct ProcessMemorySnapshot: Sendable, Equatable, Codable {
    public let physFootprintBytes: UInt64
    public let residentBytes: UInt64
    public let hardwareTier: HardwareMemoryTier
    public let osVersionString: String
    public let architecture: String
    public let capturedAt: Date

    public init(
        physFootprintBytes: UInt64,
        residentBytes: UInt64,
        hardwareTier: HardwareMemoryTier,
        osVersionString: String,
        architecture: String,
        capturedAt: Date = Date(),
    ) {
        self.physFootprintBytes = physFootprintBytes
        self.residentBytes = residentBytes
        self.hardwareTier = hardwareTier
        self.osVersionString = osVersionString
        self.architecture = architecture
        self.capturedAt = capturedAt
    }
}

/// Captures Apple Silicon / macOS process physical memory footprint via Mach `TASK_VM_INFO`.
public enum ProcessMemoryMetrics: Sendable {
    /// Reads the current process `phys_footprint` and `resident_size` along with sanitized platform metadata.
    public static func captureCurrentProcess(
        hardwareTierOverride: HardwareMemoryTier? = nil,
        capturedAt: Date = Date(),
    ) throws -> ProcessMemorySnapshot {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride,
        )
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { infoPointer in
            infoPointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                Darwin.task_info(
                    mach_task_self_,
                    task_flavor_t(TASK_VM_INFO),
                    intPointer,
                    &count,
                )
            }
        }
        guard kr == KERN_SUCCESS else {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.diagnostics.memory_metrics_failed",
                diagnosticDetail: "Mach task_info(TASK_VM_INFO) failed with kern_return_t=\(kr).",
            )
        }

        let detectedTier = HardwareMemoryTier.classify(
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
        )
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"

        #if arch(arm64)
            let arch = "arm64"
        #else
            let arch = "x86_64"
        #endif

        return ProcessMemorySnapshot(
            physFootprintBytes: info.phys_footprint,
            residentBytes: info.resident_size,
            hardwareTier: hardwareTierOverride ?? detectedTier,
            osVersionString: osVersion,
            architecture: arch,
            capturedAt: capturedAt,
        )
    }
}
