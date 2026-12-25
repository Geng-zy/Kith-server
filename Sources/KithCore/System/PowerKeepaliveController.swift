// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import KithContracts

/// Active subsystem reason requesting idle-sleep prevention.
public enum KeepaliveReason: String, Sendable, Hashable, Codable {
    case activeVoiceCall
    case heavyMultimodalTask
    case unattendedDaemon
}

/// Real-time AC/battery power snapshot. Desktop Macs without a battery report `isOnACPower == true` and `batteryPercentage == nil`.
public struct PowerSourceSnapshot: Sendable, Equatable, Codable {
    public let isOnACPower: Bool
    public let batteryPercentage: Int?

    public init(isOnACPower: Bool, batteryPercentage: Int?) {
        self.isOnACPower = isOnACPower
        self.batteryPercentage = batteryPercentage.map { min(100, max(0, $0)) }
    }
}

/// High-level keepalive state for UI status display and diagnostics.
public enum KeepaliveState: String, Sendable, Equatable, Codable {
    case inactive
    case active
    case deferredLowBattery
}

/// Immutable status snapshot emitted on every keepalive state transition.
public struct KeepaliveStatusSnapshot: Sendable, Equatable, Codable {
    public let state: KeepaliveState
    public let activeReasons: Set<KeepaliveReason>
    public let powerSource: PowerSourceSnapshot
    public let isHoldingAssertion: Bool
}

/// Low-level OS sleep assertion & power source backend (real IOKit in production, mockable in unit tests).
public protocol SleepAssertionBackend: Sendable {
    func createPreventIdleSleepAssertion(name: String) throws -> UInt32
    func releaseAssertion(id: UInt32) throws
    func currentPowerSource() -> PowerSourceSnapshot
}

/// Production macOS IOKit implementation using `IOPMAssertionCreateWithName` and `IOPSCopyPowerSourcesInfo`.
public struct IOKitSleepAssertionBackend: SleepAssertionBackend, Sendable {
    public init() {}

    public func createPreventIdleSleepAssertion(name: String) throws -> UInt32 {
        var assertionID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name as CFString,
            &assertionID
        )
        guard status == kIOReturnSuccess else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.power.assertion_create_failed",
                diagnosticDetail: "IOPMAssertionCreateWithName failed with IOReturn \(status)."
            )
        }
        return assertionID
    }

    public func releaseAssertion(id: UInt32) throws {
        let status = IOPMAssertionRelease(IOPMAssertionID(id))
        guard status == kIOReturnSuccess else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.power.assertion_release_failed",
                diagnosticDetail: "IOPMAssertionRelease failed for id=\(id) with IOReturn \(status)."
            )
        }
    }

    public func currentPowerSource() -> PowerSourceSnapshot {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty
        else {
            // Desktop Mac without an internal battery is continuously AC-powered.
            return PowerSourceSnapshot(isOnACPower: true, batteryPercentage: nil)
        }

        var onAC = true
        var lowestBattery: Int?

        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if let state = description[kIOPSPowerSourceStateKey as String] as? String {
                if state != kIOPSACPowerValue {
                    onAC = false
                }
            }
            if let current = description[kIOPSCurrentCapacityKey as String] as? Int,
               let maximum = description[kIOPSMaxCapacityKey as String] as? Int,
               maximum > 0
            {
                let pct = min(100, max(0, (current * 100) / maximum))
                if let existing = lowestBattery {
                    lowestBattery = min(existing, pct)
                } else {
                    lowestBattery = pct
                }
            }
        }

        return PowerSourceSnapshot(isOnACPower: onAC, batteryPercentage: lowestBattery)
    }
}

