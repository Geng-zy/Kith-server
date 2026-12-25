// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import KithContracts

/// Active subsystem reason requesting idle-sleep prevention and App Nap suppression.
public enum KeepaliveReason: String, Sendable, Hashable, Codable {
    case activeVoiceCall
    case heavyMultimodalTask
    case unattendedDaemon
}

/// Real-time AC/battery power snapshot. Desktop Macs without a battery report `isOnACPower == true` and
/// `batteryPercentage == nil`.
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
    public let isAppNapDisabled: Bool

    public init(
        state: KeepaliveState,
        activeReasons: Set<KeepaliveReason>,
        powerSource: PowerSourceSnapshot,
        isHoldingAssertion: Bool,
        isAppNapDisabled: Bool = false,
    ) {
        self.state = state
        self.activeReasons = activeReasons
        self.powerSource = powerSource
        self.isHoldingAssertion = isHoldingAssertion
        self.isAppNapDisabled = isAppNapDisabled
    }
}

/// Low-level OS sleep assertion & power source backend (real IOKit in production, mockable in unit tests).
public protocol SleepAssertionBackend: Sendable {
    func createPreventIdleSleepAssertion(name: String) throws -> UInt32
    func releaseAssertion(id: UInt32) throws
    func currentPowerSource() -> PowerSourceSnapshot
}

/// Low-level App Nap suppression backend (`ProcessInfo.beginActivity` in production, mockable in unit tests).
public protocol AppNapActivityBackend: Sendable {
    func beginPreventAppNap(reason: String) async -> UUID
    func endPreventAppNap(token: UUID) async
}

