// SPDX-License-Identifier: LicenseRef-MITNC-1.0

/// L0–L3 tool security tier. L3 high-sensitivity system actions are strictly hidden from all LLMs.
public enum ToolSecurityTier: String, Sendable, Hashable, Codable {
    case l0ReadOnly = "L0"
    case l1LocalWriteOrParse = "L1"
    case l2MeteredCompute = "L2"
    case l3ForbiddenSystem = "L3"

    /// Strictly `false` for `.l3ForbiddenSystem` so protocol and registry layers hard-block exposure.
    public var isExposedToLLM: Bool {
        self != .l3ForbiddenSystem
    }

    public var requiresExplicitConfirmation: Bool {
        self == .l2MeteredCompute
    }
}

public struct LLMCapabilities: Sendable, Equatable, Codable {
    public let supportsVision: Bool
    public let supportsStreaming: Bool
    public let supportsReasoningEffort: Bool
    public let supportsStructuredOutput: Bool
    public let maxContextTokens: Int
    public let maxOutputTokens: Int

    public init(
        supportsVision: Bool,
        supportsStreaming: Bool = true,
        supportsReasoningEffort: Bool = false,
        supportsStructuredOutput: Bool = false,
        maxContextTokens: Int,
        maxOutputTokens: Int,
    ) {
        self.supportsVision = supportsVision
        self.supportsStreaming = supportsStreaming
        self.supportsReasoningEffort = supportsReasoningEffort
        self.supportsStructuredOutput = supportsStructuredOutput
        self.maxContextTokens = maxContextTokens
        self.maxOutputTokens = maxOutputTokens
    }
}

public enum LLMMessageRole: String, Sendable, Hashable, Codable {
    case system
    case user
    case assistant
    case tool
}

public enum LLMContentPart: Sendable, Equatable, Codable {
    case text(String)
    case image(relativePath: String, mimeType: String)
}

public struct LLMMessage: Sendable, Equatable, Codable {
    public let role: LLMMessageRole
    public let parts: [LLMContentPart]
    public let name: String?
    public let toolCallID: String?

    public init(
        role: LLMMessageRole,
        parts: [LLMContentPart],
        name: String? = nil,
        toolCallID: String? = nil,
    ) {
        self.role = role
        self.parts = parts
        self.name = name
        self.toolCallID = toolCallID
    }
}

public enum LLMReasoningEffort: String, Sendable, Hashable, Codable {
    case none
    case low
    case medium
    case high
}

public struct LLMRequest: Sendable, Equatable, Codable {
    public let requestID: String
    public let modelID: String
    public let messages: [LLMMessage]
    public let temperature: Double?
    public let maxOutputTokens: Int?
    public let reasoningEffort: LLMReasoningEffort?
    public let allowedToolNames: [String]

    public init(
        requestID: String,
        modelID: String,
        messages: [LLMMessage],
        temperature: Double? = nil,
        maxOutputTokens: Int? = nil,
        reasoningEffort: LLMReasoningEffort? = nil,
        allowedToolNames: [String] = [],
    ) {
        self.requestID = requestID
        self.modelID = modelID
        self.messages = messages
        self.temperature = temperature
        self.maxOutputTokens = maxOutputTokens
        self.reasoningEffort = reasoningEffort
        self.allowedToolNames = allowedToolNames
    }
}

public struct LLMTokenUsage: Sendable, Equatable, Codable {
    public let promptTokens: Int
    public let cachedPromptTokens: Int
    public let completionTokens: Int

    public init(
        promptTokens: Int,
        cachedPromptTokens: Int = 0,
        completionTokens: Int,
    ) {
        self.promptTokens = promptTokens
        self.cachedPromptTokens = cachedPromptTokens
        self.completionTokens = completionTokens
    }
}

public enum LLMChunk: Sendable, Equatable, Codable {
    case textDelta(String)
    case reasoningDelta(String)
    case toolCall(id: String, name: String, argumentsJSON: String)
    case completed(finishReason: String, usage: LLMTokenUsage?)
}
