// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Equal OneBot v11 / Milky channel adapter implementing `ChannelAdapter`.
/// Enforces Bearer-header-only authentication, SSRF endpoint checks, monotonic connection generations,
/// `.wrongAccount` reconnect freeze, At-most-once outbox delivery, and graceful forward/recall degradation.
public actor OneBotChannelAdapter: ChannelAdapter {
    public nonisolated let id: String
    public nonisolated let caps: ChannelCaps

    public static let defaultCaps = ChannelCaps(
        supportsQuote: true,
        supportsRecall: true,
        supportsEdit: false,
        supportsTypingIndicator: false,
        supportsVoiceMessage: true,
        supportsImage: true,
        supportsVideo: true,
        supportsFile: true,
        supportsMergedForward: true,
        supportsPoke: true,
        supportsMention: true,
        maxTextUTF16Length: 4500,
    )

    enum ActionFailure: Error {
        case disconnected
        case timedOut
    }

    let config: OneBotAdapterConfig
    let wsTransport: any ChannelWebSocketTransport
    let httpTransport: (any ChannelHTTPTransport)?
    let hostResolver: any HostResolver
    let outbox: ChannelOutboxCoordinator
    let deduplicator: InboundEventDeduplicator
    let backlogGuard: ReconnectBacklogGuard
    let clock: @Sendable () -> Date
    let sleepHandler: @Sendable (TimeInterval) async throws -> Void

    var generationGuard = ConnectionGenerationGuard()
    var activeSession: (any ChannelWebSocketSession)?
    var eventHandler: (@Sendable (ChannelEvent) async -> Void)?
    var connectionState: ChannelConnectionState = .disconnected
    var reconnectFrozen = false
    var isStopped = true
    var nextEchoCounter: UInt64 = 0
    var pendingActions: [String: CheckedContinuation<OneBotActionResponse, Error>] = [:]
    var quoteCache = OneBotQuoteCache()
    var sessionLoopTask: Task<Void, Never>?
    var inboundProcessingTail: Task<Void, Never>?

    public init(
        config: OneBotAdapterConfig,
        wsTransport: any ChannelWebSocketTransport = URLSessionChannelTransport(),
        httpTransport: (any ChannelHTTPTransport)? = nil,
        hostResolver: any HostResolver = SystemDNSResolver(),
        outbox: ChannelOutboxCoordinator = ChannelOutboxCoordinator(),
        deduplicator: InboundEventDeduplicator = InboundEventDeduplicator(),
        backlogGuard: ReconnectBacklogGuard = ReconnectBacklogGuard(),
        clock: @escaping @Sendable () -> Date = { Date() },
        sleepHandler: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        },
    ) {
        id = config.adapterID
        caps = Self.defaultCaps
        self.config = config
        self.wsTransport = wsTransport
        self.httpTransport = httpTransport
        self.hostResolver = hostResolver
        self.outbox = outbox
        self.deduplicator = deduplicator
        self.backlogGuard = backlogGuard
        self.clock = clock
        self.sleepHandler = sleepHandler
    }

    /// Returns current observable connection state.
    public func currentState() -> ChannelConnectionState {
        connectionState
    }

    /// Validates endpoint/auth policy, dials the initial session, and starts the inbound/reconnect loop.
    public func start(eventHandler: @escaping @Sendable (ChannelEvent) async -> Void) async throws {
        try await validateConnectionConfig()
        sessionLoopTask?.cancel()
        inboundProcessingTail?.cancel()
        self.eventHandler = eventHandler
        isStopped = false
        reconnectFrozen = false

        let generation = generationGuard.beginNewGeneration()
        await transitionState(.connecting)
        let session = try await establishSession()
        guard !isStopped, !reconnectFrozen, generationGuard.isCurrent(generation) else {
            await session.close(code: 1000, reason: "superseded")
            return
        }
        activeSession = session
        await transitionState(.connected)
        sessionLoopTask = Task { [weak self] in
            await self?.runSessionLifecycle(initialSession: session, initialGeneration: generation)
        }
    }

    /// Gracefully stops the adapter, closes active sockets, and fails any pending in-flight echoes.
    public func stop() async {
        isStopped = true
        _ = generationGuard.beginNewGeneration()
        sessionLoopTask?.cancel()
        sessionLoopTask = nil
        inboundProcessingTail?.cancel()
        inboundProcessingTail = nil
        failAllPendingActions(error: ActionFailure.disconnected)
        if let session = activeSession {
            activeSession = nil
            await session.close(code: 1000, reason: "adapter_stopped")
        }
        if !reconnectFrozen {
            await transitionState(.disconnected)
        }
    }

    /// Detects macOS sleep/wake wall-clock jumps and actively probes the WebSocket session with ping.
    public func probeHeartbeatIfNeeded(
        previousWall: Date,
        currentWall: Date,
        monotonicElapsed: TimeInterval,
    ) async {
        guard !isStopped, !reconnectFrozen, ConnectionGenerationGuard.detectSleepWakeJump(
            previousWall: previousWall,
            currentWall: currentWall,
            monotonicElapsed: monotonicElapsed,
        ) else { return }

        let generation = generationGuard.currentGeneration
        guard let session = activeSession else { return }
        do {
            try await session.sendPing()
        } catch {
            guard generationGuard.isCurrent(generation), !isStopped, !reconnectFrozen else { return }
            activeSession = nil
            failAllPendingActions(error: ActionFailure.disconnected)
            await session.close(code: 1006, reason: "sleep_wake_ping_failed")
        }
    }

    // MARK: - Connection & Reconnect Lifecycle

    private func validateConnectionConfig() async throws {
        guard case let .forward(url, allowLoopback) = config.mode else { return }
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems {
            let forbidden = items.contains { item in
                let key = item.name.lowercased()
                return key == "access_token" || key == "token"
            }
            if forbidden {
                throw KithDomainError(
                    code: .invalidContractFormat,
                    userFacingSummaryKey: "channel.error.invalid_onebot_config",
                    diagnosticDetail: "OneBot access token must be sent in Authorization Bearer header, not URL query.",
                )
            }
        }
        try await ChannelEndpointValidator.validate(url, allowLoopback: allowLoopback, resolver: hostResolver)
    }

    private func establishSession() async throws -> any ChannelWebSocketSession {
        let token = try await resolveBearerToken()
        switch config.mode {
        case let .forward(endpointURL, allowLoopback):
            var request = URLRequest(url: endpointURL)
            if let token {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            return try await wsTransport.connect(request: request, allowLoopback: allowLoopback)
        case let .reverse(acceptor):
            return try await acceptor.acceptAuthenticatedSession(expectedBearerToken: token)
        }
    }

    private func resolveBearerToken() async throws -> String? {
        guard let provider = config.accessTokenProvider, let raw = try await provider() else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func runSessionLifecycle(
        initialSession: any ChannelWebSocketSession,
        initialGeneration: UInt64,
    ) async {
        var session: (any ChannelWebSocketSession)? = initialSession
        var generation = initialGeneration
        var attempt = 0

        while !isStopped, !reconnectFrozen, !Task.isCancelled {
            if let current = session {
                await consumeReceiveStream(of: current, generation: generation)
                if generationGuard.isCurrent(generation) {
                    activeSession = nil
                    failAllPendingActions(error: ActionFailure.disconnected)
                }
                session = nil
            }

            guard !isStopped, !reconnectFrozen, !Task.isCancelled else { break }
            attempt += 1
            if let maxAttempts = config.backoff.maxReconnectAttempts, attempt > maxAttempts {
                await transitionState(.disconnected)
                break
            }

            await transitionState(.reconnecting(attempt: attempt))
            do {
                try await sleepHandler(config.backoff.delay(forAttempt: attempt))
            } catch {
                break
            }
            guard !isStopped, !reconnectFrozen, !Task.isCancelled else { break }

            let nextGen = generationGuard.beginNewGeneration()
            do {
                let reconnected = try await establishSession()
                guard !isStopped, !reconnectFrozen, generationGuard.isCurrent(nextGen) else {
                    await reconnected.close(code: 1000, reason: "superseded")
                    break
                }
                activeSession = reconnected
                session = reconnected
                generation = nextGen
                attempt = 0
                await backlogGuard.markReconnected(adapterID: id, at: clock())
                await transitionState(.connected)
            } catch {
                // Retry with exponential backoff on next iteration.
            }
        }
    }

    private func consumeReceiveStream(of session: any ChannelWebSocketSession, generation: UInt64) async {
        let stream = session.receiveStream()
        do {
            for try await frame in stream {
                guard generationGuard.isCurrent(generation), !isStopped, !reconnectFrozen else { break }
                await handleInboundWebSocketFrame(frame, generation: generation)
            }
        } catch {
            // Stream termination handled by outer lifecycle loop after generation verification.
        }
    }

    func enforceAccountGate(actualSelfID: String, generation: UInt64) async -> Bool {
        guard !config.expectedAccountID.isEmpty, !actualSelfID.isEmpty, actualSelfID != config.expectedAccountID else {
            return false
        }
        guard generationGuard.isCurrent(generation), !reconnectFrozen else { return true }
        reconnectFrozen = true
        _ = generationGuard.beginNewGeneration()
        inboundProcessingTail?.cancel()
        inboundProcessingTail = nil
        failAllPendingActions(error: ActionFailure.disconnected)
        if let session = activeSession {
            activeSession = nil
            await session.close(code: 4001, reason: "wrong_account")
        }
        await transitionState(.wrongAccount(expectedAccountID: config.expectedAccountID, actualAccountID: actualSelfID))
        return true
    }

    func transitionState(_ newState: ChannelConnectionState) async {
        connectionState = newState
        await emitEvent(.connectionStateChanged(adapterID: id, state: newState, timestamp: clock()))
    }

    func emitEvent(_ event: ChannelEvent) async {
        if let handler = eventHandler {
            await handler(event)
        }
    }
}
