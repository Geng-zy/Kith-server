// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Declarative descriptor exported to LLM prompts (strictly excluding L3 forbidden system tools).
public struct ToolDescriptor: Sendable, Equatable, Codable {
    public let name: String
    public let description: String
    public let tier: ToolSecurityTier
    public let parameters: [ToolParameterSchema]
    public let allowedInGroupForNonOwner: Bool

    public init(
        name: String,
        description: String,
        tier: ToolSecurityTier,
        parameters: [ToolParameterSchema] = [],
        allowedInGroupForNonOwner: Bool = false,
    ) {
        self.name = name
        self.description = description
        self.tier = tier
        self.parameters = parameters
        self.allowedInGroupForNonOwner = allowedInGroupForNonOwner
    }
}

/// One-shot owner confirmation token binding an L2 metered tool call to the current authorization revision.
public struct L2ConfirmationToken: Sendable, Equatable, Codable {
    public let tokenID: UUID
    public let toolName: String
    public let ownerAuthorizationRevision: UInt64
    public let issuedAt: Date
    public let expiresAt: Date

    public init(
        tokenID: UUID = UUID(),
        toolName: String,
        ownerAuthorizationRevision: UInt64,
        issuedAt: Date = Date(),
        expiresAt: Date,
    ) {
        self.tokenID = tokenID
        self.toolName = toolName
        self.ownerAuthorizationRevision = ownerAuthorizationRevision
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
    }
}

/// Per-call security execution context carrying group privilege purity and L2 authorization state.
public struct ToolExecutionContext: Sendable, Equatable {
    public let turnID: String
    public let channelKey: String
    public let isGroupChat: Bool
    public let allFromOwner: Bool
    public let currentOwnerAuthorizationRevision: UInt64
    public let confirmationToken: L2ConfirmationToken?
    public let now: Date

    public init(
        turnID: String,
        channelKey: String,
        isGroupChat: Bool,
        allFromOwner: Bool,
        currentOwnerAuthorizationRevision: UInt64,
        confirmationToken: L2ConfirmationToken? = nil,
        now: Date = Date(),
    ) {
        self.turnID = turnID
        self.channelKey = channelKey
        self.isGroupChat = isGroupChat
        self.allFromOwner = allFromOwner
        self.currentOwnerAuthorizationRevision = currentOwnerAuthorizationRevision
        self.confirmationToken = confirmationToken
        self.now = now
    }
}

/// Pure `Sendable` executable tool contract enforced by `ToolSecurityKernel`.
public protocol ToolExecutable: Sendable {
    var descriptor: ToolDescriptor { get }
    func execute(arguments: [String: ToolValidatedValue], context: ToolExecutionContext) async throws -> String
}

