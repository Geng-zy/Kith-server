// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Equal Telegram Bot API channel adapter driven 100% by zero-public-exposure `getUpdates` Long-Polling.
/// Enforces SSRF validation, strict Bot Token zero-leak redaction, `getMe` account freeze,
/// single-generation polling, atomic post-dispatch offset commits, and At-most-once outbox sends.
public actor TelegramChannelAdapter: ChannelAdapter {
    public nonisolated let id: String
    public nonisolated let caps: ChannelCaps

    public static let defaultCaps = ChannelCaps(
        supportsQuote: true,
        supportsRecall: true,
        supportsEdit: false,
        supportsTypingIndicator: true,
        supportsVoiceMessage: true,
        supportsImage: true,
        supportsVideo: true,
        supportsFile: true,
        supportsMergedForward: false,
        supportsPoke: false,
        supportsMention: true,
        maxTextUTF16Length: TelegramCodec.maxTextUTF16Length,
    )

    let config: TelegramAdapterConfig
    let httpTransport: any ChannelHTTPTransport
    let hostResolver: any HostResolver
    let offsetStore: any TelegramOffsetStore
    let outbox: ChannelOutboxCoordinator
    let deduplicator: InboundEventDeduplicator
    let backlogGuard: ReconnectBacklogGuard
    let clock: @Sendable () -> Date
    let sleepHandler: @Sendable (TimeInterval) async throws -> Void

    var generationGuard = ConnectionGenerationGuard()
    var eventHandler: (@Sendable (ChannelEvent) async -> Void)?
    var connectionState: ChannelConnectionState = .disconnected
    var reconnectFrozen = false
    var isStopped = true
    var activeBotToken = ""
    var botUserID: Int64?
    var botUsername: String?
    var lastSanitizedError: String?
    var pollTask: Task<Void, Never>?

    public init(
        config: TelegramAdapterConfig,
        httpTransport: any ChannelHTTPTransport = URLSessionChannelTransport(),
        hostResolver: any HostResolver = SystemDNSResolver(),
        offsetStore: any TelegramOffsetStore = InMemoryTelegramOffsetStore(),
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
        self.httpTransport = httpTransport
        self.hostResolver = hostResolver
        self.offsetStore = offsetStore
        self.outbox = outbox
        self.deduplicator = deduplicator
        self.backlogGuard = backlogGuard
        self.clock = clock
        self.sleepHandler = sleepHandler
    }

    public func currentState() -> ChannelConnectionState {
        connectionState
    }

    /// Returns the most recent redacted error diagnostic (guaranteed never to contain the Bot Token).
    public func lastErrorDiagnostic() -> String? {
        lastSanitizedError
    }

    /// Validates API endpoint and token, verifies identity via `getMe`, and starts single-generation Long-Polling.
    public func start(eventHandler: @escaping @Sendable (ChannelEvent) async -> Void) async throws {
        try await ChannelEndpointValidator.validate(
            config.apiBaseURL,
            allowLoopback: config.allowLoopback,
            resolver: hostResolver,
        )
        let token = try await loadAndValidateToken()

        pollTask?.cancel()
        pollTask = nil
        self.eventHandler = eventHandler
        activeBotToken = token
        isStopped = false
        reconnectFrozen = false
        lastSanitizedError = nil

        let generation = generationGuard.beginNewGeneration()
        await transitionState(.connecting)

        let profile: TelegramBotProfile
        do {
            profile = try await fetchBotProfile()
        } catch {
            let safeDetail = sanitizeForDiagnostics("Telegram getMe failed: \(error.localizedDescription)")
            lastSanitizedError = safeDetail
            await transitionState(.disconnected)
            throw KithDomainError(
                code: .channelDisconnected,
                userFacingSummaryKey: "channel.error.telegram_auth",
                diagnosticDetail: safeDetail,
            )
        }

        guard generationGuard.isCurrent(generation), !isStopped else { return }
        botUserID = profile.userID
        botUsername = profile.username

        if !config.expectedAccountID.isEmpty, String(profile.userID) != config.expectedAccountID {
            reconnectFrozen = true
            _ = generationGuard.beginNewGeneration()
            await transitionState(.wrongAccount(
                expectedAccountID: config.expectedAccountID,
                actualAccountID: String(profile.userID),
            ))
            return
        }

        await transitionState(.connected)
        pollTask = Task { [weak self] in
            await self?.runLongPollingLoop(generation: generation)
        }
    }

    /// Gracefully stops Long-Polling and invalidates active generation.
    public func stop() async {
        isStopped = true
        _ = generationGuard.beginNewGeneration()
        pollTask?.cancel()
        pollTask = nil
        if !reconnectFrozen {
            await transitionState(.disconnected)
        }
    }

    // MARK: - Single-Generation Long-Polling Loop

    private func runLongPollingLoop(generation: UInt64) async {
        var currentOffset = await loadInitialOffset()
        if currentOffset == nil, config.skipInitialBacklogOnColdStart {
            currentOffset = await skipColdStartBacklog(generation: generation)
        }

        var consecutiveErrors = 0
        while !isStopped, !reconnectFrozen, !Task.isCancelled, generationGuard.isCurrent(generation) {
            let result = await pollOnce(offset: currentOffset)
            guard !isStopped, !reconnectFrozen, !Task.isCancelled, generationGuard.isCurrent(generation) else { break }

            switch result {
            case let .updates(updates):
                if consecutiveErrors > 0 {
                    consecutiveErrors = 0
                    await backlogGuard.markReconnected(adapterID: id, at: clock())
                    await transitionState(.connected)
                }
                for update in updates {
                    guard !isStopped, !reconnectFrozen, !Task.isCancelled, generationGuard.isCurrent(generation) else {
                        return
                    }
                    await processInboundUpdate(update)
                    let nextOffset = update.updateID + 1
                    if currentOffset == nil || nextOffset > (currentOffset ?? Int64.min) {
                        currentOffset = nextOffset
                        await persistOffset(nextOffset)
                    }
                }
            case let .retryableFailure(retryAfterSeconds, safeReason):
                lastSanitizedError = safeReason
                consecutiveErrors += 1
                if let maxErr = config.backoff.maxPollErrorCount, consecutiveErrors >= maxErr {
                    await transitionState(.disconnected)
                    return
                }
                await transitionState(.reconnecting(attempt: consecutiveErrors))
                let delay = retryAfterSeconds.map(TimeInterval.init)
                    ?? config.backoff.delay(forAttempt: consecutiveErrors)
                do {
                    try await sleepHandler(delay)
                } catch {
                    return
                }
            }
        }
    }

    private enum PollStepOutcome {
        case updates([TelegramInboundUpdate])
        case retryableFailure(retryAfterSeconds: Int?, safeReason: String)
    }

    private func pollOnce(offset: Int64?) async -> PollStepOutcome {
        do {
            let body = try TelegramCodec.encodeGetUpdatesJSON(
                offset: offset,
                limit: 100,
                timeoutSeconds: config.longPollTimeoutSeconds,
                allowedUpdates: ["message"],
            )
            let (_, data) = try await postJSONMethod("getUpdates", body: body)
            let decoded = try TelegramCodec.decodeUpdatesResponse(
                data,
                botUsername: botUsername,
                botUserID: botUserID,
                ownerUserIDs: config.ownerUserIDs,
                timeZone: config.timeZone,
            )
            switch decoded {
            case let .success(updates):
                return .updates(updates)
            case let .failure(apiErr):
                let detail = sanitizeForDiagnostics(
                    "Telegram getUpdates API error \(apiErr.errorCode): \(apiErr.description)",
                )
                return .retryableFailure(retryAfterSeconds: apiErr.retryAfterSeconds, safeReason: detail)
            }
        } catch {
            let detail = sanitizeForDiagnostics("Telegram getUpdates failed: \(error.localizedDescription)")
            return .retryableFailure(retryAfterSeconds: nil, safeReason: detail)
        }
    }

    private func processInboundUpdate(_ update: TelegramInboundUpdate) async {
        switch update {
        case .ignored:
            return
        case let .message(decoded):
            let dedup = await deduplicator.checkAndRecord(
                adapterID: id,
                platformMessageID: decoded.message.id,
                eventID: "tg_upd:\(decoded.updateID)",
                now: clock(),
            )
            guard dedup == .unique else { return }
            let backlog = await backlogGuard.evaluate(adapterID: id, message: decoded.message, now: clock())
            guard case .accept = backlog else { return }

            let attachments = await resolvePendingMedia(decoded.pendingMedia)
            let enriched = ChannelMessage(
                id: decoded.message.id,
                channelID: decoded.message.channelID,
                senderID: decoded.message.senderID,
                senderDisplayName: decoded.message.senderDisplayName,
                isFromOwner: decoded.message.isFromOwner,
                text: decoded.message.text,
                attachments: attachments,
                quote: decoded.message.quote,
                mentionedIDs: decoded.message.mentionedIDs,
                timestamp: decoded.message.timestamp,
            )
            await emitEvent(.messageReceived(enriched))
        }
    }

    private func loadInitialOffset() async -> Int64? {
        do {
            return try await offsetStore.loadOffset(for: id)
        } catch {
            lastSanitizedError = sanitizeForDiagnostics("Failed to load Telegram offset: \(error.localizedDescription)")
            return nil
        }
    }

    private func persistOffset(_ nextOffset: Int64) async {
        do {
            try await offsetStore.saveOffset(nextOffset, for: id)
        } catch {
            lastSanitizedError = sanitizeForDiagnostics("Failed to save Telegram offset: \(error.localizedDescription)")
        }
    }

    private func skipColdStartBacklog(generation: UInt64) async -> Int64? {
        guard generationGuard.isCurrent(generation), !isStopped, !reconnectFrozen else { return nil }
        do {
            let body = try TelegramCodec.encodeGetUpdatesJSON(
                offset: -1,
                limit: 1,
                timeoutSeconds: 0,
                allowedUpdates: ["message"],
            )
            let (_, data) = try await postJSONMethod("getUpdates", body: body)
            let decoded = try TelegramCodec.decodeUpdatesResponse(data, timeZone: config.timeZone)
            if case let .success(updates) = decoded, let latest = updates.map(\.updateID).max() {
                let nextOffset = latest + 1
                await persistOffset(nextOffset)
                return nextOffset
            }
        } catch {
            lastSanitizedError = sanitizeForDiagnostics("Cold-start backlog skip failed: \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: - Auth, Sanitization & State Helpers

    private func loadAndValidateToken() async throws -> String {
        let raw = try await config.botTokenProvider()
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let badScalar = trimmed.unicodeScalars.contains { scalar in
            let v = scalar.value
            if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) { return true }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { return true }
            return scalar == "/" || scalar == "?" || scalar == "#" || scalar == "\\"
        }
        guard !trimmed.isEmpty, !badScalar else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "channel.error.invalid_telegram_config",
                diagnosticDetail: "Telegram Bot Token must be non-empty and free of path/query/control characters.",
            )
        }
        return trimmed
    }

    private func fetchBotProfile() async throws -> TelegramBotProfile {
        let (_, data) = try await postJSONMethod("getMe", body: Data("{}".utf8))
        switch try TelegramCodec.decodeGetMe(data) {
        case let .success(profile):
            return profile
        case let .failure(apiErr):
            throw apiErr
        }
    }

    func sanitizeForDiagnostics(_ raw: String) -> String {
        var text = raw
        if !activeBotToken.isEmpty {
            text = text.replacingOccurrences(of: "bot\(activeBotToken)", with: "bot[REDACTED_BOT_TOKEN]")
            text = text.replacingOccurrences(of: activeBotToken, with: "[REDACTED_BOT_TOKEN]")
        }
        return LogRedactor.redact(text)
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
