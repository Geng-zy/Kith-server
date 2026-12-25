// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import KithCore
import os
import Testing

private final class SpySleepBackend: SleepAssertionBackend, Sendable {
    struct State: Sendable {
        var nextID: UInt32 = 1
        var activeIDs: Set<UInt32> = []
        var power: PowerSourceSnapshot
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(power: PowerSourceSnapshot) {
        self.lock = OSAllocatedUnfairLock(initialState: State(power: power))
    }

    func setPower(_ power: PowerSourceSnapshot) {
        lock.withLock { $0.power = power }
    }

    func activeCount() -> Int {
        lock.withLock { $0.activeIDs.count }
    }

    func createPreventIdleSleepAssertion(name: String) throws -> UInt32 {
        lock.withLock { state in
            let id = state.nextID
            state.nextID += 1
            state.activeIDs.insert(id)
            return id
        }
    }

    func releaseAssertion(id: UInt32) throws {
        lock.withLock { _ = $0.activeIDs.remove(id) }
    }

    func currentPowerSource() -> PowerSourceSnapshot {
        lock.withLock { $0.power }
    }
}

private actor SpyAppNapBackend: AppNapActivityBackend {
    var activeTokens: Set<UUID> = []
    var beginCount = 0
    var endCount = 0

    func beginPreventAppNap(reason: String) -> UUID {
        let token = UUID()
        activeTokens.insert(token)
        beginCount += 1
        return token
    }

    func endPreventAppNap(token: UUID) {
        if activeTokens.remove(token) != nil {
            endCount += 1
        }
    }
}

private final class MockLoginItemBackend: LoginItemServiceBackend, Sendable {
    struct State: Sendable {
        var status: LoginItemRegistrationState = .notRegistered
        var registerCalls = 0
        var unregisterCalls = 0
        var failRegister = false
        var failUnregister = false
        var requiresApprovalOnRegister = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func configure(_ mutate: @Sendable (inout State) -> Void) {
        lock.withLock { mutate(&$0) }
    }

    func snapshot() -> State {
        lock.withLock { $0 }
    }

    func currentStatus() -> LoginItemRegistrationState {
        lock.withLock { $0.status }
    }

    func register() throws {
        try lock.withLock { state in
            state.registerCalls += 1
            if state.failRegister {
                throw KithDomainError(
                    code: .subprocessFailed,
                    userFacingSummaryKey: "error.login_item.register_failed",
                    diagnosticDetail: "Simulated register error."
                )
            }
            state.status = state.requiresApprovalOnRegister ? .requiresApproval : .enabled
        }
    }

    func unregister() throws {
        try lock.withLock { state in
            state.unregisterCalls += 1
            if state.failUnregister {
                throw KithDomainError(
                    code: .subprocessFailed,
                    userFacingSummaryKey: "error.login_item.unregister_failed",
                    diagnosticDetail: "Simulated unregister error."
                )
            }
            state.status = .notRegistered
        }
    }
}

@Suite("App Nap Suppression & SMAppService LoginItemController")
struct KeepaliveAndLoginItemTests {
    @Test("PowerKeepaliveController synchronizes App Nap token with IOPMAssertion across active, low-battery, and releaseAll")
    func appNapLifecycleMatchesSleepAssertion() async throws {
        let sleep = SpySleepBackend(power: PowerSourceSnapshot(isOnACPower: true, batteryPercentage: nil))
        let appNap = SpyAppNapBackend()
        let controller = PowerKeepaliveController(backend: sleep, appNapBackend: appNap, lowBatteryThreshold: 20)

        let active = try await controller.begin(reason: .unattendedDaemon)
        #expect(active.isHoldingAssertion == true)
        #expect(active.isAppNapDisabled == true)
        #expect(sleep.activeCount() == 1)
        #expect(await appNap.activeTokens.count == 1)

        // Low battery defers both IOKit assertion and App Nap token simultaneously.
        sleep.setPower(PowerSourceSnapshot(isOnACPower: false, batteryPercentage: 10))
        let deferred = try await controller.refreshPowerState()
        #expect(deferred.state == .deferredLowBattery)
        #expect(deferred.isHoldingAssertion == false)
        #expect(deferred.isAppNapDisabled == false)
        #expect(sleep.activeCount() == 0)
        #expect(await appNap.activeTokens.isEmpty)

        // AC restored re-acquires both without leaking tokens.
        sleep.setPower(PowerSourceSnapshot(isOnACPower: true, batteryPercentage: 25))
        let restored = try await controller.refreshPowerState()
        #expect(restored.isHoldingAssertion == true)
        #expect(restored.isAppNapDisabled == true)
        #expect(await appNap.activeTokens.count == 1)

        // releaseAll clears both cleanly and is idempotent.
        let cleared = try await controller.releaseAll()
        #expect(cleared.isHoldingAssertion == false)
        #expect(cleared.isAppNapDisabled == false)
        #expect(await appNap.activeTokens.isEmpty)
        #expect(await appNap.beginCount == 2)
        #expect(await appNap.endCount == 2)
    }

    @Test("ProcessInfoAppNapBackend smoke test acquires and releases a real macOS ProcessInfo activity token")
    func realProcessInfoAppNapSmokeTest() async {
        let backend = ProcessInfoAppNapBackend()
        let token = await backend.beginPreventAppNap(reason: "Kith-server Step B App Nap Smoke Test")
        #expect(await backend.activeTokenCount() == 1)
        await backend.endPreventAppNap(token: token)
        #expect(await backend.activeTokenCount() == 0)
        // Idempotent second end must be a safe no-op.
        await backend.endPreventAppNap(token: token)
        #expect(await backend.activeTokenCount() == 0)
    }

    @Test("LoginItemController handles all registration states, idempotent setEnabled, and error propagation")
    func loginItemStateTransitionsAndErrors() throws {
        let mock = MockLoginItemBackend()
        let controller = LoginItemController(backend: mock)

        #expect(controller.status() == .notRegistered)
        #expect(controller.isEnabled == false)

        // Idempotent disable when already notRegistered does not call backend.unregister().
        #expect(try controller.setEnabled(false) == .notRegistered)
        #expect(mock.snapshot().unregisterCalls == 0)

        // Register transitions to .enabled; repeated setEnabled(true) is idempotent.
        #expect(try controller.setEnabled(true) == .enabled)
        #expect(controller.isEnabled == true)
        #expect(try controller.setEnabled(true) == .enabled)
        #expect(mock.snapshot().registerCalls == 1)

        // Unregister transitions back to .notRegistered.
        #expect(try controller.setEnabled(false) == .notRegistered)
        #expect(controller.isEnabled == false)
        #expect(mock.snapshot().unregisterCalls == 1)

        // Requires-approval state and notFound status pass through accurately.
        mock.configure { $0.requiresApprovalOnRegister = true }
        #expect(try controller.register() == .requiresApproval)
        #expect(controller.isEnabled == false)

        mock.configure { $0.status = .notFound }
        #expect(controller.status() == .notFound)

        // Error propagation on register / unregister failure.
        mock.configure {
            $0.status = .notRegistered
            $0.failRegister = true
        }
        #expect(throws: KithDomainError.self) {
            _ = try controller.register()
        }

        mock.configure {
            $0.status = .enabled
            $0.failUnregister = true
        }
        #expect(throws: KithDomainError.self) {
            _ = try controller.unregister()
        }
    }
}
