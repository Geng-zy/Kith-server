// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

extension TelegramChannelAdapter {
    /// Sends a normalized outbound message under At-most-once `ChannelOutboxCoordinator` protection,
    /// automatically handling Thread-as-Chat `message_thread_id` and `> 1024` UTF-16 caption splitting.
    public func send(_ message: ChannelMessage) async -> DeliveryOutcome {
        if reconnectFrozen {
            return .failed(retryable: false, reasonCode: "wrong_account_frozen")
        }
        guard message.channelID.platform == "telegram" else {
            return .failed(retryable: false, reasonCode: "invalid_platform")
        }

        return await outbox.dispatch(
            idempotencyKey: message.id,
            channelID: message.channelID,
            now: clock(),
        ) { [weak self] in
            guard let self else { return .uncertain(reasonCode: "telegram_send_uncertain") }
            return await dispatchOutboundMessage(message)
        }
    }

    /// Recalls a message via `deleteMessage`, gracefully degrading 48-hour or permission rejections
    /// to non-retryable `.failed` for seamless local regret fallback.
    public func recall(messageID: String, in channelID: ChannelEntityID) async -> DeliveryOutcome {
        if reconnectFrozen {
            return .failed(retryable: false, reasonCode: "wrong_account_frozen")
        }
        let target: TelegramChatTarget
        do {
            target = try TelegramCodec.parseChannelEntityID(channelID)
        } catch {
            return .failed(retryable: false, reasonCode: "invalid_platform")
        }
        guard let numericMessageID = Int64(messageID), String(numericMessageID) == messageID else {
            return .failed(retryable: false, reasonCode: "invalid_message_id")
        }

        do {
            let body = try TelegramCodec.encodeDeleteMessageJSON(chatID: target.chatID, messageID: numericMessageID)
            let (_, data) = try await postJSONMethod("deleteMessage", body: body)
            switch try TelegramCodec.decodeBooleanResult(data) {
            case let .success(deleted):
                return deleted
                    ? .sent(remoteMessageID: messageID)
                    : .failed(retryable: false, reasonCode: "telegram_recall_rejected")
            case let .failure(apiErr):
                lastSanitizedError = sanitizeForDiagnostics(
                    "Telegram deleteMessage failed (\(apiErr.errorCode)): \(apiErr.description)",
                )
                return .failed(retryable: false, reasonCode: "telegram_recall_failed_\(apiErr.errorCode)")
            }
        } catch {
            lastSanitizedError = sanitizeForDiagnostics("Telegram deleteMessage error: \(error.localizedDescription)")
            return .uncertain(reasonCode: "telegram_recall_uncertain")
        }
    }

    /// Sends a `typing` chat action preserving Thread-as-Chat `message_thread_id`.
    public func sendTyping(in channelID: ChannelEntityID) async throws {
        guard !reconnectFrozen else {
            throw KithDomainError(
                code: .channelWrongAccount,
                userFacingSummaryKey: "channel.error.wrong_account",
                diagnosticDetail: "Telegram adapter is frozen due to account mismatch.",
            )
        }
        let target = try TelegramCodec.parseChannelEntityID(channelID)
        do {
            let body = try TelegramCodec.encodeSendChatActionJSON(target: target, action: "typing")
            let (_, data) = try await postJSONMethod("sendChatAction", body: body)
            if case let .failure(apiErr) = try TelegramCodec.decodeBooleanResult(data) {
                let safe = sanitizeForDiagnostics(
                    "Telegram sendChatAction failed (\(apiErr.errorCode)): \(apiErr.description)",
                )
                lastSanitizedError = safe
                throw KithDomainError(
                    code: .channelDisconnected,
                    userFacingSummaryKey: "channel.error.telegram_action",
                    diagnosticDetail: safe,
                )
            }
        } catch let domainErr as KithDomainError {
            throw domainErr
        } catch {
            let safe = sanitizeForDiagnostics("Telegram sendChatAction failed: \(error.localizedDescription)")
            lastSanitizedError = safe
            throw KithDomainError(
                code: .channelDisconnected,
                userFacingSummaryKey: "channel.error.telegram_action",
                diagnosticDetail: safe,
            )
        }
    }

    // MARK: - Media Download (`getFile` + `ChannelMediaNormalizer`)

    func resolvePendingMedia(_ pendingList: [TelegramPendingMedia]) async -> [ChannelAttachment] {
        guard let paths = config.mediaPaths, !pendingList.isEmpty else { return [] }
        var attachments: [ChannelAttachment] = []
        for pending in pendingList {
            do {
                let getFileBody = try TelegramCodec.encodeGetFileJSON(fileID: pending.fileID)
                let (_, data) = try await postJSONMethod("getFile", body: getFileBody)
                guard case let .success(descriptor) = try TelegramCodec.decodeFileDescriptor(data),
                      let filePath = descriptor.filePath,
                      Self.isSafeTelegramFilePath(filePath)
                else { continue }

                let fileURL = try buildFileDownloadURL(filePath: filePath)
                let cached = try await ChannelMediaNormalizer.downloadAndCache(
                    from: fileURL,
                    adapterID: id,
                    kind: pending.kind,
                    suggestedFileName: pending.suggestedFileName,
                    declaredMimeType: pending.mimeType,
                    allowLoopback: config.allowLoopback,
                    transport: httpTransport,
                    paths: paths,
                )
                attachments.append(cached.attachment)
            } catch {
                lastSanitizedError = sanitizeForDiagnostics(
                    "Telegram media download degraded: \(error.localizedDescription)",
                )
            }
        }
        return attachments
    }