/// Fail-closed L0–L3 tool security kernel enforcing dual-layer L3 isolation, group non-owner privilege
/// downgrade, one-shot revision-bound L2 tokens, per-turn step/repeat circuit breakers, and strict validation.
public actor ToolSecurityKernel {
    private static let maxTrackedConsumedTokens = 1024

    private struct TurnCallCounters {
        var totalSteps: Int = 0
        var signatureCounts: [String: Int] = [:]
    }

    public let maxStepsPerTurn: Int
    public let maxIdenticalRepeatsPerTurn: Int

    private var registry: [String: any ToolExecutable] = [:]
    private var consumedL2Tokens: Set<UUID> = []
    private var consumedL2Order: [UUID] = []
    private var turnCounters: [String: TurnCallCounters] = [:]

    public init(maxStepsPerTurn: Int = 6, maxIdenticalRepeatsPerTurn: Int = 2) {
        self.maxStepsPerTurn = max(1, maxStepsPerTurn)
        self.maxIdenticalRepeatsPerTurn = max(1, maxIdenticalRepeatsPerTurn)
    }

    /// Registers a tool while hard-blocking any `.l3ForbiddenSystem` tool at registration time.
    public func register(_ tool: any ToolExecutable) throws {
        let descriptor = tool.descriptor
        guard descriptor.tier.isExposedToLLM else {
            throw forbiddenError("L3 forbidden system tool '\(descriptor.name)' cannot be registered.")
        }
        let trimmed = descriptor.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == descriptor.name else {
            throw KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "ai.error.invalid_tool_name",
                diagnosticDetail: "Tool name must be non-empty without surrounding whitespace.",
            )
        }
        guard registry[descriptor.name] == nil else {
            throw KithDomainError(
                code: .invalidContractFormat, userFacingSummaryKey: "ai.error.duplicate_tool",
                diagnosticDetail: "Tool '\(descriptor.name)' is already registered.",
            )
        }
        registry[descriptor.name] = tool
    }

    /// Exports deterministically sorted LLM-visible tool schemas filtered by tier and group privilege.
    public func exportLLMSchemas(for context: ToolExecutionContext) -> [ToolDescriptor] {
        let restrictedGroup = context.isGroupChat && !context.allFromOwner
        return registry.values
            .map(\.descriptor)
            .filter { descriptor in
                guard descriptor.tier.isExposedToLLM else { return false }
                if restrictedGroup {
                    return descriptor.tier == .l0ReadOnly && descriptor.allowedInGroupForNonOwner
                }
                return true
            }
            .sorted { $0.name < $1.name }
    }

    /// Executes a registered tool only after passing all five fail-closed security gates in strict order.
    public func execute(
        toolName: String,
        argumentsJSON: String,
        context: ToolExecutionContext,
    ) async throws -> String {
        // Gate 1: Fail-closed unknown tool & belt-and-suspenders L3 hard block.
        guard let tool = registry[toolName], tool.descriptor.tier.isExposedToLLM else {
            throw forbiddenError("Tool '\(toolName)' is unknown or permanently forbidden.")
        }
        let descriptor = tool.descriptor

        // Gate 2: Group non-owner privilege downgrade check.
        if context.isGroupChat, !context.allFromOwner {
            guard descriptor.tier == .l0ReadOnly, descriptor.allowedInGroupForNonOwner else {
                throw forbiddenError("Tool '\(toolName)' is blocked in groups containing non-owner messages.")
            }
        }

        // Gate 3: L2 explicit confirmation token, expiry, single-use replay & ownerAuthorizationRevision check.
        var verifiedTokenID: UUID?
        if descriptor.tier.requiresExplicitConfirmation {
            guard let token = context.confirmationToken else {
                throw forbiddenError("L2 tool '\(toolName)' requires an explicit owner confirmation token.")
            }
            guard token.toolName == toolName else {
                throw forbiddenError("L2 confirmation token tool mismatch for '\(toolName)'.")
            }
            guard context.now <= token.expiresAt, context.now >= token.issuedAt else {
                throw forbiddenError("L2 confirmation token for '\(toolName)' is expired or not yet valid.")
            }
            guard !consumedL2Tokens.contains(token.tokenID) else {
                throw forbiddenError("L2 confirmation token replay detected for '\(toolName)'.")
            }
            guard token.ownerAuthorizationRevision == context.currentOwnerAuthorizationRevision else {
                throw forbiddenError("L2 confirmation token invalidated by ownerAuthorizationRevision change.")
            }
            verifiedTokenID = token.tokenID
        }

        // Gate 4: Per-turn step cap (<= 6) and identical-argument loop circuit breaker (<= 2).
        let canonicalArgs = ToolArgumentValidator.canonicalizeJSON(argumentsJSON)
        let callSignature = "\(toolName)::\(canonicalArgs)"
        var counters = turnCounters[context.turnID] ?? TurnCallCounters()
        let nextTotal = counters.totalSteps + 1
        let nextRepeat = (counters.signatureCounts[callSignature] ?? 0) + 1
        guard nextTotal <= maxStepsPerTurn else {
            throw budgetError("Tool call step limit (\(maxStepsPerTurn)) exceeded for turn '\(context.turnID)'.")
        }
        guard nextRepeat <= maxIdenticalRepeatsPerTurn else {
            throw budgetError(
                "Identical tool call repeat limit (\(maxIdenticalRepeatsPerTurn)) exceeded for '\(toolName)'.",
            )
        }

        // Gate 5: Strict JSON schema argument validation.
        let validatedArgs = try ToolArgumentValidator.validate(
            argumentsJSON: argumentsJSON, schemas: descriptor.parameters,
        )

        // Commit single-use token consumption and turn counters synchronously before awaiting tool execution.
        if let tokenID = verifiedTokenID {
            markTokenConsumed(tokenID)
        }
        counters.totalSteps = nextTotal
        counters.signatureCounts[callSignature] = nextRepeat
        turnCounters[context.turnID] = counters

        return try await tool.execute(arguments: validatedArgs, context: context)
    }

    /// Clears accumulated per-turn step and repeat counters when a conversation turn concludes.
    public func clearTurnState(turnID: String) {
        turnCounters.removeValue(forKey: turnID)
    }

    // MARK: - Helpers

    private func markTokenConsumed(_ tokenID: UUID) {
        if consumedL2Tokens.insert(tokenID).inserted {
            consumedL2Order.append(tokenID)
            if consumedL2Order.count > Self.maxTrackedConsumedTokens {
                let oldest = consumedL2Order.removeFirst()
                consumedL2Tokens.remove(oldest)
            }
        }
    }

    private func forbiddenError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .securityToolForbidden,
            userFacingSummaryKey: "error.security.tool_forbidden",
            diagnosticDetail: detail,
        )
    }

    private func budgetError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .budgetExceeded,
            userFacingSummaryKey: "ai.error.tool_loop_limit",
            diagnosticDetail: detail,
        )
    }
}
