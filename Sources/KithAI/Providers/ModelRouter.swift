// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Four streamlined model routing roles supported in v1.0.
public enum ModelRouteRole: String, Sendable, Equatable, Codable {
    case primary
    case groupEconomy
    case fallback
    case desktopSessionOverride
}

/// Concrete provider + model target bound to one routing role.
public struct ModelRouteTarget: Sendable {
    public let role: ModelRouteRole
    public let provider: any LLMProvider
    public let modelID: String

    public init(role: ModelRouteRole, provider: any LLMProvider, modelID: String) {
        self.role = role
        self.provider = provider
        self.modelID = modelID
    }
}

/// Session-level context guiding deterministic route selection.
public struct ModelRouteContext: Sendable, Equatable {
    public let sessionID: String
    public let isDesktopSession: Bool
    public let isGroupChat: Bool

    public init(sessionID: String, isDesktopSession: Bool, isGroupChat: Bool) {
        self.sessionID = sessionID
        self.isDesktopSession = isDesktopSession
        self.isGroupChat = isGroupChat
    }
}

/// Resolved route metadata emitted alongside streamed turn results.
public struct ModelRouteSelection: Sendable, Equatable {
    public let role: ModelRouteRole
    public let providerID: String
    public let modelID: String

    public init(role: ModelRouteRole, providerID: String, modelID: String) {
        self.role = role
        self.providerID = providerID
        self.modelID = modelID
    }
}

/// Outcome returned by `ModelRouter.executeWithRouting(...)`.
public struct ModelRoutedTurnResult: Sendable, Equatable {
    public let selection: ModelRouteSelection
    public let chunks: [LLMChunk]
    public let strippedSensitiveImages: Bool
    public let usedFallback: Bool
    public let forbidMemoryIngestion: Bool

    public init(
        selection: ModelRouteSelection,
        chunks: [LLMChunk],
        strippedSensitiveImages: Bool,
        usedFallback: Bool,
        forbidMemoryIngestion: Bool,
    ) {
        self.selection = selection
        self.chunks = chunks
        self.strippedSensitiveImages = strippedSensitiveImages
        self.usedFallback = usedFallback
        self.forbidMemoryIngestion = forbidMemoryIngestion
    }
}

/// Explicit whole-turn refusal error instructing upstream orchestrators to abort fallback and block memory writes.
public struct ModelRouteRefusalError: Error, Sendable, Equatable {
    public let underlying: KithDomainError
    public let forbidMemoryIngestion: Bool
    public let selection: ModelRouteSelection

    public init(underlying: KithDomainError, forbidMemoryIngestion: Bool = true, selection: ModelRouteSelection) {
        self.underlying = underlying
        self.forbidMemoryIngestion = forbidMemoryIngestion
        self.selection = selection
    }
}

