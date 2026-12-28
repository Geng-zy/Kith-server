// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Prompt Cache prefix-locking and high-watermark delayed direct context compactor.
/// Strictly preserves `StaticPromptPrefix` at message index 0 and inherits `sessionReasoningEffort`
/// inside compaction requests so server-side Prompt Cache (e.g. DeepSeek) is never invalidated.
public struct ContextCompactor: Sendable {
    private static let checkpointHeader = "[历史对话压缩摘要]"
    private static let dynamicContextHeader = "[本轮动态上下文]"
    private static let compactionPrompt = """
    请将以上较早期的对话历史压缩为一段简洁、忠于事实的中文摘要，完整保留已达成的约定、关键人物与偏好事实、未完结事项及情感氛围，严禁编造未出现的信息，仅输出摘要正文。
    """

    public let summaryGenerator: any ContextSummaryGenerator

    public init(summaryGenerator: any ContextSummaryGenerator) {
        self.summaryGenerator = summaryGenerator
    }

    // MARK: - Deterministic CJK + Latin Token Estimator

    /// Deterministically estimates total tokens across `messages` (CJK ≈ 1.0/char, Latin ≈ 0.30/char, +4/msg).
    public static func estimateTokens(messages: [LLMMessage], extraVisionTokens: Int = 0) -> Int {
        var total = 0
        var imageCount = 0
        for msg in messages {
            total += 4
            for part in msg.parts {
                switch part {
                case let .text(text):
                    total += estimateTextTokens(text)
                case .image:
                    imageCount += 1
                }
            }
        }
        if extraVisionTokens > 0 {
            total += extraVisionTokens
        } else {
            total += imageCount * 85
        }
        return total
    }

