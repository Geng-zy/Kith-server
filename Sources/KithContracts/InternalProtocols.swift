// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Five HEVC-with-Alpha animation slots for the transparent desktop avatar.
public enum AvatarSlot: String, Sendable, Hashable, Codable, CaseIterable {
    case idle
    case speaking
    case listening
    case thinking
    case sleeping
}

/// Minimal internal abstraction for equal multi-channel IM adapters (no third-party plugin framework).
public protocol ChannelAdapter: Sendable {
    var id: String { get }
    var caps: ChannelCaps { get }

    func start(eventHandler: @escaping @Sendable (ChannelEvent) async -> Void) async throws
    func stop() async
    func send(_ message: ChannelMessage) async -> DeliveryOutcome
    func recall(messageID: String, in channelID: ChannelEntityID) async -> DeliveryOutcome
    func sendTyping(in channelID: ChannelEntityID) async throws
}

/// Minimal internal abstraction for cloud and on-device MLX inference providers.
public protocol LLMProvider: Sendable {
    var id: String { get }
    var capabilities: LLMCapabilities { get }

    func streamCompletion(_ request: LLMRequest) -> AsyncThrowingStream<LLMChunk, Error>
}

/// Minimal internal abstraction for the transparent macOS desktop avatar renderer.
public protocol AvatarRenderer: Sendable {
    func loadSlot(_ slot: AvatarSlot, videoURL: URL) async throws
    func transition(to slot: AvatarSlot) async
    func setInteractiveMode(_ enabled: Bool) async
}