/// Four-role model router (`desktopSessionOverride` > `groupEconomy` > `primary`, with single-shot `fallback`
/// on pre-output transient failures, sensitive-image strip retry, and strict whole-turn text refusal isolation).
public actor ModelRouter {
    private static let strippedImageNotice = "（原图片因内容策略未能送审，已仅保留文字继续交流）"

    private var primaryTarget: ModelRouteTarget
    private var groupEconomyTarget: ModelRouteTarget?
    private var fallbackTarget: ModelRouteTarget?
    private var desktopOverrides: [String: ModelRouteTarget] = [:]

    public init(
        primary: ModelRouteTarget,
        groupEconomy: ModelRouteTarget? = nil,
        fallback: ModelRouteTarget? = nil,
    ) {
        primaryTarget = ModelRouteTarget(role: .primary, provider: primary.provider, modelID: primary.modelID)
        groupEconomyTarget = groupEconomy.map {
            ModelRouteTarget(role: .groupEconomy, provider: $0.provider, modelID: $0.modelID)
        }
        fallbackTarget = fallback.map {
            ModelRouteTarget(role: .fallback, provider: $0.provider, modelID: $0.modelID)
        }
    }

    public func updatePrimary(_ target: ModelRouteTarget) {
        primaryTarget = ModelRouteTarget(role: .primary, provider: target.provider, modelID: target.modelID)
    }

    public func updateGroupEconomy(_ target: ModelRouteTarget?) {
        groupEconomyTarget = target.map {
            ModelRouteTarget(role: .groupEconomy, provider: $0.provider, modelID: $0.modelID)
        }
    }

    public func updateFallback(_ target: ModelRouteTarget?) {
        fallbackTarget = target.map {
            ModelRouteTarget(role: .fallback, provider: $0.provider, modelID: $0.modelID)
        }
    }

    /// Sets an ephemeral desktop-session capsule override without mutating the persistent `primary` target.
    public func setDesktopSessionOverride(_ target: ModelRouteTarget, forSessionID sessionID: String) {
        desktopOverrides[sessionID] = ModelRouteTarget(
            role: .desktopSessionOverride, provider: target.provider, modelID: target.modelID,
        )
    }

    public func clearDesktopSessionOverride(forSessionID sessionID: String) {
        desktopOverrides.removeValue(forKey: sessionID)
    }

    /// Deterministic route priority: desktop session override > group economy > primary.
    public func resolveTarget(for context: ModelRouteContext) -> ModelRouteTarget {
        if context.isDesktopSession, let override = desktopOverrides[context.sessionID] {
            return override
        }
        if context.isGroupChat, let economy = groupEconomyTarget {
            return economy
        }
        return primaryTarget
    }

    /// Streams inference through the resolved target with precise failure classification and safe fallback.
    public func executeWithRouting(
        request: LLMRequest,
        context: ModelRouteContext,
        onChunk: (@Sendable (LLMChunk) async -> Void)? = nil,
    ) async throws -> ModelRoutedTurnResult {
        let initialTarget = resolveTarget(for: context)
        let initialSelection = selection(for: initialTarget)

        var emittedVisibleOutput = false
        do {
            let chunks = try await streamFromTarget(
                initialTarget, request: request, emittedVisibleOutput: &emittedVisibleOutput, onChunk: onChunk,
            )
            return ModelRoutedTurnResult(
                selection: initialSelection, chunks: chunks,
                strippedSensitiveImages: false, usedFallback: false, forbidMemoryIngestion: false,
            )
        } catch let domainError as KithDomainError {
            if domainError.userFacingSummaryKey == "ai.error.text_content_refused" {
                throw ModelRouteRefusalError(
                    underlying: domainError, forbidMemoryIngestion: true, selection: initialSelection,
                )
            }

            if domainError.userFacingSummaryKey == "ai.error.sensitive_image_rejected",
               !emittedVisibleOutput, Self.containsImages(request.messages) {
                let strippedRequest = Self.strippingImages(from: request)
                var retryVisible = false
                do {
                    let retryChunks = try await streamFromTarget(
                        initialTarget, request: strippedRequest,
                        emittedVisibleOutput: &retryVisible, onChunk: onChunk,
                    )
                    return ModelRoutedTurnResult(
                        selection: initialSelection, chunks: retryChunks,
                        strippedSensitiveImages: true, usedFallback: false, forbidMemoryIngestion: false,
                    )
                } catch let retryError as KithDomainError
                    where retryError.userFacingSummaryKey == "ai.error.text_content_refused" {
                    throw ModelRouteRefusalError(
                        underlying: retryError, forbidMemoryIngestion: true, selection: initialSelection,
                    )
                }
            }

            if domainError.isRetryable, !emittedVisibleOutput,
               let fallback = fallbackTarget,
               fallback.provider.id != initialTarget.provider.id || fallback.modelID != initialTarget.modelID {
                let fbSelection = selection(for: fallback)
                var fbVisible = false
                do {
                    let fbChunks = try await streamFromTarget(
                        fallback, request: request, emittedVisibleOutput: &fbVisible, onChunk: onChunk,
                    )
                    return ModelRoutedTurnResult(
                        selection: fbSelection, chunks: fbChunks,
                        strippedSensitiveImages: false, usedFallback: true, forbidMemoryIngestion: false,
                    )
                } catch let fbError as KithDomainError
                    where fbError.userFacingSummaryKey == "ai.error.text_content_refused" {
                    throw ModelRouteRefusalError(
                        underlying: fbError, forbidMemoryIngestion: true, selection: fbSelection,
                    )
                }
            }

            throw domainError
        }
    }

    // MARK: - Helpers

    private func selection(for target: ModelRouteTarget) -> ModelRouteSelection {
        ModelRouteSelection(role: target.role, providerID: target.provider.id, modelID: target.modelID)
    }

    private func streamFromTarget(
        _ target: ModelRouteTarget,
        request: LLMRequest,
        emittedVisibleOutput: inout Bool,
        onChunk: (@Sendable (LLMChunk) async -> Void)?,
    ) async throws -> [LLMChunk] {
        let routed = LLMRequest(
            requestID: request.requestID, modelID: target.modelID, messages: request.messages,
            temperature: request.temperature, maxOutputTokens: request.maxOutputTokens,
            reasoningEffort: request.reasoningEffort, allowedToolNames: request.allowedToolNames,
        )
        var collected: [LLMChunk] = []
        for try await chunk in target.provider.streamCompletion(routed) {
            switch chunk {
            case let .textDelta(text) where !text.isEmpty:
                emittedVisibleOutput = true
            case .toolCall:
                emittedVisibleOutput = true
            default:
                break
            }
            collected.append(chunk)
            await onChunk?(chunk)
        }
        return collected
    }

    private static func containsImages(_ messages: [LLMMessage]) -> Bool {
        messages.contains { msg in
            msg.parts.contains { if case .image = $0 { return true }; return false }
        }
    }

    private static func strippingImages(from request: LLMRequest) -> LLMRequest {
        var newMessages = request.messages.map { msg -> LLMMessage in
            let textOnly = msg.parts.filter { if case .text = $0 { return true }; return false }
            let parts = textOnly.isEmpty ? [.text(strippedImageNotice)] : textOnly
            return LLMMessage(role: msg.role, parts: parts, name: msg.name, toolCallID: msg.toolCallID)
        }
        if let lastUserIdx = newMessages.lastIndex(where: { $0.role == .user }) {
            let existing = newMessages[lastUserIdx]
            let alreadyNoted = existing.parts.contains { $0 == .text(strippedImageNotice) }
            if !alreadyNoted {
                newMessages[lastUserIdx] = LLMMessage(
                    role: existing.role, parts: existing.parts + [.text("\n" + strippedImageNotice)],
                    name: existing.name, toolCallID: existing.toolCallID,
                )
            }
        }
        return LLMRequest(
            requestID: request.requestID, modelID: request.modelID, messages: newMessages,
            temperature: request.temperature, maxOutputTokens: request.maxOutputTokens,
            reasoningEffort: request.reasoningEffort, allowedToolNames: request.allowedToolNames,
        )
    }
}