    // MARK: - Outbound Dispatch & Safe URL Builders

    private func dispatchOutboundMessage(_ message: ChannelMessage) async -> DeliveryOutcome {
        let outboundMedia: TelegramOutboundMedia?
        if let firstAttachment = message.attachments.first {
            guard let loaded = loadValidatedOutboundMedia(firstAttachment) else {
                return .failed(retryable: false, reasonCode: "telegram_attachment_unavailable")
            }
            outboundMedia = loaded
        } else {
            outboundMedia = nil
        }

        let requests: [TelegramOutboundRequest]
        do {
            requests = try TelegramCodec.planOutboundRequests(
                channelID: message.channelID,
                text: message.text,
                quoteMessageID: message.quote?.referencedMessageID,
                media: outboundMedia,
            )
        } catch {
            return .failed(retryable: false, reasonCode: "invalid_outbound_message")
        }

        var lastRemoteMessageID: String?
        for request in requests {
            do {
                let data = try await executeOutboundRequest(request)
                switch try TelegramCodec.decodeSendMessageID(data) {
                case let .success(remoteID):
                    lastRemoteMessageID = remoteID
                case let .failure(apiErr):
                    lastSanitizedError = sanitizeForDiagnostics(
                        "Telegram outbound API error (\(apiErr.errorCode)): \(apiErr.description)",
                    )
                    if lastRemoteMessageID != nil {
                        return .uncertain(reasonCode: "telegram_partial_send_\(apiErr.errorCode)")
                    }
                    let retryable = apiErr.errorCode == 429 || apiErr.errorCode >= 500
                    return .failed(retryable: retryable, reasonCode: "telegram_api_\(apiErr.errorCode)")
                }
            } catch {
                lastSanitizedError = sanitizeForDiagnostics(
                    "Telegram outbound transport error: \(error.localizedDescription)",
                )
                return .uncertain(reasonCode: "telegram_send_uncertain")
            }
        }
        return .sent(remoteMessageID: lastRemoteMessageID ?? message.id)
    }

    private func executeOutboundRequest(_ request: TelegramOutboundRequest) async throws -> Data {
        switch request {
        case let .sendMessage(payload):
            let body = try TelegramCodec.encodeSendMessageJSON(payload)
            let (_, data) = try await postJSONMethod("sendMessage", body: body)
            return data
        case let .sendMedia(payload):
            let (contentType, body) = TelegramCodec.encodeMediaMultipart(payload)
            let url = try buildMethodURL(payload.method)
            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "POST"
            urlRequest.setValue(contentType, forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = body
            let (_, data) = try await httpTransport.data(for: urlRequest, allowLoopback: config.allowLoopback)
            return data
        }
    }

    private func loadValidatedOutboundMedia(_ attachment: ChannelAttachment) -> TelegramOutboundMedia? {
        guard let paths = config.mediaPaths else { return nil }
        let rel = attachment.relativePath
        guard !rel.isEmpty, !rel.hasPrefix("/"), !rel.contains("\\") else { return nil }
        let candidate = paths.cacheDir.appendingPathComponent(rel, isDirectory: false)
        do {
            let validated = try PathGuard.validateContainedURL(
                candidate,
                within: paths.cacheDir,
                allowNonexistentLeaf: false,
            )
            let attrs = try FileManager.default.attributesOfItem(atPath: validated.path)
            guard (attrs[.type] as? FileAttributeType) == .typeRegular else { return nil }
            let maxBytes = ChannelMediaLimits().maxVideoOrFileBytes
            if let size = (attrs[.size] as? NSNumber)?.intValue, size > maxBytes { return nil }
            let data = try Data(contentsOf: validated)
            guard data.count <= maxBytes else { return nil }
            return TelegramOutboundMedia(
                kind: attachment.kind,
                fileName: attachment.fileName,
                mimeType: attachment.mimeType,
                data: data,
            )
        } catch {
            lastSanitizedError = sanitizeForDiagnostics(
                "Outbound Telegram attachment validation failed: \(error.localizedDescription)",
            )
            return nil
        }
    }

    func postJSONMethod(_ method: String, body: Data) async throws -> (HTTPURLResponse, Data) {
        let url = try buildMethodURL(method)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return try await httpTransport.data(for: request, allowLoopback: config.allowLoopback)
    }

    private func buildMethodURL(_ method: String) throws -> URL {
        guard !activeBotToken.isEmpty else {
            throw KithDomainError(
                code: .channelDisconnected,
                userFacingSummaryKey: "channel.error.telegram_auth",
                diagnosticDetail: "Telegram adapter is not started.",
            )
        }
        return config.apiBaseURL
            .appendingPathComponent("bot\(activeBotToken)", isDirectory: false)
            .appendingPathComponent(method, isDirectory: false)
    }

    private func buildFileDownloadURL(filePath: String) throws -> URL {
        var url = config.apiBaseURL
            .appendingPathComponent("file", isDirectory: false)
            .appendingPathComponent("bot\(activeBotToken)", isDirectory: false)
        for segment in filePath.split(separator: "/") {
            url = url.appendingPathComponent(String(segment), isDirectory: false)
        }
        return url
    }

    private static func isSafeTelegramFilePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains(".."), !path.contains("\\") else {
            return false
        }
        return !path.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
        }
    }
}
