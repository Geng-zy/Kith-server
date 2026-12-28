// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

extension OneBotChannelAdapter {
    /// Sends a normalized outbound message under At-most-once `ChannelOutboxCoordinator` protection.
    public func send(_ message: ChannelMessage) async -> DeliveryOutcome {
        if reconnectFrozen {
            return .failed(retryable: false, reasonCode: "wrong_account_frozen")
        }
        guard message.channelID.platform == "onebot" else {
            return .failed(retryable: false, reasonCode: "invalid_platform")
        }

        return await outbox.dispatch(
            idempotencyKey: message.id,
            channelID: message.channelID,
            now: clock(),
        ) { [weak self] in
            guard let self else { return .uncertain(reasonCode: "onebot_send_uncertain") }
            return await dispatchSendAction(message)
        }
    }

    /// Recalls a remote message via `delete_msg`, gracefully degrading non-zero retcodes to non-retryable failure.
    public func recall(messageID: String, in channelID: ChannelEntityID) async -> DeliveryOutcome {
        if reconnectFrozen {
            return .failed(retryable: false, reasonCode: "wrong_account_frozen")
        }
        guard channelID.platform == "onebot" else {
            return .failed(retryable: false, reasonCode: "invalid_platform")
        }
        let echo = allocateEcho(prefix: "del")
        do {
            let resp = try await executeAction(.deleteMessage(messageID: messageID, echo: echo))
            if resp.retcode == 0 {
                return .sent(remoteMessageID: messageID)
            }
            return .failed(retryable: false, reasonCode: "onebot_recall_failed_\(resp.retcode)")
        } catch {
            return .uncertain(reasonCode: "onebot_recall_uncertain")
        }
    }

    /// Typing indicator is unsupported by `caps`; strictly no-op without throwing.
    public func sendTyping(in _: ChannelEntityID) async throws {
        // Intentionally no-op per OneBot ChannelCaps.supportsTypingIndicator == false.
    }

    // MARK: - Inbound Frame Handling & Async Enrichment

    func handleInboundWebSocketFrame(_ frame: ChannelWebSocketFrame, generation: UInt64) async {
        let payload: Data = switch frame {
        case let .text(text): Data(text.utf8)
        case let .binary(data): data
        }

        let decoded: OneBotInboundFrame
        do {
            let cacheSnapshot = quoteCache
            decoded = try OneBotCodec.decodeInboundFrame(
                payload,
                ownerUserIDs: config.ownerUserIDs,
                quoteLookup: { refID in cacheSnapshot.lookup(messageID: refID) },
                timeZone: config.timeZone,
            )
        } catch {
            return
        }

        switch decoded {
        case let .actionResponse(response):
            if let loginUID = response.loginUserID,
               await enforceAccountGate(actualSelfID: loginUID, generation: generation) {
                return
            }
            if let echo = response.echo, let cont = pendingActions.removeValue(forKey: echo) {
                cont.resume(returning: response)
            }
        case let .metaEvent(meta):
            _ = await enforceAccountGate(actualSelfID: meta.selfID, generation: generation)
        case let .channelEvent(selfID, event):
            guard await !enforceAccountGate(actualSelfID: selfID, generation: generation) else { return }
            await emitEvent(event)
        case let .message(decodedMsg):
            await handleDecodedInboundMessage(decodedMsg, generation: generation)
        case .ignored:
            break
        }
    }

    private func handleDecodedInboundMessage(_ decodedMsg: OneBotDecodedMessage, generation: UInt64) async {
        guard await !enforceAccountGate(actualSelfID: decodedMsg.selfID, generation: generation) else { return }
        let dedup = await deduplicator.checkAndRecord(
            adapterID: id,
            platformMessageID: decodedMsg.message.id,
            now: clock(),
        )
        guard dedup == .unique else { return }
        let backlog = await backlogGuard.evaluate(adapterID: id, message: decodedMsg.message, now: clock())
        guard case .accept = backlog else { return }

        quoteCache.record(
            selfID: decodedMsg.selfID,
            channelID: decodedMsg.message.channelID,
            messageID: decodedMsg.message.id,
            senderDisplayName: decodedMsg.message.senderDisplayName,
            excerpt: decodedMsg.message.text.isEmpty ? nil : String(decodedMsg.message.text.prefix(120)),
        )
        enqueueInboundMessageEnrichment(decodedMsg, generation: generation)
    }

