// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Strictly limited 4-command emergency allowlist handled at zero LLM cost across all channels.
public enum EmergencyCommandKind: String, Sendable, Equatable, Codable, CaseIterable {
    case incognito = "/无痕"
    case pause = "/暂停"
    case resume = "/恢复"
    case status = "/状态"
}

/// Requested state transition for `/无痕`.
public enum IncognitoCommandAction: Sendable, Equatable {
    case toggle
    case enable
    case disable
}

/// Per-channel pause state managed by `EmergencyCommandRouter`.
public enum ChannelPauseState: Sendable, Equatable {
    case active
    case pausedIndefinitely
    case pausedUntil(Date)
}

/// Sanitized, zero-network status card payload rendered for `/状态`.
public struct EmergencyStatusSnapshot: Sendable, Equatable {
    public let incognitoActive: Bool
    public let pausedUntil: Date?
    public let isIndefinitelyPaused: Bool
    public let primaryModelName: String
    public let fallbackModelName: String?
    public let dailyMainSpentUSD: Double
    public let dailyMainLimitUSD: Double
    public let isBudgetTripped: Bool
    public let hardwareTier: HardwareMemoryTier

    public init(
        incognitoActive: Bool,
        pausedUntil: Date?,
        isIndefinitelyPaused: Bool,
        primaryModelName: String,
        fallbackModelName: String?,
        dailyMainSpentUSD: Double,
        dailyMainLimitUSD: Double,
        isBudgetTripped: Bool,
        hardwareTier: HardwareMemoryTier,
    ) {
        self.incognitoActive = incognitoActive
        self.pausedUntil = pausedUntil
        self.isIndefinitelyPaused = isIndefinitelyPaused
        self.primaryModelName = primaryModelName
        self.fallbackModelName = fallbackModelName
        self.dailyMainSpentUSD = dailyMainSpentUSD
        self.dailyMainLimitUSD = dailyMainLimitUSD
        self.isBudgetTripped = isBudgetTripped
        self.hardwareTier = hardwareTier
    }
}

/// Pure `Sendable` integration hooks decoupling `EmergencyCommandRouter` from `KithMemory`/`KithCore`.
public struct EmergencyCommandHooks: Sendable {
    public let toggleIncognito: @Sendable (_ channelKey: String, _ action: IncognitoCommandAction) async -> Bool
    public let statusProvider: @Sendable (_ channelKey: String, _ pauseState: ChannelPauseState, _ now: Date) async
        -> EmergencyStatusSnapshot

    public init(
        toggleIncognito: @escaping @Sendable (_ channelKey: String, _ action: IncognitoCommandAction) async -> Bool,
        statusProvider: @escaping @Sendable (_ channelKey: String, _ pauseState: ChannelPauseState, _ now: Date) async
            -> EmergencyStatusSnapshot,
    ) {
        self.toggleIncognito = toggleIncognito
        self.statusProvider = statusProvider
    }
}

/// Result returned by `EmergencyCommandRouter.handle(...)`.
public enum EmergencyCommandResult: Sendable, Equatable {
    case notEmergencyCommand
    case handled(command: EmergencyCommandKind, replyText: String)
    case rejectedUnauthorized(command: EmergencyCommandKind)
}

