// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import Testing

private struct StubTool: ToolExecutable {
    let descriptor: ToolDescriptor
    let handler: @Sendable ([String: ToolValidatedValue]) -> String

    func execute(arguments: [String: ToolValidatedValue], context _: ToolExecutionContext) async throws -> String {
        handler(arguments)
    }
}

@Suite("ToolArgumentValidator & ToolSecurityKernel L0-L3 Defense Suite")
struct ToolSecurityKernelTests {
    private let baseNow = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeContext(
        turnID: String = "turn-1",
        isGroupChat: Bool = false,
        allFromOwner: Bool = true,
        ownerRev: UInt64 = 1,
        token: L2ConfirmationToken? = nil,
        now: Date? = nil,
    ) -> ToolExecutionContext {
        ToolExecutionContext(
            turnID: turnID,
            channelKey: isGroupChat ? "onebot:group:1001" : "telegram:dm:owner",
            isGroupChat: isGroupChat,
            allFromOwner: allFromOwner,
            currentOwnerAuthorizationRevision: ownerRev,
            confirmationToken: token,
            now: now ?? baseNow,
        )
    }

    // MARK: - 1. L3 Permanent Prohibition & Stable Lexicographical Export

    @Test
    func `ToolSecurityKernel rejects L3 registration, hides L3 from schema export, and blocks unknown tools`(
    ) async throws {
        let kernel = ToolSecurityKernel()

        let l3Tool = StubTool(
            descriptor: ToolDescriptor(name: "run_shell", description: "forbidden", tier: .l3ForbiddenSystem),
            handler: { _ in "never" },
        )
        await #expect(throws: KithDomainError.self) {
            try await kernel.register(l3Tool)
        }
        do {
            try await kernel.register(l3Tool)
            Issue.record("Expected L3 registration to throw .securityToolForbidden.")
        } catch let err as KithDomainError {
            #expect(err.code == .securityToolForbidden)
        }

        try await kernel.register(StubTool(
            descriptor: ToolDescriptor(name: "set_reminder", description: "alarm", tier: .l1LocalWriteOrParse),
            handler: { _ in "ok" },
        ))
        try await kernel.register(StubTool(
            descriptor: ToolDescriptor(
                name: "get_time", description: "clock", tier: .l0ReadOnly, allowedInGroupForNonOwner: true,
            ),
            handler: { _ in "12:00" },
        ))

        let exported = await kernel.exportLLMSchemas(for: makeContext())
        #expect(exported.map(\.name) == ["get_time", "set_reminder"])
        #expect(exported.allSatisfy { $0.tier.isExposedToLLM })