/// Production macOS App Nap suppression actor wrapping `ProcessInfo.processInfo.beginActivity` / `endActivity`.
public actor ProcessInfoAppNapBackend: AppNapActivityBackend {
    private var activities: [UUID: any NSObjectProtocol] = [:]

    public init() {}

    public func beginPreventAppNap(reason: String) -> UUID {
        let token = UUID()
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: reason,
        )
        activities[token] = activity
        return token
    }

    public func endPreventAppNap(token: UUID) {
        guard let activity = activities.removeValue(forKey: token) else { return }
        ProcessInfo.processInfo.endActivity(activity)
    }

    /// Diagnostic count of active ProcessInfo activity tokens currently held.
    public func activeTokenCount() -> Int {
        activities.count
    }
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
            &assertionID,
        )
        guard status == kIOReturnSuccess else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.power.assertion_create_failed",
                diagnosticDetail: "IOPMAssertionCreateWithName failed with IOReturn \(status).",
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
                diagnosticDetail: "IOPMAssertionRelease failed for id=\(id) with IOReturn \(status).",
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
            guard let description = IOPSGetPowerSourceDescription(info, source)?
                .takeUnretainedValue() as? [String: Any]
            else {
                continue
            }
            if let state = description[kIOPSPowerSourceStateKey as String] as? String {
                if state != kIOPSACPowerValue {
                    onAC = false
                }
            }
            if let current = description[kIOPSCurrentCapacityKey as String] as? Int,
               let maximum = description[kIOPSMaxCapacityKey as String] as? Int,
               maximum > 0 {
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
/// Coordinates both IOKit `IOPMAssertion` and `ProcessInfo` App Nap suppression synchronously,
/// automatically releasing both on low battery (<= threshold) unless an active voice call is running.
public actor PowerKeepaliveController {
    public let lowBatteryThreshold: Int
    private let backend: any SleepAssertionBackend
    private let appNapBackend: any AppNapActivityBackend
    private let onStateChange: (@Sendable (KeepaliveStatusSnapshot) -> Void)?

    private var reasonCounts: [KeepaliveReason: Int] = [:]
    private var heldAssertionID: UInt32?
    private var heldAppNapToken: UUID?
    private var lastPowerSource: PowerSourceSnapshot
    private var currentState: KeepaliveState = .inactive

    public init(
        backend: any SleepAssertionBackend = IOKitSleepAssertionBackend(),
        appNapBackend: any AppNapActivityBackend = ProcessInfoAppNapBackend(),
        lowBatteryThreshold: Int = 20,
        onStateChange: (@Sendable (KeepaliveStatusSnapshot) -> Void)? = nil,
    ) {
        self.backend = backend
        self.appNapBackend = appNapBackend
        self.lowBatteryThreshold = min(99, max(1, lowBatteryThreshold))
        self.onStateChange = onStateChange
        lastPowerSource = backend.currentPowerSource()
    }

    /// Increments the reference count for `reason` and reconciles the OS sleep assertion + App Nap token.
    @discardableResult
    public func begin(reason: KeepaliveReason) async throws -> KeepaliveStatusSnapshot {
        reasonCounts[reason, default: 0] += 1
        return try await reconcile(powerSource: backend.currentPowerSource())
    }

    /// Decrements the reference count for `reason` and releases assertions once no qualifying reason remains.
    @discardableResult
    public func end(reason: KeepaliveReason) async throws -> KeepaliveStatusSnapshot {
        if let current = reasonCounts[reason] {
            if current <= 1 {
                reasonCounts.removeValue(forKey: reason)
            } else {
                reasonCounts[reason] = current - 1
            }
        }
        return try await reconcile(powerSource: backend.currentPowerSource())
    }

    /// Refreshes power source state (or applies an injected test snapshot) and reconciles keepalive assertions.
    @discardableResult
    public func refreshPowerState(
        overrideSnapshot: PowerSourceSnapshot? = nil,
    ) async throws -> KeepaliveStatusSnapshot {
        let source = overrideSnapshot ?? backend.currentPowerSource()
        return try await reconcile(powerSource: source)
    }

    /// Idempotently clears all active reasons and releases both OS sleep assertion and App Nap token.
    @discardableResult
    public func releaseAll() async throws -> KeepaliveStatusSnapshot {
        reasonCounts.removeAll()
        try await releaseHeldResources()
        return publishIfChanged(newState: .inactive)
    }

    /// Returns the current immutable keepalive status snapshot.
    public func status() -> KeepaliveStatusSnapshot {
        KeepaliveStatusSnapshot(
            state: currentState,
            activeReasons: Set(reasonCounts.keys),
            powerSource: lastPowerSource,
            isHoldingAssertion: heldAssertionID != nil,
            isAppNapDisabled: heldAppNapToken != nil,
        )
    }

    // MARK: - Reconciliation

    private func reconcile(powerSource: PowerSourceSnapshot) async throws -> KeepaliveStatusSnapshot {
        lastPowerSource = powerSource
        let activeReasons = Set(reasonCounts.keys)

        guard !activeReasons.isEmpty else {
            try await releaseHeldResources()
            return publishIfChanged(newState: .inactive)
        }

        if shouldHoldAssertions(activeReasons: activeReasons, powerSource: powerSource) {
            let reasonList = activeReasons.map(\.rawValue).sorted().joined(separator: ",")
            let name = "Kith-server keepalive (\(reasonList))"
            if heldAssertionID == nil {
                heldAssertionID = try backend.createPreventIdleSleepAssertion(name: name)
            }
            if heldAppNapToken == nil {
                let token = await appNapBackend.beginPreventAppNap(reason: name)
                // Reentrancy guard: if another call released or deferred during await, immediately release token.
                let stillNeedsHold = shouldHoldAssertions(
                    activeReasons: Set(reasonCounts.keys),
                    powerSource: lastPowerSource,
                )
                if stillNeedsHold, heldAppNapToken == nil, heldAssertionID != nil {
                    heldAppNapToken = token
                } else {
                    await appNapBackend.endPreventAppNap(token: token)
                }
            }
            return publishIfChanged(newState: heldAssertionID != nil ? .active : currentState)
        } else {
            try await releaseHeldResources()
            return publishIfChanged(newState: .deferredLowBattery)
        }
    }

    private func shouldHoldAssertions(
        activeReasons: Set<KeepaliveReason>,
        powerSource: PowerSourceSnapshot,
    ) -> Bool {
        guard !activeReasons.isEmpty else { return false }
        let isLowBattery = !powerSource.isOnACPower
            && (powerSource.batteryPercentage.map { $0 <= lowBatteryThreshold } ?? false)
        return !isLowBattery || activeReasons.contains(.activeVoiceCall)
    }

    private func releaseHeldResources() async throws {
        if let token = heldAppNapToken {
            heldAppNapToken = nil
            await appNapBackend.endPreventAppNap(token: token)
        }
        if let assertionID = heldAssertionID {
            heldAssertionID = nil
            try backend.releaseAssertion(id: assertionID)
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
