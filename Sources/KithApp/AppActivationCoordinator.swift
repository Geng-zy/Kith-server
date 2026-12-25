// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import AppKit
import Foundation
import KithContracts
import KithCore
import ServiceManagement

/// Activation policy states for the dual-form macOS menu-bar host (`KithApp`).
public enum AppActivationPolicyKind: String, Sendable, Equatable, Codable {
    case regular
    case accessory
}

/// Login-item registration status mapped from `SMAppService.mainApp`.
public enum LoginItemRegistrationState: String, Sendable, Equatable, Codable {
    case notRegistered
    case enabled
    case requiresApproval
    case unavailable
}

/// Testable abstraction over `SMAppService.mainApp` (no `SMAppService.daemon`, no XPC).
public protocol LoginItemServiceBackend: Sendable {
    func currentStatus() -> LoginItemRegistrationState
    func register() throws
    func unregister() throws
}

/// Production `SMAppService.mainApp` backend for launching the menu-bar host at login.
public struct SMMainAppLoginItemBackend: LoginItemServiceBackend, Sendable {
    public init() {}

    public func currentStatus() -> LoginItemRegistrationState {
        switch SMAppService.mainApp.status {
        case .notRegistered:
            return .notRegistered
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .unavailable
        @unknown default:
            return .unavailable
        }
    }

    public func register() throws {
        try SMAppService.mainApp.register()
    }

    public func unregister() throws {
        try SMAppService.mainApp.unregister()
    }
}

/// Testable abstraction over `NSApplication.setActivationPolicy(_:)`.
public protocol ActivationPolicyBackend: Sendable {
    func apply(policy: AppActivationPolicyKind) async
}

/// Production `AppKit` activation-policy applier executed on `MainActor`.
public struct NSApplicationActivationPolicyBackend: ActivationPolicyBackend, Sendable {
    public init() {}

    @MainActor
    public func apply(policy: AppActivationPolicyKind) async {
        let nsPolicy: NSApplication.ActivationPolicy = (policy == .regular) ? .regular : .accessory
        NSApplication.shared.setActivationPolicy(nsPolicy)
        if policy == .regular {
            NSApplication.shared.activate()
        }
    }
}

/// Coordinates dual-form macOS activation policy (`windowCount > 0 ? .regular : .accessory`)
/// and `SMAppService.mainApp` launch-at-login registration for `KithApp`.
public actor AppActivationCoordinator {
    private let loginBackend: any LoginItemServiceBackend
    private let policyBackend: any ActivationPolicyBackend
    private var openWindowIDs: Set<String> = []
    private var currentPolicy: AppActivationPolicyKind = .accessory

    public init(
        loginBackend: any LoginItemServiceBackend = SMMainAppLoginItemBackend(),
        policyBackend: any ActivationPolicyBackend = NSApplicationActivationPolicyBackend()
    ) {
        self.loginBackend = loginBackend
        self.policyBackend = policyBackend
    }

    public func activationPolicy() -> AppActivationPolicyKind {
        currentPolicy
    }

    public func openWindowCount() -> Int {
        openWindowIDs.count
    }

    /// Registers an open primary window and transitions the app into `.regular` dock/window mode.
    @discardableResult
    public func windowDidOpen(id: String) async -> AppActivationPolicyKind {
        openWindowIDs.insert(id)
        return await reconcilePolicy()
    }

    /// Unregisters a closed window and transitions to `.accessory` menu-bar-only mode once all windows close.
    @discardableResult
    public func windowDidClose(id: String) async -> AppActivationPolicyKind {
        openWindowIDs.remove(id)
        return await reconcilePolicy()
    }

    public func loginItemStatus() -> LoginItemRegistrationState {
        loginBackend.currentStatus()
    }

    public func setLaunchAtLogin(enabled: Bool) throws -> LoginItemRegistrationState {
        if enabled {
            try loginBackend.register()
        } else {
            try loginBackend.unregister()
        }
        return loginBackend.currentStatus()
    }

    private func reconcilePolicy() async -> AppActivationPolicyKind {
        let target: AppActivationPolicyKind = openWindowIDs.isEmpty ? .accessory : .regular
        if target != currentPolicy {
            currentPolicy = target
            await policyBackend.apply(policy: target)
        }
        return currentPolicy
    }
}