        do {
            _ = try await kernel.execute(toolName: "run_shell", argumentsJSON: "{}", context: makeContext())
            Issue.record("Expected unknown/L3 invocation to throw .securityToolForbidden.")
        } catch let err as KithDomainError {
            #expect(err.code == .securityToolForbidden)
        }
    }

    // MARK: - 2. L2 One-Shot Confirmation Token, Expiry & ownerAuthorizationRevision Invalidation

    @Test
    func `L2 tools require valid revision-matched confirmation token and block replay or stale revisions`(
    ) async throws {
        let kernel = ToolSecurityKernel()
        try await kernel.register(StubTool(
            descriptor: ToolDescriptor(
                name: "generate_image", description: "cloud image", tier: .l2MeteredCompute,
                parameters: [ToolParameterSchema(name: "prompt", kind: .string(maxLength: 200))],
            ),
            handler: { _ in "img-ok" },
        ))

        // Missing token -> blocked.
        do {
            _ = try await kernel.execute(
                toolName: "generate_image", argumentsJSON: #"{"prompt":"cat"}"#, context: makeContext(ownerRev: 1),
            )
            Issue.record("Expected missing L2 token to fail.")
        } catch let err as KithDomainError { #expect(err.code == .securityToolForbidden) }

        // Expired token -> blocked.
        let expiredToken = L2ConfirmationToken(
            toolName: "generate_image", ownerAuthorizationRevision: 1,
            issuedAt: baseNow.addingTimeInterval(-120), expiresAt: baseNow.addingTimeInterval(-1),
        )
        do {
            _ = try await kernel.execute(
                toolName: "generate_image", argumentsJSON: #"{"prompt":"cat"}"#,
                context: makeContext(ownerRev: 1, token: expiredToken),
            )
            Issue.record("Expected expired L2 token to fail.")
        } catch let err as KithDomainError { #expect(err.code == .securityToolForbidden) }

        // Valid token -> succeeds once, then immediate replay is blocked.
        let validToken = L2ConfirmationToken(
            toolName: "generate_image", ownerAuthorizationRevision: 1,
            issuedAt: baseNow, expiresAt: baseNow.addingTimeInterval(300),
        )
        let first = try await kernel.execute(
            toolName: "generate_image", argumentsJSON: #"{"prompt":"cat"}"#,
            context: makeContext(turnID: "t-l2-1", ownerRev: 1, token: validToken),
        )
        #expect(first == "img-ok")

        do {
            _ = try await kernel.execute(
                toolName: "generate_image", argumentsJSON: #"{"prompt":"dog"}"#,
                context: makeContext(turnID: "t-l2-2", ownerRev: 1, token: validToken),
            )
            Issue.record("Expected L2 token replay to fail.")
        } catch let err as KithDomainError { #expect(err.code == .securityToolForbidden) }

        // Owner authorization revision bumped 1 -> 2 -> unused old revision-1 token immediately invalid!
        let staleRevToken = L2ConfirmationToken(
            toolName: "generate_image", ownerAuthorizationRevision: 1,
            issuedAt: baseNow, expiresAt: baseNow.addingTimeInterval(300),
        )
        do {
            _ = try await kernel.execute(
                toolName: "generate_image", argumentsJSON: #"{"prompt":"bird"}"#,
                context: makeContext(turnID: "t-l2-3", ownerRev: 2, token: staleRevToken),
            )
            Issue.record("Expected stale ownerAuthorizationRevision token to fail.")
        } catch let err as KithDomainError { #expect(err.code == .securityToolForbidden) }
    }

    // MARK: - 3. Group Non-Owner Downgrade, Schema Security & 6-Step / Repeat Loop Breakers

    @Test
    func `Kernel enforces group downgrade, strict SSRF/path/type validation, and per-turn step and repeat caps`(
    ) async throws {
        let kernel = ToolSecurityKernel(maxStepsPerTurn: 6, maxIdenticalRepeatsPerTurn: 2)
        try await kernel.register(StubTool(
            descriptor: ToolDescriptor(
                name: "get_time", description: "clock", tier: .l0ReadOnly,
                parameters: [ToolParameterSchema(name: "tz", kind: .string(maxLength: 40), isRequired: false)],
                allowedInGroupForNonOwner: true,
            ),
            handler: { _ in "2026-12-28 17:00" },
        ))
        try await kernel.register(StubTool(
            descriptor: ToolDescriptor(
                name: "set_reminder", description: "write", tier: .l1LocalWriteOrParse,
                parameters: [
                    ToolParameterSchema(name: "note", kind: .string(maxLength: 50)),
                    ToolParameterSchema(name: "minutes", kind: .integer(min: 1, max: 60)),
                    ToolParameterSchema(name: "urgent", kind: .boolean, isRequired: false),
                ],
            ),
            handler: { _ in "reminder-set" },
        ))
        try await kernel.register(StubTool(
            descriptor: ToolDescriptor(
                name: "fetch_doc", description: "read url/path", tier: .l1LocalWriteOrParse,
                parameters: [
                    ToolParameterSchema(name: "url", kind: .url(allowLoopback: false), isRequired: false),
                    ToolParameterSchema(name: "path", kind: .relativePath, isRequired: false),
                ],
            ),
            handler: { _ in "fetched" },
        ))

        // Group chat with non-owner message -> export hides L1; L1 call blocked; group-safe L0 succeeds.
        let mixedGroup = makeContext(turnID: "t-group", isGroupChat: true, allFromOwner: false)
        #expect(await kernel.exportLLMSchemas(for: mixedGroup).map(\.name) == ["get_time"])
        let groupTime = try await kernel.execute(toolName: "get_time", argumentsJSON: "{}", context: mixedGroup)
        #expect(groupTime == "2026-12-28 17:00")
        do {
            _ = try await kernel.execute(
                toolName: "set_reminder", argumentsJSON: #"{"note":"hi","minutes":5}"#, context: mixedGroup,
            )
            Issue.record("Expected L1 tool to be blocked in mixed group.")
        } catch let err as KithDomainError { #expect(err.code == .securityToolForbidden) }

        // Argument security checks: SSRF loopback, path traversal, control char, unknown key, Bool vs Int mismatch.
        let dmCtx = makeContext(turnID: "t-val")
        do {
            _ = try await kernel.execute(
                toolName: "fetch_doc", argumentsJSON: #"{"url":"http://127.0.0.1/admin"}"#, context: dmCtx,
            )
            Issue.record("Expected SSRF loopback URL to be blocked.")
        } catch let err as KithDomainError { #expect(err.code == .securitySSRFBlocked) }

        do {
            _ = try await kernel.execute(
                toolName: "fetch_doc", argumentsJSON: #"{"path":"../etc/passwd"}"#, context: dmCtx,
            )
            Issue.record("Expected path traversal to be blocked.")
        } catch let err as KithDomainError { #expect(err.code == .securityPathTraversal) }

        let invalidPayloads = [
            #"{"note":"ok","minutes":true}"#, // Bool passed where Int required
            #"{"note":"ok","minutes":5,"urgent":1}"#, // Int passed where Bool required
            #"{"note":"bad\u0007bell","minutes":5}"#, // Control character
            #"{"note":"ok","minutes":5,"extra":1}"#, // Unknown key
            #"{"minutes":5}"#, // Missing required key
        ]
        for bad in invalidPayloads {
            do {
                _ = try await kernel.execute(toolName: "set_reminder", argumentsJSON: bad, context: dmCtx)
                Issue.record("Expected invalid payload to fail: \(bad)")
            } catch let err as KithDomainError { #expect(err.code == .invalidContractFormat) }
        }

        // Identical repeat breaker (> 2 identical calls in same turn throws .budgetExceeded).
        let repeatCtx = makeContext(turnID: "t-repeat")
        _ = try await kernel.execute(toolName: "get_time", argumentsJSON: #"{"tz":"UTC"}"#, context: repeatCtx)
        _ = try await kernel.execute(toolName: "get_time", argumentsJSON: #"{"tz":"UTC"}"#, context: repeatCtx)
        do {
            _ = try await kernel.execute(toolName: "get_time", argumentsJSON: #"{"tz":"UTC"}"#, context: repeatCtx)
            Issue.record("Expected 3rd identical call to trip repeat breaker.")
        } catch let err as KithDomainError { #expect(err.code == .budgetExceeded) }

        // 6-step hard cap per turn (7th distinct call throws .budgetExceeded).
        let stepCtx = makeContext(turnID: "t-steps")
        for idx in 1 ... 6 {
            _ = try await kernel.execute(
                toolName: "get_time",
                argumentsJSON: #"{"tz":"UTC+\#(idx)"}"#,
                context: stepCtx,
            )
        }
        do {
            _ = try await kernel.execute(toolName: "get_time", argumentsJSON: #"{"tz":"UTC+7"}"#, context: stepCtx)
            Issue.record("Expected 7th step in turn to trip maxStepsPerTurn breaker.")
        } catch let err as KithDomainError { #expect(err.code == .budgetExceeded) }
    }
}
