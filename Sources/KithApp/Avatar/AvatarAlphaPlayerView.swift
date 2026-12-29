// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import AppKit
import AVFoundation
import Foundation
import KithContracts
import Observation
import SwiftUI

/// Headless-testable `@MainActor` controller managing 5 HEVC-with-Alpha avatar slots and fallback placeholder state.
@Observable
@MainActor
public final class AvatarPlaybackController {
    public static let allowedVideoExtensions: Set<String> = ["mov", "mp4"]

    public private(set) var state: AvatarPlaybackState
    public private(set) var slotVideoURLs: [AvatarSlot: URL] = [:]

    public init(initialState: AvatarPlaybackState = AvatarPlaybackState()) {
        state = initialState
    }

    public var currentVideoURL: URL? {
        slotVideoURLs[state.activeSlot]
    }

    /// Registers a local `.mov` / `.mp4` HEVC-with-Alpha loop asset for one of the 5 avatar slots.
    public func loadSlot(_ slot: AvatarSlot, videoURL: URL) throws {
        guard videoURL.isFileURL else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "Avatar slot video URL must be a local file URL.",
                isRetryable: false,
            )
        }
        let ext = videoURL.pathExtension.lowercased()
        let stem = videoURL.deletingPathExtension().lastPathComponent
        guard Self.allowedVideoExtensions.contains(ext), !stem.isEmpty, !stem.hasPrefix(".") else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "Unsupported avatar video filename or extension '.\(ext)'; expected .mov or .mp4.",
                isRetryable: false,
            )
        }
        slotVideoURLs[slot] = videoURL
        state.loadedSlots = AvatarSlot.allCases.filter { slotVideoURLs[$0] != nil }
    }

    public func unloadSlot(_ slot: AvatarSlot) {
        slotVideoURLs.removeValue(forKey: slot)
        state.loadedSlots = AvatarSlot.allCases.filter { slotVideoURLs[$0] != nil }
    }

    public func transition(to slot: AvatarSlot) {
        state.activeSlot = slot
    }

    public func updateAudioEnvelope(_ level: Double, isSpeakingActive: Bool) {
        let clamped = level.isFinite ? min(1.0, max(0.0, level)) : 0.0
        state.audioEnvelopeLevel = clamped
        state.activeSlot = AvatarOverlayGeometryPolicy.resolveEnvelopeSlot(
            currentSlot: state.activeSlot,
            isSpeakingActive: isSpeakingActive,
            envelopeLevel: clamped,
        )
    }

    public func setInteractiveMode(_ enabled: Bool) {
        state.isInteractiveModeEnabled = enabled
    }

    public func setStealthHidden(_ hidden: Bool) {
        state.isHiddenByStealthPolicy = hidden
    }
}

/// `Sendable` bridge conforming `AvatarPlaybackController` to the core `AvatarRenderer` protocol without warnings.
public struct AvatarRendererAdapter: AvatarRenderer, Sendable {
    private let controller: AvatarPlaybackController

    public init(controller: AvatarPlaybackController) {
        self.controller = controller
    }

    public func loadSlot(_ slot: AvatarSlot, videoURL: URL) async throws {
        try await MainActor.run {
            try controller.loadSlot(slot, videoURL: videoURL)
        }
    }

    public func transition(to slot: AvatarSlot) async {
        await MainActor.run {
            controller.transition(to: slot)
        }
    }

    public func setInteractiveMode(_ enabled: Bool) async {
        await MainActor.run {
            controller.setInteractiveMode(enabled)
        }
    }
}

/// Transparent AppKit host view backing an `AVPlayerLayer` with `AVQueuePlayer` + `AVPlayerLooper`.
@MainActor
final class AvatarAlphaLayerHostView: NSView {
    private let playerLayer = AVPlayerLayer()
    private var queuePlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var loadedURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = CGColor.clear
        playerLayer.isOpaque = false
        playerLayer.backgroundColor = CGColor.clear
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func update(videoURL: URL, isPlaying: Bool) {
        if loadedURL != videoURL {
            teardownPlayer()
            let asset = AVURLAsset(url: videoURL)
            let item = AVPlayerItem(asset: asset)
            let queue = AVQueuePlayer(playerItem: item)
            queue.isMuted = true
            queue.actionAtItemEnd = .none
            let loop = AVPlayerLooper(player: queue, templateItem: item)
            playerLayer.player = queue
            queuePlayer = queue
            looper = loop
            loadedURL = videoURL
        }
        if isPlaying {
            queuePlayer?.play()
        } else {
            queuePlayer?.pause()
        }
    }

