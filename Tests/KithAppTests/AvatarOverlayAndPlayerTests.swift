// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import SwiftUI
import Testing

@Suite("Phase 7 Step 35a — Desktop Transparent Avatar Player & Overlay Controller Tests")
struct AvatarOverlayAndPlayerTests {
    @Test
    @MainActor
    func `AvatarRendererAdapter loads 5 HEVC slots, rejects invalid extensions, and drives speaking envelope`(
    ) async throws {
        let controller = AvatarPlaybackController()
        let renderer: any AvatarRenderer = AvatarRendererAdapter(controller: controller)

        let idleURL = URL(fileURLWithPath: "/tmp/avatar-idle.mov")
        let speakingURL = URL(fileURLWithPath: "/tmp/avatar-speaking.mp4")
        try await renderer.loadSlot(.idle, videoURL: idleURL)
        try await renderer.loadSlot(.speaking, videoURL: speakingURL)
        #expect(controller.state.loadedSlots == [.idle, .speaking])
        #expect(controller.currentVideoURL == idleURL)

        // Reject non-video extension
        let badTextURL = URL(fileURLWithPath: "/tmp/notes.txt")
        do {
            try await renderer.loadSlot(.thinking, videoURL: badTextURL)
            Issue.record("Expected invalidContractFormat for .txt avatar asset")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }

        // Reject remote non-file URL
        let remoteURL = try #require(URL(string: "https://example.com/avatar.mov"))
        do {
            try await renderer.loadSlot(.sleeping, videoURL: remoteURL)
            Issue.record("Expected invalidContractFormat for remote avatar URL")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }

        // Transition across all 5 slots (unloaded slots gracefully resolve currentVideoURL == nil for placeholder orb)
        for slot in AvatarSlot.allCases {
            await renderer.transition(to: slot)
            #expect(controller.state.activeSlot == slot)
        }
        #expect(controller.currentVideoURL == nil)

        // Audio envelope transitions idle <-> speaking and clamps out-of-range values
        await renderer.transition(to: .idle)
        controller.updateAudioEnvelope(0.65, isSpeakingActive: true)
        #expect(controller.state.activeSlot == .speaking)
        #expect(controller.state.audioEnvelopeLevel == 0.65)

        controller.updateAudioEnvelope(0.02, isSpeakingActive: true)
        #expect(controller.state.activeSlot == .idle)

        controller.updateAudioEnvelope(9.0, isSpeakingActive: false)
        #expect(controller.state.audioEnvelopeLevel == 1.0)
        #expect(controller.state.activeSlot == .idle)

        await renderer.setInteractiveMode(true)
        #expect(controller.state.isInteractiveModeEnabled)
        await renderer.setInteractiveMode(false)
        #expect(!controller.state.isInteractiveModeEnabled)
    }