/// Reference-counted, power-aware 24h keepalive controller.
/// Releases idle-sleep assertions automatically on low battery (<= threshold) unless an active voice call is running.
public actor PowerKeepaliveController {
    public let lowBatteryThreshold: Int
    private let backend: any SleepAssertionBackend
    private let onStateChange: (@Sendable (KeepaliveStatusSnapshot) -> Void)?

    private var reasonCounts: [KeepaliveReason: Int] = [:]
    private var heldAssertionID: UInt32?
    private var lastPowerSource: PowerSourceSnapshot
    private var currentState: KeepaliveState = .inactive

    public init(
        backend: any SleepAssertionBackend = IOKitSleepAssertionBackend(),
        lowBatteryThreshold: Int = 20,
        onStateChange: (@Sendable (KeepaliveStatusSnapshot) -> Void)? = nil
    ) {
        self.backend = backend
        self.lowBatteryThreshold = min(99, max(1, lowBatteryThreshold))
        self.onStateChange = onStateChange
        self.lastPowerSource = backend.currentPowerSource()
    }

    /// Increments the reference count for `reason` and reconciles the OS sleep assertion.
    @discardableResult
    public func begin(reason: KeepaliveReason) throws -> KeepaliveStatusSnapshot {
        reasonCounts[reason, default: 0] += 1
        return try reconcile(powerSource: backend.currentPowerSource())
    }

    /// Decrements the reference count for `reason` and releases the assertion once no qualifying reason remains.
    @discardableResult
    public func end(reason: KeepaliveReason) throws -> KeepaliveStatusSnapshot {
        if let current = reasonCounts[reason] {
            if current <= 1 {
                reasonCounts.removeValue(forKey: reason)
            } else {
                reasonCounts[reason] = current - 1
            }
        }
        return try reconcile(powerSource: backend.currentPowerSource())
    }

    /// Refreshes power source state (or applies an injected test snapshot) and reconciles keepalive assertion.
    @discardableResult
    public func refreshPowerState(overrideSnapshot: PowerSourceSnapshot? = nil) throws -> KeepaliveStatusSnapshot {
        let source = overrideSnapshot ?? backend.currentPowerSource()
        return try reconcile(powerSource: source)
    }

    /// Idempotently clears all active reasons and releases any held OS sleep assertion (mandatory on daemon shutdown).
    @discardableResult
    public func releaseAll() throws -> KeepaliveStatusSnapshot {
        reasonCounts.removeAll()
        if let assertionID = heldAssertionID {
            try backend.releaseAssertion(id: assertionID)
            heldAssertionID = nil
        }
        return publishIfChanged(newState: .inactive)
    }

    /// Returns the current immutable keepalive status snapshot.
    public func status() -> KeepaliveStatusSnapshot {
        KeepaliveStatusSnapshot(
            state: currentState,
            activeReasons: Set(reasonCounts.keys),
            powerSource: lastPowerSource,
            isHoldingAssertion: heldAssertionID != nil
        )
    }

    // MARK: - Reconciliation

    private func reconcile(powerSource: PowerSourceSnapshot) throws -> KeepaliveStatusSnapshot {
        lastPowerSource = powerSource
        let activeReasons = Set(reasonCounts.keys)

        guard !activeReasons.isEmpty else {
            if let assertionID = heldAssertionID {
                try backend.releaseAssertion(id: assertionID)
                heldAssertionID = nil
            }
            return publishIfChanged(newState: .inactive)
        }

        let isLowBattery = !powerSource.isOnACPower
            && (powerSource.batteryPercentage.map { $0 <= lowBatteryThreshold } ?? false)
        let shouldHold = !isLowBattery || activeReasons.contains(.activeVoiceCall)

        if shouldHold {
            if heldAssertionID == nil {
                let reasonList = activeReasons.map(\.rawValue).sorted().joined(separator: ",")
                let name = "Kith-server keepalive (\(reasonList))"
                heldAssertionID = try backend.createPreventIdleSleepAssertion(name: name)
            }
            return publishIfChanged(newState: .active)
        } else {
            if let assertionID = heldAssertionID {
                try backend.releaseAssertion(id: assertionID)
                heldAssertionID = nil
            }
            return publishIfChanged(newState: .deferredLowBattery)
        }
    }

    private func publishIfChanged(newState: KeepaliveState) -> KeepaliveStatusSnapshot {
        let previous = currentState
        currentState = newState
        let snap = status()
        if previous != newState {
            onStateChange?(snap)
        }
        return snap
    }
}