    func teardownPlayer() {
        queuePlayer?.pause()
        looper?.disableLooping()
        playerLayer.player = nil
        looper = nil
        queuePlayer = nil
        loadedURL = nil
    }
}

/// SwiftUI bridge rendering a transparent HEVC-with-Alpha loop layer without rebuilding on unrelated updates.
public struct AvatarAlphaLayerRepresentable: NSViewRepresentable {
    private let videoURL: URL
    private let isPlaying: Bool

    public init(videoURL: URL, isPlaying: Bool = true) {
        self.videoURL = videoURL
        self.isPlaying = isPlaying
    }

    public func makeNSView(context: Context) -> NSView {
        let view = AvatarAlphaLayerHostView(frame: .zero)
        view.update(videoURL: videoURL, isPlaying: isPlaying)
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        guard let host = nsView as? AvatarAlphaLayerHostView else { return }
        host.update(videoURL: videoURL, isPlaying: isPlaying)
    }

    public static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        guard let host = nsView as? AvatarAlphaLayerHostView else { return }
        host.teardownPlayer()
    }
}

/// Built-in zero-asset transparent breathing luminous orb rendered when a slot has no custom HEVC video.
public struct AvatarPlaceholderOrbView: View {
    private let activeSlot: AvatarSlot
    private let audioEnvelopeLevel: Double
    private let palette: ResolvedThemePalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(activeSlot: AvatarSlot, audioEnvelopeLevel: Double, palette: ResolvedThemePalette) {
        self.activeSlot = activeSlot
        self.audioEnvelopeLevel = audioEnvelopeLevel
        self.palette = palette
    }

    public var body: some View {
        let pulseScale = reduceMotion ? 1.0 : (1.0 + audioEnvelopeLevel * 0.14)
        let innerOpacity = activeSlot == .sleeping ? 0.35 : 0.72
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            palette.accent.swiftUIColor.opacity(0.45),
                            palette.glassTint.swiftUIColor.opacity(0.18),
                            Color.clear,
                        ],
                        center: .center,
                        startRadius: 8,
                        endRadius: 84,
                    ),
                )
                .scaleEffect(pulseScale)
            Circle()
                .fill(palette.accent.swiftUIColor.opacity(innerOpacity))
                .frame(width: 68, height: 68)
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(palette.isDark ? 0.45 : 0.65), lineWidth: 1.5),
                )
                .scaleEffect(reduceMotion ? 1.0 : (1.0 + audioEnvelopeLevel * 0.08))
            Image(systemName: Self.slotIconName(activeSlot))
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color.white)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: audioEnvelopeLevel)
    }

    static func slotIconName(_ slot: AvatarSlot) -> String {
        switch slot {
        case .idle: "sparkles"
        case .speaking: "waveform"
        case .listening: "ear.badge.waveform"
        case .thinking: "ellipsis"
        case .sleeping: "moon.zzz.fill"
        }
    }
}

/// Top-level transparent desktop avatar view switching smoothly across 5 slots with interactive drag outline.
public struct AvatarAlphaPlayerView: View {
    private let controller: AvatarPlaybackController
    private let palette: ResolvedThemePalette

    public init(controller: AvatarPlaybackController, palette: ResolvedThemePalette) {
        self.controller = controller
        self.palette = palette
    }

    public var body: some View {
        let state = controller.state
        ZStack {
            if let videoURL = controller.currentVideoURL {
                AvatarAlphaLayerRepresentable(
                    videoURL: videoURL,
                    isPlaying: !state.isHiddenByStealthPolicy,
                )
                .transition(.opacity)
            } else {
                AvatarPlaceholderOrbView(
                    activeSlot: state.activeSlot,
                    audioEnvelopeLevel: state.audioEnvelopeLevel,
                    palette: palette,
                )
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .overlay {
            if state.isInteractiveModeEnabled {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        palette.accent.swiftUIColor.opacity(0.85),
                        style: StrokeStyle(lineWidth: 2, dash: [6, 4]),
                    )
                    .padding(4)
            }
        }
        .opacity(state.isHiddenByStealthPolicy ? 0.0 : 1.0)
        .animation(.easeInOut(duration: 0.18), value: state.activeSlot)
    }
}
