// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import Testing

private actor StubIncognitoState {
    private(set) var active = false

    func apply(_ action: IncognitoCommandAction) -> Bool {
        switch action {
        case .enable: active = true
        case .disable: active = false
        case .toggle: active.toggle()
        }
        return active
    }
}

@Suite("EmergencyCommandRouter Four-Command Allowlist Suite")
struct EmergencyCommandRouterTests {
    private let baseNow = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeRouter(incognito: StubIncognitoState) -> EmergencyCommandRouter {
        let hooks = EmergencyCommandHooks(
            toggleIncognito: { _, action in await incognito.apply(action) },
            statusProvider: { _, pauseState, _ in
                let active = await incognito.active
                let until: Date? = if case let .pausedUntil(d) = pauseState { d } else { nil }
                return EmergencyStatusSnapshot(
                    incognitoActive: active,
                    pausedUntil: until,
                    isIndefinitelyPaused: pauseState == .pausedIndefinitely,
                    primaryModelName: "deepseek-chat",
                    fallbackModelName: "gemini-2.5-flash",
                    dailyMainSpentUSD: 0.25,
                    dailyMainLimitUSD: 1.00,
                    isBudgetTripped: false,
                    hardwareTier: .balanced24To36GB,
                )
            },
        )
        return EmergencyCommandRouter(hooks: hooks)
    }

    // MARK: - 1. All 4 Commands, Timed Pause Expiry & Sanitized Status Card

    @Test
    func `EmergencyCommandRouter handles all four commands deterministically including 30m timed pause expiry`(
    ) async {
        let incognito = StubIncognitoState()
        let router = makeRouter(incognito: incognito)
        let dm = "telegram:dm:owner"

        // /无痕 toggle on -> off -> explicit on.
        let r1 = await router.handle(
            text: "  /无痕  ",
            channelKey: dm,
            isGroupChat: false,
            isFromOwner: true,
            now: baseNow,
        )
        if case let .handled(.incognito, reply) = r1 {
            #expect(reply.contains("已开启"))
        } else {
            Issue.record("Expected handled")
        }
        #expect(await incognito.active == true)

        let r2 = await router.handle(text: "/无痕 关", channelKey: dm, isGroupChat: false, isFromOwner: true, now: baseNow)
        if case let .handled(.incognito, reply) = r2 {
            #expect(reply.contains("已关闭"))
        } else {
            Issue.record("Expected handled")
        }
        #expect(await incognito.active == false)

        // /暂停 indefinite -> /恢复 clears.
        _ = await router.handle(text: "/暂停", channelKey: dm, isGroupChat: false, isFromOwner: true, now: baseNow)
        #expect(await router.pauseState(for: dm, now: baseNow) == .pausedIndefinitely)
        #expect(await router.isChannelPaused(channelKey: dm, now: baseNow) == true)

        _ = await router.handle(text: "/恢复", channelKey: dm, isGroupChat: false, isFromOwner: true, now: baseNow)
        #expect(await router.pauseState(for: dm, now: baseNow) == .active)
        #expect(await router.isChannelPaused(channelKey: dm, now: baseNow) == false)

        // /暂停 30 -> still paused at +29m, auto-resumes at +30m.
        let timed = await router.handle(
            text: "/暂停 30",
            channelKey: dm,
            isGroupChat: false,
            isFromOwner: true,
            now: baseNow,
        )
        if case let .handled(.pause, reply) = timed {
            #expect(reply.contains("30 分钟"))
        } else {
            Issue.record("Expected timed pause")
        }
        #expect(await router.isChannelPaused(channelKey: dm, now: baseNow.addingTimeInterval(29 * 60)) == true)
        #expect(await router.isChannelPaused(channelKey: dm, now: baseNow.addingTimeInterval(30 * 60)) == false)

        // /状态 zero-network sanitized status card.
        let status = await router.handle(
            text: "/状态",
            channelKey: dm,
            isGroupChat: false,
            isFromOwner: true,
            now: baseNow,
        )
        if case let .handled(.status, card) = status {
            #expect(card.contains("deepseek-chat"))
            #expect(card.contains("gemini-2.5-flash"))
            #expect(card.contains("25%"))
            #expect(card.contains("0.2500 / 1.0000 USD"))
            #expect(card.contains(HardwareMemoryTier.balanced24To36GB.rawValue))
        } else {
            Issue.record("Expected status card.")
        }
    }

    // MARK: - 2. Reject Legacy Admin Commands & Non-Owner Group Sabotage

    @Test
    func `EmergencyCommandRouter ignores legacy commands and blocks non-owner group mutations with zero side effects`(
    ) async {
        let incognito = StubIncognitoState()
        let router = makeRouter(incognito: incognito)
        let group = "onebot:group:9001"

        for legacy in ["/admin", "/reset", "/eval 1+1", "/config", "你好呀"] {
            let res = await router.handle(
                text: legacy,
                channelKey: group,
                isGroupChat: true,
                isFromOwner: true,
                now: baseNow,
            )
            #expect(res == .notEmergencyCommand)
        }

        // Non-owner in group attempting /暂停, /恢复, /无痕 MUST be rejected with zero state mutation.
        for (cmdText, expected) in [("/暂停", EmergencyCommandKind.pause), ("/恢复", .resume), ("/无痕", .incognito)] {
            let res = await router.handle(
                text: cmdText,
                channelKey: group,
                isGroupChat: true,
                isFromOwner: false,
                now: baseNow,
            )
            #expect(res == .rejectedUnauthorized(command: expected))
        }
        #expect(await incognito.active == false)
        #expect(await router.isChannelPaused(channelKey: group, now: baseNow) == false)

        // Invalid /暂停 argument does not mutate pause state.
        let badPause = await router.handle(
            text: "/暂停 -5",
            channelKey: group,
            isGroupChat: true,
            isFromOwner: true,
            now: baseNow,
        )
        if case let .handled(.pause, reply) = badPause {
            #expect(reply.contains("用法"))
        } else {
            Issue.record("Expected usage hint")
        }
        #expect(await router.isChannelPaused(channelKey: group, now: baseNow) == false)
    }
}
