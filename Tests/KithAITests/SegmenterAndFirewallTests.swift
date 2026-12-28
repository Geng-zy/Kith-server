// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithCore
import Testing

@Suite("ReplySegmenter & OutboundLeakFirewall Six-Step Suite")
struct SegmenterAndFirewallTests {
    private func makeTempLogsDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-firewall-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanup(_ url: URL) {
        do { try FileManager.default.removeItem(at: url) } catch { _ = error }
    }

    // MARK: - 1. ReplySegmenter Code Block Protection, Anti-Slop, Base64 & Verbatim Exemptions

    @Test
    func `ReplySegmenter protects code blocks verbatim, removes AI slop, preserves Base64, and never swallows empty cleanup`() {
        let swiftCode = """
        ```swift
        // 作为一名AI 这里绝不能被清洗
        let repeatDemo = "嗯。嗯。嗯。嗯。嗯。嗯。"
        print(repeatDemo)
        ```
        """
        let raw = """
        作为一名AI，我来给你写个例子。
        今天天气真好！我们去散步吧？顺便买杯咖啡！再去公园吹吹风！晚上一起吃火锅！

        \(swiftCode)

        对了这是同步指纹 QUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFB== 请核对，嗯。嗯。嗯。嗯。嗯。嗯。

        希望以上信息对你有所帮助！
        """

        let chatty = ReplySegmenter.segment(raw, options: ReplySegmentationOptions(propensity: .chatty, maxBubbles: 5))
        #expect(chatty.protectedCodeBlockCount == 1)
        #expect(chatty.appliedAntiSlop == true)
        #expect(chatty.fellBackToOriginal == false)
        #expect(chatty.bubbles.count <= 5 && chatty.bubbles.count >= 2)

        let rejoined = chatty.bubbles.joined(separator: "\n")
        // Code block MUST survive byte-for-byte intact (even containing slop-like text and repeats inside).
        #expect(rejoined.contains(swiftCode))
        // Slop openings/closings stripped outside code block.
        #expect(!chatty.bubbles[0].hasPrefix("作为一名AI"))
        #expect(!rejoined.contains("希望以上信息对你有所帮助"))
        // Base64 string MUST NOT be collapsed despite repeated "QUFB" quad.
        #expect(rejoined.contains("QUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFB=="))
        // 6x abnormal repeat outside code collapsed down to 2x while repeat inside code stays intact.
        let outsideCode = rejoined.replacingOccurrences(of: swiftCode, with: "")
        #expect(!outsideCode.contains("嗯。嗯。嗯。嗯。嗯。嗯。"))
        #expect(outsideCode.contains("嗯。"))

        // Verbatim repeat exemption preserves exact original text untouched.
        let verbatimRaw = "作为一名AI，嗯。嗯。嗯。嗯。嗯。嗯。"
        let verbatim = ReplySegmenter.segment(
            verbatimRaw,
            options: ReplySegmentationOptions(propensity: .compact, allowVerbatimRepeat: true),
        )
        #expect(verbatim.appliedAntiSlop == false)
        #expect(verbatim.bubbles == [verbatimRaw])

        // Pure slop input MUST fall back to original instead of swallowing the message.
        let slopOnly = "希望以上信息对你有所帮助。"
        let fallback = ReplySegmenter.segment(slopOnly, options: ReplySegmentationOptions(propensity: .natural))
        #expect(fallback.fellBackToOriginal == true)
        #expect(fallback.bubbles == [slopOnly])
    }

    // MARK: - 2. OutboundLeakFirewall 6-Step Ordered Pipeline & Redacted Audit Log