    private func enqueueInboundMessageEnrichment(_ decoded: OneBotDecodedMessage, generation: UInt64) {
        let previous = inboundProcessingTail
        inboundProcessingTail = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await enrichAndEmitMessage(decoded, generation: generation)
        }
    }

    private func enrichAndEmitMessage(_ decoded: OneBotDecodedMessage, generation: UInt64) async {
        guard generationGuard.isCurrent(generation), !isStopped, !reconnectFrozen else { return }

        var textParts = decoded.message.text.isEmpty ? [] : [decoded.message.text]
        for forwardID in decoded.pendingForwardIDs {
            let echo = allocateEcho(prefix: "fwd")
            do {
                let resp = try await executeAction(.getForwardMessage(forwardID: forwardID, echo: echo))
                if resp.retcode == 0, !resp.forwardNodes.isEmpty {
                    let flat = OneBotCodec.flattenForwardNodes(resp.forwardNodes, timeZone: config.timeZone)
                    if !flat.renderedText.isEmpty { textParts.append(flat.renderedText) }
                } else {
                    textParts.append("[合并转发加载失败]")
                }
            } catch {
                textParts.append("[合并转发加载失败]")
            }
        }

        var attachments = decoded.message.attachments
        if let paths = config.mediaPaths, let http = httpTransport {
            let allowLoopback = if case let .forward(_, allow) = config.mode { allow } else { true }
            for pending in decoded.pendingMedia {
                guard let url = pending.remoteURL else { continue }
                do {
                    let cached = try await ChannelMediaNormalizer.downloadAndCache(
                        from: url, adapterID: id, kind: pending.kind,
                        suggestedFileName: pending.suggestedFileName, allowLoopback: allowLoopback,
                        transport: http, paths: paths,
                    )
                    attachments.append(cached.attachment)
                } catch {
                    // Single broken media attachment degrades gracefully without stalling the adapter loop.
                }
            }
        }

        let enriched = ChannelMessage(
            id: decoded.message.id, channelID: decoded.message.channelID,
            senderID: decoded.message.senderID, senderDisplayName: decoded.message.senderDisplayName,
            isFromOwner: decoded.message.isFromOwner, text: textParts.joined(separator: "\n"),
            attachments: attachments, quote: decoded.message.quote,
            mentionedIDs: decoded.message.mentionedIDs, timestamp: decoded.message.timestamp,
        )
        guard generationGuard.isCurrent(generation), !isStopped, !reconnectFrozen else { return }
        await emitEvent(.messageReceived(enriched))
    }

    // MARK: - Outbound Action Execution

    private func dispatchSendAction(_ message: ChannelMessage) async -> DeliveryOutcome {
        let echo = allocateEcho(prefix: "send")
        let imageURLs = message.attachments.filter { $0.kind == .image }.map(\.relativePath)
        let recordURL = message.attachments.first { $0.kind == .voice }?.relativePath
        let action: OneBotOutboundAction
        do {
            action = try OneBotCodec.encodeOutboundMessage(
                channelID: message.channelID,
                text: message.text,
                quoteMessageID: message.quote?.referencedMessageID,
                mentionUserIDs: message.mentionedIDs,
                imageURLs: imageURLs,
                recordURL: recordURL,
                echo: echo,
            )
        } catch {
            return .failed(retryable: false, reasonCode: "invalid_outbound_message")
        }

        do {
            let resp = try await executeAction(action)
            if resp.retcode == 0 {
                return .sent(remoteMessageID: resp.messageID ?? message.id)
            }
            let retryable = resp.retcode == 429
            return .failed(retryable: retryable, reasonCode: "onebot_retcode_\(resp.retcode)")
        } catch {
            return .uncertain(reasonCode: "onebot_send_uncertain")
        }
    }

    private func executeAction(_ action: OneBotOutboundAction) async throws -> OneBotActionResponse {
        guard let session = activeSession, !isStopped, !reconnectFrozen else {
            throw ActionFailure.disconnected
        }
        let echo = echoIdentifier(of: action)
        let encoded = try OneBotCodec.encodeActionJSON(action)
        guard let jsonText = String(bytes: encoded, encoding: .utf8) else {
            throw ActionFailure.disconnected
        }

        let timeoutTask = Task { [weak self, timeout = config.actionTimeoutSeconds, sleepHandler] in
            do {
                try await sleepHandler(timeout)
                await self?.timeoutPendingAction(echo: echo)
            } catch {
                // Cancelled once echo response arrives or session disconnects.
            }
        }
        defer { timeoutTask.cancel() }

        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pendingActions[echo] = continuation
                Task { [weak self] in
                    do {
                        try await session.send(.text(jsonText))
                    } catch {
                        await self?.failPendingAction(echo: echo, error: ActionFailure.disconnected)
                    }
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.failPendingAction(echo: echo, error: CancellationError())
            }
        }
    }

    private func allocateEcho(prefix: String) -> String {
        nextEchoCounter &+= 1
        return "\(prefix)-\(nextEchoCounter)"
    }

    private func echoIdentifier(of action: OneBotOutboundAction) -> String {
        switch action {
        case let .sendPrivateMessage(_, _, echo),
             let .sendGroupMessage(_, _, echo),
             let .deleteMessage(_, echo),
             let .getForwardMessage(_, echo),
             let .getLoginInfo(echo):
            echo
        }
    }

    private func timeoutPendingAction(echo: String) {
        if let cont = pendingActions.removeValue(forKey: echo) {
            cont.resume(throwing: ActionFailure.timedOut)
        }
    }

    private func failPendingAction(echo: String, error: Error) {
        if let cont = pendingActions.removeValue(forKey: echo) {
            cont.resume(throwing: error)
        }
    }

    func failAllPendingActions(error: Error) {
        let pending = pendingActions
        pendingActions.removeAll()
        for continuation in pending.values {
            continuation.resume(throwing: error)
        }
    }
}
