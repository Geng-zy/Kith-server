// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Webhook payload dialect for 24h mobile outage/recovery push alerts.
public enum HealthAlertWebhookStyle: String, Sendable, Equatable, Codable {
    case genericJSON
    case bark
}

/// Configuration for `ChannelHealthAlertMonitor`.
public struct ChannelHealthAlertConfig: Sendable, Equatable {
    public let webhookURL: URL
    public let style: HealthAlertWebhookStyle
    public let allowLoopback: Bool
    public let disconnectThresholdSeconds: TimeInterval
    public let cooldownSeconds: TimeInterval

    public init(
        webhookURL: URL,
        style: HealthAlertWebhookStyle = .genericJSON,
        allowLoopback: Bool = false,
        disconnectThresholdSeconds: TimeInterval = 180,
        cooldownSeconds: TimeInterval = 1800,
    ) {
        self.webhookURL = webhookURL
        self.style = style
        self.allowLoopback = allowLoopback
        self.disconnectThresholdSeconds = max(1, disconnectThresholdSeconds)
        self.cooldownSeconds = max(1, cooldownSeconds)
    }
}

/// Deterministic outcome of evaluating or dispatching a channel health alert.
public enum HealthAlertDispatchResult: Sendable, Equatable {
    case none
    case dispatchedOutageAlert(adapterID: String)
    case dispatchedWrongAccountAlert(adapterID: String)
    case dispatchedRecoveryNotice(adapterID: String)
    case suppressedByCooldown
    case blockedBySSRF
    case failed(reasonCode: String)
}

