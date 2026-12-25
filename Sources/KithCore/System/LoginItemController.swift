// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import ServiceManagement

/// Normalized registration status of the desktop host login item (`SMAppService.mainApp`).
public enum LoginItemRegistrationState: String, Sendable, Equatable, Codable {
    case enabled
    case notRegistered
    case requiresApproval
    case notFound
}

/// Testable abstraction over macOS `SMAppService.mainApp` login item management.
/// Note: Kith strictly uses `SMAppService.mainApp` and NEVER registers `SMAppService.daemon`.
public protocol LoginItemServiceBackend: Sendable {
    func currentStatus() -> LoginItemRegistrationState
    func register() throws
    func unregister() throws
}

/// Production macOS backend backed exclusively by `ServiceManagement.SMAppService.mainApp`.
public struct MainAppLoginItemBackend: LoginItemServiceBackend, Sendable {
    public init() {}

    public func currentStatus() -> LoginItemRegistrationState {
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .notRegistered
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        @unknown default:
            return .notFound
        }
    }

    public func register() throws {
        do {
            try SMAppService.mainApp.register()
        } catch {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.login_item.register_failed",
                diagnosticDetail: "SMAppService.mainApp.register() failed: \(error.localizedDescription)"
            )
        }
    }

    public func unregister() throws {
        do {
            try SMAppService.mainApp.unregister()
        } catch {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.login_item.unregister_failed",
                diagnosticDetail: "SMAppService.mainApp.unregister() failed: \(error.localizedDescription)"
            )
        }
    }
}

/// Manages launch-at-login registration for the Kith menu-bar host application via `SMAppService.mainApp`.
public struct LoginItemController: Sendable {
    private let backend: any LoginItemServiceBackend

    public init(backend: any LoginItemServiceBackend = MainAppLoginItemBackend()) {
        self.backend = backend
    }

    /// Reads the current OS login item status (`enabled`, `notRegistered`, `requiresApproval`, or `notFound`).
    public func status() -> LoginItemRegistrationState {
        backend.currentStatus()
    }

    /// Convenience flag indicating whether launch-at-login is actively enabled.
    public var isEnabled: Bool {
        backend.currentStatus() == .enabled
    }

    /// Registers the main app as a user login item and returns the refreshed status.
    @discardableResult
    public func register() throws -> LoginItemRegistrationState {
        try backend.register()
        return backend.currentStatus()
    }

    /// Unregisters the main app from user login items and returns the refreshed status.
    @discardableResult
    public func unregister() throws -> LoginItemRegistrationState {
        try backend.unregister()
        return backend.currentStatus()
    }

    /// Idempotently aligns login item registration with `enabled`.
    @discardableResult
    public func setEnabled(_ enabled: Bool) throws -> LoginItemRegistrationState {
        let current = backend.currentStatus()
        if enabled {
            if current == .enabled {
                return current
            }
            return try register()
        } else {
            if current == .notRegistered || current == .notFound {
                return current
            }
            return try unregister()
        }
    }
}