    private static func estimateTextTokens(_ text: String) -> Int {
        var cjk = 0
        var other = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isCJK = (0x3000 ... 0x9FFF).contains(v)
                || (0xAC00 ... 0xD7AF).contains(v)
                || (0xF900 ... 0xFAFF).contains(v)
                || (0xFF00 ... 0xFFEF).contains(v)
                || (0x20000 ... 0x2FA1F).contains(v)
            if isCJK { cjk += 1 } else { other += 1 }
        }
        return cjk + Int(ceil(Double(other) * 0.30))
    }

    // MARK: - Prompt Cache Static Prefix Assembly

    /// Locks `prefix.renderedText` verbatim at index 0, inserts optional checkpoint, appends history,
    /// and places per-turn `dynamicSuffix` strictly at the tail so prefix cache stays intact.
    public static func assembleTurnMessages(
        prefix: StaticPromptPrefix,
        checkpoint: CompactionCheckpoint?,
        history: [LLMMessage],
        dynamicSuffix: DynamicTurnSuffix?,
    ) -> [LLMMessage] {
        var result: [LLMMessage] = [
            LLMMessage(role: .system, parts: [.text(prefix.renderedText)]),
        ]
        if let checkpoint, !checkpoint.summaryText.isEmpty {
            result.append(LLMMessage(
                role: .system,
                parts: [.text("\(checkpointHeader)\n\(checkpoint.summaryText)")],
            ))
        }
        result.append(contentsOf: history)

        if let suffixText = dynamicSuffix?.renderedText {
            let formatted = "\(dynamicContextHeader)\n\(suffixText)"
            if let last = result.last, last.role == .user {
                result[result.count - 1] = LLMMessage(
                    role: last.role,
                    parts: last.parts + [.text("\n\n" + formatted)],
                    name: last.name,
                    toolCallID: last.toolCallID,
                )
            } else {
                result.append(LLMMessage(role: .user, parts: [.text(formatted)]))
            }
        }
        return result
    }

    // MARK: - Delayed Direct Compaction with Adaptive Shrink & Safe Fallback

    /// Assembles messages and compacts early history in a single direct pass only when reaching
    /// `policy.highWatermarkTokens` (or `forceCompaction == true`).
    public func compactIfNeeded(
        prefix: StaticPromptPrefix,
        existingCheckpoint: CompactionCheckpoint?,
        history: [LLMMessage],
        dynamicSuffix: DynamicTurnSuffix?,
        policy: ContextCompactionPolicy,
        modelID: String,
        sessionReasoningEffort: LLMReasoningEffort?,
        extraVisionTokens: Int = 0,
        forceCompaction: Bool = false,
        now: Date = Date(),
    ) async -> CompactedPromptAssembly {
        let initialMessages = Self.assembleTurnMessages(
            prefix: prefix, checkpoint: existingCheckpoint, history: history, dynamicSuffix: dynamicSuffix,
        )
        let initialTokens = Self.estimateTokens(messages: initialMessages, extraVisionTokens: extraVisionTokens)

        if !forceCompaction, initialTokens < policy.highWatermarkTokens {
            return CompactedPromptAssembly(
                messages: initialMessages, staticPrefixHash: prefix.staticPrefixHash,
                checkpoint: existingCheckpoint, didCompact: false, usedAdaptiveFallback: false,
                estimatedTokens: initialTokens,
            )
        }

        let (earlyMessages, protectedTail) = Self.splitProtectedTail(history: history, policy: policy)
        guard !earlyMessages.isEmpty else {
            return CompactedPromptAssembly(
                messages: initialMessages, staticPrefixHash: prefix.staticPrefixHash,
                checkpoint: existingCheckpoint, didCompact: false, usedAdaptiveFallback: false,
                estimatedTokens: initialTokens,
            )
        }

        // Direct compaction with adaptive halving shrink on context overflow or transient generator failure.
        var batchCount = earlyMessages.count

        for attempt in 0 ..< policy.maxAdaptiveShrinkAttempts {
            var safeBatchCount = batchCount
            while safeBatchCount > 1, safeBatchCount < earlyMessages.count,
                  earlyMessages[safeBatchCount].role == .tool {
                safeBatchCount -= 1
            }
            let batch = Array(earlyMessages.prefix(safeBatchCount))
            let summaryRequest = Self.makeSummaryRequest(
                prefix: prefix,
                existingCheckpoint: existingCheckpoint,
                earlyBatch: batch,
                modelID: modelID,
                sessionReasoningEffort: sessionReasoningEffort,
            )
            do {
                let rawSummary = try await summaryGenerator.generateSummary(using: summaryRequest)
                let cleanSummary = rawSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanSummary.isEmpty else {
                    throw KithDomainError(
                        code: .invalidContractFormat, userFacingSummaryKey: "ai.error.empty_compaction",
                        diagnosticDetail: "Compaction summary generator returned empty text.",
                    )
                }
                let checkpoint = CompactionCheckpoint(
                    summaryText: cleanSummary,
                    coveredMessageCount: (existingCheckpoint?.coveredMessageCount ?? 0) + batch.count,
                    staticPrefixHash: prefix.staticPrefixHash,
                    inheritedReasoningEffort: sessionReasoningEffort,
                    createdAt: now,
                )
                let remainingHistory = Array(earlyMessages.dropFirst(batch.count)) + protectedTail
                let assembled = Self.assembleTurnMessages(
                    prefix: prefix, checkpoint: checkpoint, history: remainingHistory, dynamicSuffix: dynamicSuffix,
                )
                let tokens = Self.estimateTokens(messages: assembled, extraVisionTokens: extraVisionTokens)
                return CompactedPromptAssembly(
                    messages: assembled, staticPrefixHash: prefix.staticPrefixHash,
                    checkpoint: checkpoint, didCompact: true, usedAdaptiveFallback: attempt > 0,
                    estimatedTokens: tokens,
                )
            } catch {
                // Intentionally degrade instead of failing the active conversation turn:
                // stop immediately on cancellation; otherwise halve the compaction batch and retry.
                if error is CancellationError || Task.isCancelled || safeBatchCount <= 1 { break }
                batchCount = max(1, safeBatchCount / 2)
            }
        }

        // Deterministic zero-crash fallback when every summary attempt fails: retain prefix, old checkpoint,
        // and protected recent turns + active tool results without entering an overflow loop.
        let fallbackMessages = Self.assembleTurnMessages(
            prefix: prefix, checkpoint: existingCheckpoint, history: protectedTail, dynamicSuffix: dynamicSuffix,
        )
        let fallbackTokens = Self.estimateTokens(messages: fallbackMessages, extraVisionTokens: extraVisionTokens)
        return CompactedPromptAssembly(
            messages: fallbackMessages, staticPrefixHash: prefix.staticPrefixHash,
            checkpoint: existingCheckpoint, didCompact: false, usedAdaptiveFallback: true,
            estimatedTokens: fallbackTokens,
        )
    }

    // MARK: - Protected Tail & Cache-Preserving Summary Request Helpers

    static func splitProtectedTail(
        history: [LLMMessage], policy: ContextCompactionPolicy,
    ) -> (early: [LLMMessage], protectedTail: [LLMMessage]) {
        guard !history.isEmpty else { return ([], []) }

        var userTurns = 0
        var splitIndex = 0
        for idx in stride(from: history.count - 1, through: 0, by: -1) where history[idx].role == .user {
            userTurns += 1
            if userTurns == policy.recentTurnsToPreserve {
                splitIndex = idx
                break
            }
        }
        if userTurns < policy.recentTurnsToPreserve {
            return ([], history)
        }

        if policy.preserveActiveToolResults {
            // Pull splitIndex back if it lands inside a tool chain or leaves an unclosed active tool call behind.
            while splitIndex > 0, history[splitIndex].role == .tool {
                splitIndex -= 1
            }
            if splitIndex > 0, history[splitIndex].role == .assistant,
               splitIndex + 1 < history.count, history[splitIndex + 1].role == .tool {
                splitIndex -= 1
            }
            if let lastToolIdx = history.lastIndex(where: { $0.role == .tool }) {
                let hasClosingAssistant = history[(lastToolIdx + 1)...].contains { $0.role == .assistant }
                if !hasClosingAssistant, lastToolIdx < splitIndex {
                    var anchor = lastToolIdx
                    while anchor > 0, history[anchor].role != .user { anchor -= 1 }
                    splitIndex = min(splitIndex, anchor)
                }
            }
        }

        return (Array(history[..<splitIndex]), Array(history[splitIndex...]))
    }

    private static func makeSummaryRequest(
        prefix: StaticPromptPrefix,
        existingCheckpoint: CompactionCheckpoint?,
        earlyBatch: [LLMMessage],
        modelID: String,
        sessionReasoningEffort: LLMReasoningEffort?,
    ) -> LLMRequest {
        var messages: [LLMMessage] = [
            LLMMessage(role: .system, parts: [.text(prefix.renderedText)]),
        ]
        if let existingCheckpoint, !existingCheckpoint.summaryText.isEmpty {
            messages.append(LLMMessage(
                role: .system,
                parts: [.text("\(checkpointHeader)\n\(existingCheckpoint.summaryText)")],
            ))
        }
        messages.append(contentsOf: earlyBatch)
        messages.append(LLMMessage(role: .user, parts: [.text(compactionPrompt)]))
        return LLMRequest(
            requestID: "compact-\(UUID().uuidString)",
            modelID: modelID,
            messages: messages,
            temperature: 0.2,
            maxOutputTokens: 1024,
            reasoningEffort: sessionReasoningEffort,
            allowedToolNames: [],
        )
    }
}