    @Test
    @MainActor
    func `Overlay defaults click-through, unlocks on Option key, respects stayPutLocked, snaps 18pt, and recovers off-screen displays`(
    ) async {
        let primary = AvatarDisplayBounds(
            id: "primary",
            visibleFrame: AvatarRect(x: 0, y: 0, width: 1920, height: 1080),
            isPrimary: true,
        )
        let external = AvatarDisplayBounds(
            id: "external",
            visibleFrame: AvatarRect(x: 1920, y: 0, width: 1440, height: 900),
            isPrimary: false,
        )

        let activation = AppActivationCoordinator()
        let initialGeometry = AvatarOverlayGeometry(
            frame: AvatarRect(x: 1400, y: 200, width: 240, height: 240),
            scale: 1.0,
            displayID: primary.id,
        )
        let overlay = AvatarOverlayPanelController(initialGeometry: initialGeometry)

        // Default click-through and decoupled from AppActivationCoordinator
        #expect(overlay.ignoresMouseEvents)
        #expect(!overlay.playbackController.state.isInteractiveModeEnabled)
        #expect(await activation.activationPolicy() == .accessory)

        // Option key temporarily unlocks drag/resize and restores click-through on release
        overlay.handleOptionModifierChanged(true)
        #expect(!overlay.ignoresMouseEvents)
        #expect(overlay.playbackController.state.isInteractiveModeEnabled)
        overlay.handleOptionModifierChanged(false)
        #expect(overlay.ignoresMouseEvents)
        #expect(!overlay.playbackController.state.isInteractiveModeEnabled)

        // "Stay-put lock" keeps click-through even while Option key is held and blocks drags
        overlay.updateVisibilityPolicy(AvatarVisibilityPolicy(stayPutLocked: true))
        overlay.handleOptionModifierChanged(true)
        #expect(overlay.ignoresMouseEvents)
        #expect(!overlay.playbackController.state.isInteractiveModeEnabled)
        let lockedX = overlay.geometry.frame.x
        overlay.applyDrag(deltaX: 120, deltaY: 0, within: [primary])
        #expect(overlay.geometry.frame.x == lockedX)

        // Unlock and drag within 10pt of trailing edge -> snaps cleanly flush to 1920 with .trailing
        overlay.updateVisibilityPolicy(AvatarVisibilityPolicy(stayPutLocked: false))
        overlay.handleOptionModifierChanged(false)
        // Start at x = 1400 (maxX = 1640), drag +270 -> maxX = 1910 (10pt from 1920 <= 18pt threshold)
        overlay.applyDrag(deltaX: 270, deltaY: 0, within: [primary])
        #expect(overlay.geometry.snappedEdge == .trailing)
        #expect(overlay.geometry.frame.maxX == 1920)
        #expect(overlay.geometry.displayID == primary.id)

        // Proportional scaling clamps cleanly to [0.5, 2.5]
        overlay.applyScale(4.0, within: [primary])
        #expect(overlay.geometry.scale == AvatarOverlayGeometry.maxScale)
        overlay.applyScale(0.1, within: [primary])
        #expect(overlay.geometry.scale == AvatarOverlayGeometry.minScale)
        overlay.applyScale(1.0, within: [primary])

        // Move onto external display at x = 2600, then unplug external display -> recovers inside primary visible frame
        let onExternal = AvatarOverlayPanelController(
            initialGeometry: AvatarOverlayGeometry(
                frame: AvatarRect(x: 2600, y: 120, width: 240, height: 240),
                scale: 1.0,
                displayID: external.id,
            ),
        )
        onExternal.reconcileDisplays([primary, external])
        #expect(onExternal.geometry.displayID == external.id)
        #expect(onExternal.geometry.frame.x == 2600)

        onExternal.reconcileDisplays([primary])
        #expect(onExternal.geometry.displayID == primary.id)
        #expect(onExternal.geometry.frame.minX >= primary.visibleFrame.minX)
        #expect(onExternal.geometry.frame.maxX <= primary.visibleFrame.maxX)
        #expect(onExternal.geometry.frame.minY >= primary.visibleFrame.minY)
        #expect(onExternal.geometry.frame.maxY <= primary.visibleFrame.maxY)

        // Full-screen and screen-sharing stealth toggles hidden state & sharingType
        overlay.reconcileStealth(isFrontmostAppFullScreen: true, isScreenSharingActive: false)
        #expect(overlay.playbackController.state.isHiddenByStealthPolicy)
        #expect(overlay.panelSharingType == .none)

        overlay.reconcileStealth(isFrontmostAppFullScreen: false, isScreenSharingActive: true)
        #expect(overlay.playbackController.state.isHiddenByStealthPolicy)

        overlay.reconcileStealth(isFrontmostAppFullScreen: false, isScreenSharingActive: false)
        #expect(!overlay.playbackController.state.isHiddenByStealthPolicy)
        #expect(await activation.activationPolicy() == .accessory)
    }

    @Test
    @MainActor
    func `AvatarAlphaPlayerView builds cleanly in Light and Dark with placeholder orb and interactive outline`() throws {
        let controller = AvatarPlaybackController()
        let lightPalette = ThemeConfiguration(preset: .auroraMist).resolvedPalette(for: false)
        let darkPalette = ThemeConfiguration(preset: .midnightVelvet).resolvedPalette(for: true)

        controller.updateAudioEnvelope(0.5, isSpeakingActive: true)
        controller.setInteractiveMode(true)
        let lightView = AvatarAlphaPlayerView(controller: controller, palette: lightPalette)
        let darkView = AvatarAlphaPlayerView(controller: controller, palette: darkPalette)
        _ = lightView.body
        _ = darkView.body

        // Verify pure contract Codable round-trip and clamping on malformed decode
        let geometry = AvatarOverlayGeometry(
            frame: AvatarRect(x: 100, y: 80, width: 220, height: 220),
            scale: 1.25,
            snappedEdge: .leading,
            displayID: "primary",
        )
        let encoded = try JSONEncoder().encode(geometry)
        let decoded = try JSONDecoder().decode(AvatarOverlayGeometry.self, from: encoded)
        #expect(decoded == geometry)

        let tinyRect = AvatarRect(x: .nan, y: .infinity, width: 10, height: -5)
        #expect(tinyRect.x == 0)
        #expect(tinyRect.y == 0)
        #expect(tinyRect.width == AvatarRect.minimumSide)
        #expect(tinyRect.height == AvatarRect.minimumSide)
    }
}