/// Monitors `ChannelConnectionState` transitions across all IM adapters, pushing SSRF-guarded,
/// strictly redacted webhook alerts on sustained outages or `.wrongAccount` freezes with cooldown
/// anti-storm protection and single-shot recovery notices.
public actor ChannelHealthAlertMonitor {
    private struct AdapterHealthTracker {
        var latestState: ChannelConnectionState = .disconnected
        var disconnectedSince: Date?
        var lastAlertSentAt: Date?
        var hasActiveAlert = false
    }

    private struct GenericWebhookPayload: Encodable {
        let event: String
        let adapterID: String
        let state: String
        let outageSeconds: Int
        let summary: String
        let timestampISO8601: String

        enum CodingKeys: String, CodingKey {
            case event, state, summary
            case adapterID = "adapter_id"
            case outageSeconds = "outage_seconds"
            case timestampISO8601 = "timestamp_iso8601"
        }
    }

    private struct BarkWebhookPayload: Encodable {
        let title: String
        let body: String
        let group: String
        let level: String
    }

    private enum AlertKind {
        case outage(elapsedSeconds: Int)
        case wrongAccount(expected: String, actual: String)
        case recovery
    }

    private let config: ChannelHealthAlertConfig
    private let httpTransport: any ChannelHTTPTransport
    private let hostResolver: any HostResolver
    private let authorizationHeaderProvider: (@Sendable () async throws -> String?)?
    private var trackers: [String: AdapterHealthTracker] = [:]
    private var inFlightAlertAdapters: Set<String> = []

    public init(
        config: ChannelHealthAlertConfig,
        httpTransport: any ChannelHTTPTransport = URLSessionChannelTransport(),
        hostResolver: any HostResolver = SystemDNSResolver(),
        authorizationHeaderProvider: (@Sendable () async throws -> String?)? = nil,
    ) {
        self.config = config
        self.httpTransport = httpTransport
        self.hostResolver = hostResolver
        self.authorizationHeaderProvider = authorizationHeaderProvider
    }

    /// Records a connection state transition for `adapterID` at virtual/wall time `now`
    /// and dispatches an outage, wrong-account, or recovery webhook when thresholds are met.
    public func recordConnectionState(
        adapterID: String,
        state: ChannelConnectionState,
        now: Date = Date(),
    ) async -> HealthAlertDispatchResult {
        var tracker = trackers[adapterID] ?? AdapterHealthTracker()
        tracker.latestState = state

        switch state {
        case let .wrongAccount(expected, actual):
            if tracker.disconnectedSince == nil { tracker.disconnectedSince = now }
            trackers[adapterID] = tracker
            if isInCooldown(tracker: tracker, now: now) {
                return .suppressedByCooldown
            }
            let outcome = await dispatchAlert(
                adapterID: adapterID,
                kind: .wrongAccount(expected: expected, actual: actual),
                now: now,
            )
            if case .dispatchedWrongAccountAlert = outcome {
                var updated = trackers[adapterID] ?? tracker
                updated.lastAlertSentAt = now
                updated.hasActiveAlert = true
                trackers[adapterID] = updated
            }
            return outcome

        case .disconnected, .reconnecting:
            if tracker.disconnectedSince == nil {
                tracker.disconnectedSince = now
            }
            trackers[adapterID] = tracker
            return await evaluateOutageForTracker(adapterID: adapterID, now: now)

        case .connecting:
            trackers[adapterID] = tracker
            return .none

        case .connected:
            let hadActiveAlert = tracker.hasActiveAlert
            tracker.disconnectedSince = nil
            trackers[adapterID] = tracker
            guard hadActiveAlert else { return .none }
            let outcome = await dispatchAlert(adapterID: adapterID, kind: .recovery, now: now)
            if case .dispatchedRecoveryNotice = outcome {
                var updated = trackers[adapterID] ?? tracker
                updated.hasActiveAlert = false
                trackers[adapterID] = updated
            }
            return outcome
        }
    }

    /// Scans all adapters currently experiencing sustained disconnection and dispatches alerts
    /// subject to `disconnectThresholdSeconds` and `cooldownSeconds`.
    public func evaluatePendingOutages(now: Date = Date()) async -> [HealthAlertDispatchResult] {
        let candidateIDs = trackers.keys.sorted().filter { adapterID in
            guard let tracker = trackers[adapterID], tracker.disconnectedSince != nil else { return false }
            if case .wrongAccount = tracker.latestState { return false }
            return tracker.latestState != .connected
        }
        var results: [HealthAlertDispatchResult] = []
        for adapterID in candidateIDs {
            let res = await evaluateOutageForTracker(adapterID: adapterID, now: now)
            results.append(res)
        }
        return results
    }

    // MARK: - Internal Evaluation & SSRF-Guarded Dispatch

    private func evaluateOutageForTracker(adapterID: String, now: Date) async -> HealthAlertDispatchResult {
        guard let tracker = trackers[adapterID], let since = tracker.disconnectedSince else {
            return .none
        }
        let elapsed = now.timeIntervalSince(since)
        guard elapsed >= config.disconnectThresholdSeconds else {
            return .none
        }
        if isInCooldown(tracker: tracker, now: now) {
            return .suppressedByCooldown
        }
        let outcome = await dispatchAlert(
            adapterID: adapterID,
            kind: .outage(elapsedSeconds: Int(elapsed.rounded(.down))),
            now: now,
        )
        if case .dispatchedOutageAlert = outcome {
            var updated = trackers[adapterID] ?? tracker
            updated.lastAlertSentAt = now
            updated.hasActiveAlert = true
            trackers[adapterID] = updated
        }
        return outcome
    }

    private func isInCooldown(tracker: AdapterHealthTracker, now: Date) -> Bool {
        guard let lastSent = tracker.lastAlertSentAt else { return false }
        return now.timeIntervalSince(lastSent) < config.cooldownSeconds
    }

    private func dispatchAlert(
        adapterID: String,
        kind: AlertKind,
        now: Date,
    ) async -> HealthAlertDispatchResult {
        guard !inFlightAlertAdapters.contains(adapterID) else {
            if case .recovery = kind { return .none }
            return .suppressedByCooldown
        }
        inFlightAlertAdapters.insert(adapterID)
        defer { inFlightAlertAdapters.remove(adapterID) }

        do {
            try await ChannelEndpointValidator.validate(
                config.webhookURL,
                allowLoopback: config.allowLoopback,
                resolver: hostResolver,
            )
        } catch let domainErr as KithDomainError where domainErr.code == .securitySSRFBlocked {
            return .blockedBySSRF
        } catch {
            return .failed(reasonCode: "invalid_webhook_url")
        }

        let body: Data
        do {
            body = try encodeRedactedPayload(adapterID: adapterID, kind: kind, now: now)
        } catch {
            return .failed(reasonCode: "webhook_encode_failed")
        }

        var request = URLRequest(url: config.webhookURL)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let authProvider = authorizationHeaderProvider {
            do {
                if let auth = try await authProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !auth.isEmpty {
                    request.setValue(auth, forHTTPHeaderField: "Authorization")
                }
            } catch {
                return .failed(reasonCode: "webhook_auth_unavailable")
            }
        }
        request.httpBody = body

        do {
            let (response, _) = try await httpTransport.data(for: request, allowLoopback: config.allowLoopback)
            guard (200 ... 299).contains(response.statusCode) else {
                return .failed(reasonCode: "webhook_http_\(response.statusCode)")
            }
            switch kind {
            case .outage: return .dispatchedOutageAlert(adapterID: adapterID)
            case .wrongAccount: return .dispatchedWrongAccountAlert(adapterID: adapterID)
            case .recovery: return .dispatchedRecoveryNotice(adapterID: adapterID)
            }
        } catch {
            return .failed(reasonCode: "webhook_transport_failed")
        }
    }

    private func encodeRedactedPayload(adapterID: String, kind: AlertKind, now: Date) throws -> Data {
        let safeAdapterID = LogRedactor.redact(adapterID)
        let (event, stateName, outageSec, title, summary, barkLevel): (String, String, Int, String, String, String)
        switch kind {
        case let .outage(elapsed):
            event = "channel_outage"
            stateName = "disconnected"
            outageSec = max(0, elapsed)
            title = "Kith Channel Outage: \(safeAdapterID)"
            summary = LogRedactor.redact("Adapter \(safeAdapterID) disconnected for \(outageSec)s.")
            barkLevel = "timeSensitive"
        case let .wrongAccount(expected, actual):
            event = "channel_wrong_account"
            stateName = "wrong_account"
            outageSec = 0
            title = "Kith Account Mismatch: \(safeAdapterID)"
            let rawSummary = "Adapter \(safeAdapterID) frozen: expected \(expected), got \(actual)."
            summary = LogRedactor.redact(rawSummary)
            barkLevel = "timeSensitive"
        case .recovery:
            event = "channel_recovered"
            stateName = "connected"
            outageSec = 0
            title = "Kith Channel Recovered: \(safeAdapterID)"
            summary = LogRedactor.redact("Adapter \(safeAdapterID) reconnected and healthy.")
            barkLevel = "active"
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        switch config.style {
        case .genericJSON:
            let iso = ISO8601DateFormatter().string(from: now)
            return try encoder.encode(GenericWebhookPayload(
                event: event,
                adapterID: safeAdapterID,
                state: stateName,
                outageSeconds: outageSec,
                summary: summary,
                timestampISO8601: iso,
            ))
        case .bark:
            return try encoder.encode(BarkWebhookPayload(
                title: LogRedactor.redact(title),
                body: summary,
                group: "Kith",
                level: barkLevel,
            ))
        }
    }
}
