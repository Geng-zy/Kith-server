// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Current incognito mode status returned by `IncognitoController`.
public enum IncognitoStatus: Sendable, Equatable {
    case inactive
    case active(since: Date, lastActivityAt: Date)
    case autoExitedAfterIdle(exitedAt: Date)
}

/// Per-character incognito mode controller with deterministic 2-hour idle auto-exit.
/// While active, turns skip memory encoding and personality evolution counters;
/// once idle for `>= idleTimeoutSeconds`, automatically exits and notifies the caller once.
public actor IncognitoController {
    public static let defaultIdleTimeoutSeconds: TimeInterval = 7200

    private struct Session {
        let startedAt: Date
        var lastActivityAt: Date
    }

    public let idleTimeoutSeconds: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private var sessions: [String: Session] = [:]

    public init(
        idleTimeoutSeconds: TimeInterval = defaultIdleTimeoutSeconds,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.idleTimeoutSeconds = max(1, idleTimeoutSeconds)
        self.nowProvider = nowProvider
    }

    /// Enables incognito mode for `characterID` and records the initial activity timestamp.
    @discardableResult
    public func enter(characterID: String) -> IncognitoStatus {
        let now = nowProvider()
        let session = Session(startedAt: now, lastActivityAt: now)
        sessions[characterID] = session
        return .active(since: session.startedAt, lastActivityAt: session.lastActivityAt)
    }

    /// Manually exits incognito mode for `characterID`.
    public func exit(characterID: String) {
        sessions.removeValue(forKey: characterID)
    }

    /// Evaluates whether `characterID` is still within the idle window:
    /// - Returns `.inactive` if not in incognito mode;
    /// - Auto-clears and returns `.autoExitedAfterIdle(exitedAt:)` if idle time `>= idleTimeoutSeconds`;
    /// - Refreshes `lastActivityAt` and returns `.active` otherwise.
    public func evaluateAndTouch(characterID: String) -> IncognitoStatus {
        guard var session = sessions[characterID] else {
            return .inactive
        }
        let now = nowProvider()
        if now.timeIntervalSince(session.lastActivityAt) >= idleTimeoutSeconds {
            sessions.removeValue(forKey: characterID)
            return .autoExitedAfterIdle(exitedAt: now)
        }
        session.lastActivityAt = now
        sessions[characterID] = session
        return .active(since: session.startedAt, lastActivityAt: session.lastActivityAt)
    }

    /// Non-mutating status check for UI indicators without refreshing `lastActivityAt`.
    public func peekStatus(characterID: String) -> IncognitoStatus {
        guard let session = sessions[characterID] else { return .inactive }
        let now = nowProvider()
        if now.timeIntervalSince(session.lastActivityAt) >= idleTimeoutSeconds {
            return .autoExitedAfterIdle(exitedAt: now)
        }
        return .active(since: session.startedAt, lastActivityAt: session.lastActivityAt)
    }
}
