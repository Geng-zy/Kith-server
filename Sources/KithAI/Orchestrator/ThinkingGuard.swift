// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Deterministic self-healing tier taken to produce a reply on a turn.
public enum TurnHealingTier: String, Sendable, Equatable, Codable {
    case none
    case thinkingGuardRescue
    case emptyReplyRetry
    case onDeviceLocalBrain
    case gentleOfflineCopy
    case budgetCircuitTripped
}

/// Pure-value helper detecting reasoning-only / empty completions, constructing bounded rescue
/// requests, and providing warm companion fallback copy free of technical error traces.
public enum ThinkingGuard: Sendable {
    private static let stripThinkPatterns: [NSRegularExpression] = {
        let patterns = [
            #"(?is)<(?:think|reasoning)\b[^>]*>[\s\S]*?</(?:think|reasoning)>"#,
            #"(?is)<(?:think|reasoning)\b[^>]*>[\s\S]*$"#,
            #"(?i)</(?:think|reasoning)>"#,
        ]
        return patterns.map { pattern in
            do { return try NSRegularExpression(pattern: pattern, options: []) } catch {
                preconditionFailure("Invalid static ThinkingGuard regex: \(pattern) (\(error))")
            }
        }
    }()

    /// Returns `true` when a reasoning model consumed its budget on thinking with zero visible text or tool calls.
    public static func needsThinkingRescue(
        visibleText: String,
        reasoningText: String,
        toolCallCount: Int,
    ) -> Bool {
        guard toolCallCount == 0 else { return false }
        let cleanedVisible = stripThinkingTags(visibleText)
        let cleanedReasoning = reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanedVisible.isEmpty && !cleanedReasoning.isEmpty
    }

    /// Returns `true` when the model produced neither visible text, nor reasoning, nor tool calls.
    public static func needsEmptyReplyRetry(
        visibleText: String,
        reasoningText: String,
        toolCallCount: Int,
    ) -> Bool {
        guard toolCallCount == 0 else { return false }
        let cleanedVisible = stripThinkingTags(visibleText)
        let cleanedReasoning = reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanedVisible.isEmpty && cleanedReasoning.isEmpty
    }

    /// Builds a single rescue request with doubled output budget (clamped to model cap) and down-shifted
    /// `reasoningEffort` so the model spends tokens on visible speech instead of silent reasoning.
    public static func buildRescueRequest(
        from original: LLMRequest,
        maxSupportedOutputTokens: Int = 8192,
    ) -> LLMRequest {
        let cap = max(1, maxSupportedOutputTokens)
        let doubled = max(1024, (original.maxOutputTokens ?? 1024) * 2)
        let expandedTokens = min(cap, doubled)

        let reducedEffort: LLMReasoningEffort = switch original.reasoningEffort {
        case .some(.high), .some(.medium):
            .low
        case .some(.low), .some(LLMReasoningEffort.none), nil:
            LLMReasoningEffort.none
        }

        return LLMRequest(
            requestID: "\(original.requestID)-rescue",
            modelID: original.modelID,
            messages: original.messages,
            temperature: original.temperature,
            maxOutputTokens: expandedTokens,
            reasoningEffort: reducedEffort,
            allowedToolNames: original.allowedToolNames,
        )
    }

    /// Builds a single tool-free retry request for empty completions.
    public static func buildEmptyReplyRetryRequest(from original: LLMRequest) -> LLMRequest {
        LLMRequest(
            requestID: "\(original.requestID)-empty-retry",
            modelID: original.modelID,
            messages: original.messages,
            temperature: original.temperature,
            maxOutputTokens: original.maxOutputTokens,
            reasoningEffort: original.reasoningEffort,
            allowedToolNames: [],
        )
    }

    /// Returns natural, stack-trace-free companion copy for offline or budget-paused fallback tiers.
    public static func gentleOfflineReply(for tier: TurnHealingTier) -> String {
        switch tier {
        case .budgetCircuitTripped:
            "今天的云端对话额度已经用满啦，先帮你停下来防止超支。如果想继续聊，可以在设置里手动解锁今天的额度哦。"
        case .gentleOfflineCopy, .none, .thinkingGuardRescue, .emptyReplyRetry, .onDeviceLocalBrain:
            "我这边网络稍微走神了一下，暂时连不上云端。过一会儿再跟我说好不好？"
        }
    }

    /// Natural companion response when a cloud model refuses a whole turn on safety policy.
    public static let gentleRefusalReply = "这个话题我不太方便展开聊，我们换个轻松点的话题好不好？"

    /// Strips `<think>` / `<reasoning>` tags and trims whitespace to test whether visible speech exists.
    public static func stripThinkingTags(_ text: String) -> String {
        var current = text
        for regex in stripThinkPatterns {
            let range = NSRange(current.startIndex ..< current.endIndex, in: current)
            current = regex.stringByReplacingMatches(in: current, range: range, withTemplate: "")
        }
        return current.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