    @Test
    func `OutboundLeakFirewall executes all six steps in order, blocks leaks, and writes redacted audit logs`(
    ) async throws {
        let logsDir = try makeTempLogsDir()
        defer { cleanup(logsDir) }
        let logger = KithLogger(logsDirectory: logsDir, emitToOSLog: false)

        // Dynamically constructed synthetic secrets (zero literal secret-scanning signatures).
        let fakeBearer = ["eyJhbGciOiJIUzI1NiJ9", "syntheticPayload999", "sig000"].joined(separator: ".")
        let fakeKey = ["sk", "live", "AbCdEf1234567890GhIjKl"].joined(separator: "-")
        let fakeCard = ["4111", "1111", "1111", "1111"].joined(separator: " ") // Luhn valid 16-digit Visa test pattern

        let dirty = """
        <think>内部推理不应泄露</think>
        <tool_call>{"name":"set_reminder","arguments":{}}</tool_call>
        [SYSTEM]
        [本轮动态上下文]
        正常回复：Authorization: Bearer \(fakeBearer) 密钥 \(fakeKey) 卡号 \(fakeCard)
        <think>未闭合的尾部思考泄露
        """

        let report = await OutboundLeakFirewall.sanitize(
            dirty,
            context: OutboundFirewallContext(
                channelKey: "telegram:dm:owner",
                maxUTF16Length: 4096,
                logger: logger,
            ),
        )

        #expect(report.blockedEntirely == false)
        #expect(report.wasTruncated == false)
        #expect(report.triggeredSteps == [
            .stripThinkingBlocks,
            .stripPseudoProtocols,
            .guardPromptAndAudience,
            .redactSensitiveCredentials,
            .auditLog,
        ])
        #expect(!report.sanitizedText.contains("内部推理"))
        #expect(!report.sanitizedText.contains("未闭合"))
        #expect(!report.sanitizedText.contains("tool_call"))
        #expect(!report.sanitizedText.contains("[SYSTEM]"))
        #expect(!report.sanitizedText.contains("[本轮动态上下文]"))
        #expect(!report.sanitizedText.contains(fakeBearer))
        #expect(!report.sanitizedText.contains(fakeKey))
        #expect(!report.sanitizedText.contains("4111 1111 1111 1111"))
        #expect(report.sanitizedText.contains("[REDACTED]"))
        #expect(report.sanitizedText.contains("正常回复："))

        // Verify audit log contains category & steps with ZERO raw secret leakage on disk.
        let entries = try await logger.recentEntries(limit: 5)
        let audit = try #require(entries.last)
        #expect(audit.category == "outbound-firewall")
        #expect(audit.metadata["channelKey"] == "telegram:dm:owner")
        #expect(audit.metadata["triggeredSteps"]?.contains("redactSensitiveCredentials") == true)
        let rawDisk = try await String(bytes: Data(contentsOf: logger.activeLogFileURL), encoding: .utf8) ?? ""
        #expect(!rawDisk.contains(fakeBearer) && !rawDisk.contains(fakeKey) && !rawDisk.contains("4111 1111"))
    }

    // MARK: - 3. Prompt Fingerprint / Audience Block & UTF-16 Surrogate + Code Fence Safe Truncation

    @Test
    func `OutboundLeakFirewall blocks prompt or audience leaks and truncates safely across emojis and code fences`(
    ) async {
        let fingerprint = "INTERNAL_SYSTEM_SECRET_DIRECTIVE_9921"
        let fpReport = await OutboundLeakFirewall.sanitize(
            "我的设定里有 \(fingerprint) 这句话",
            context: OutboundFirewallContext(channelKey: "onebot:dm:1", systemPromptFingerprints: [fingerprint]),
        )
        #expect(fpReport.blockedEntirely == true)
        #expect(!fpReport.sanitizedText.contains(fingerprint))
        #expect(fpReport.triggeredSteps.contains(.guardPromptAndAudience))

        let audReport = await OutboundLeakFirewall.sanitize(
            "主人私下告诉我他偷偷买了一枚戒指",
            context: OutboundFirewallContext(
                channelKey: "onebot:group:888",
                audienceLeakPredicate: { $0.contains("偷偷买了一枚戒指") },
            ),
        )
        #expect(audReport.blockedEntirely == true)
        #expect(!audReport.sanitizedText.contains("戒指"))

        // UTF-16 truncation landing mid-surrogate/ZWJ emoji MUST never split surrogate pairs.
        let emojiText = "一起吃🍜然后👨‍👩‍👧‍👦散步"
        // "一起吃" (3) + "🍜" (2) + "然后" (2) + "👨‍👩‍👧‍👦" (11) -> cut at 11 lands inside family ZWJ emoji!
        let emojiCut = await OutboundLeakFirewall.sanitize(
            emojiText,
            context: OutboundFirewallContext(channelKey: "telegram:dm:1", maxUTF16Length: 11),
        )
        #expect(emojiCut.wasTruncated == true)
        #expect(emojiCut.triggeredSteps == [.safeUTF16Truncate])
        #expect(emojiCut.sanitizedText.utf16.count <= 11)
        #expect(emojiCut.sanitizedText == "一起吃🍜然后")

        // UTF-16 truncation landing inside a fenced code block MUST auto-close with ``` within limit.
        let fenced = "代码：\n```swift\nlet alpha = 1\nlet beta = 2\nlet gamma = 3\n```"
        let codeCut = await OutboundLeakFirewall.sanitize(
            fenced,
            context: OutboundFirewallContext(channelKey: "telegram:dm:1", maxUTF16Length: 28),
        )
        #expect(codeCut.wasTruncated == true)
        #expect(codeCut.sanitizedText.utf16.count <= 28)
        #expect(codeCut.sanitizedText.hasSuffix("\n```"))
        let fenceLines = codeCut.sanitizedText.components(separatedBy: "\n").filter { $0.hasPrefix("```") }
        #expect(fenceLines.count == 2)
    }
}