/// Top-priority, zero-LLM-token router handling exclusively `/无痕`, `/暂停`, `/恢复`, and `/状态`.
/// Blocks non-owner group mutation commands and rejects all legacy admin commands.
public actor EmergencyCommandRouter {
    public static let maxTimedPauseMinutes = 10080

    private let hooks: EmergencyCommandHooks
    private var pauseStates: [String: ChannelPauseState] = [:]

    public init(hooks: EmergencyCommandHooks) {
        self.hooks = hooks
    }

    /// Evaluates inbound text; intercepts only the 4 emergency commands before any LLM routing occurs.
    public func handle(
        text: String,
        channelKey: String,
        isGroupChat: Bool,
        isFromOwner: Bool,
        now: Date = Date(),
    ) async -> EmergencyCommandResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return .notEmergencyCommand }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let head = tokens.first, let command = EmergencyCommandKind(rawValue: head) else {
            return .notEmergencyCommand
        }

        // Group anti-sabotage: only the owner may mutate incognito/pause/resume state in groups.
        if isGroupChat, !isFromOwner, command != .status {
            return .rejectedUnauthorized(command: command)
        }

        let args = Array(tokens.dropFirst())
        switch command {
        case .incognito:
            return await handleIncognito(args: args, channelKey: channelKey)
        case .pause:
            return handlePause(args: args, channelKey: channelKey, now: now)
        case .resume:
            pauseStates.removeValue(forKey: channelKey)
            return .handled(command: .resume, replyText: "已恢复本会话自动回复。")
        case .status:
            let state = pauseState(for: channelKey, now: now)
            let snapshot = await hooks.statusProvider(channelKey, state, now)
            return .handled(command: .status, replyText: Self.formatStatusCard(snapshot, now: now))
        }
    }

    /// Returns the active pause state for `channelKey`, automatically clearing expired timed pauses.
    public func pauseState(for channelKey: String, now: Date = Date()) -> ChannelPauseState {
        guard let state = pauseStates[channelKey] else { return .active }
        if case let .pausedUntil(until) = state, now >= until {
            pauseStates.removeValue(forKey: channelKey)
            return .active
        }
        return state
    }

    /// Returns `true` while automatic replies are paused for `channelKey` at `now`.
    public func isChannelPaused(channelKey: String, now: Date = Date()) -> Bool {
        pauseState(for: channelKey, now: now) != .active
    }

    // MARK: - Private Command Handlers

    private func handleIncognito(args: [String], channelKey: String) async -> EmergencyCommandResult {
        let action: IncognitoCommandAction
        if args.isEmpty {
            action = .toggle
        } else if args.count == 1 {
            switch args[0].lowercased() {
            case "开", "on", "开启":
                action = .enable
            case "关", "off", "关闭":
                action = .disable
            default:
                return .handled(command: .incognito, replyText: "用法：/无痕 或 /无痕 开|关")
            }
        } else {
            return .handled(command: .incognito, replyText: "用法：/无痕 或 /无痕 开|关")
        }

        let active = await hooks.toggleIncognito(channelKey, action)
        let reply = active
            ? "已开启无痕模式（静置 2 小时后自动退出，期间不写入长期记忆）。"
            : "已关闭无痕模式，恢复正常记忆陪伴。"
        return .handled(command: .incognito, replyText: reply)
    }

    private func handlePause(args: [String], channelKey: String, now: Date) -> EmergencyCommandResult {
        if args.isEmpty {
            pauseStates[channelKey] = .pausedIndefinitely
            return .handled(command: .pause, replyText: "已暂停本会话自动回复，发送 /恢复 即可随时继续。")
        }
        guard args.count == 1,
              let minutes = Int(args[0]),
              (1 ... Self.maxTimedPauseMinutes).contains(minutes)
        else {
            return .handled(command: .pause, replyText: "用法：/暂停 或 /暂停 <1–\(Self.maxTimedPauseMinutes) 分钟>")
        }
        let until = now.addingTimeInterval(TimeInterval(minutes) * 60.0)
        pauseStates[channelKey] = .pausedUntil(until)
        return .handled(
            command: .pause,
            replyText: "已暂停本会话自动回复 \(minutes) 分钟，到期后自动恢复，也可随时发送 /恢复。",
        )
    }

    private static func formatStatusCard(_ snap: EmergencyStatusSnapshot, now: Date) -> String {
        let incognitoLine = "无痕模式：\(snap.incognitoActive ? "已开启" : "未开启")"
        let pauseLine: String
        if snap.isIndefinitelyPaused {
            pauseLine = "自动回复：已持久暂停"
        } else if let until = snap.pausedUntil, until > now {
            let remainingMinutes = max(1, Int(ceil(until.timeIntervalSince(now) / 60.0)))
            pauseLine = "自动回复：暂停中（约剩 \(remainingMinutes) 分钟）"
        } else {
            pauseLine = "自动回复：正常"
        }

        let modelLine = if let fallback = snap.fallbackModelName, !fallback.isEmpty {
            "推理引擎：主力 \(snap.primaryModelName) / 备用 \(fallback)"
        } else {
            "推理引擎：主力 \(snap.primaryModelName)"
        }

        let ratioPct = snap.dailyMainLimitUSD > 0
            ? Int((snap.dailyMainSpentUSD / snap.dailyMainLimitUSD * 100.0).rounded())
            : 0
        let spentStr = String(format: "%.4f", snap.dailyMainSpentUSD)
        let limitStr = String(format: "%.4f", snap.dailyMainLimitUSD)
        let tripSuffix = snap.isBudgetTripped ? "（已硬熔断，需手动解锁）" : ""
        let budgetLine = "今日主预算：\(ratioPct)%（\(spentStr) / \(limitStr) USD）\(tripSuffix)"
        let tierLine = "硬件内存档位：\(snap.hardwareTier.rawValue)"

        return [incognitoLine, pauseLine, modelLine, budgetLine, tierLine].joined(separator: "\n")
    }
}
