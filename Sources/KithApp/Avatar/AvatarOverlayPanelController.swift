// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import AppKit
import Foundation
import KithContracts
import Observation
import SwiftUI

/// Headless-testable controller for the transparent click-through desktop avatar overlay `NSPanel`.
/// Decoupled from `AppActivationCoordinator`: never modifies `.accessory` / `.regular` activation policy.
@Observable
@MainActor
public final class AvatarOverlayPanelController {
    public private(set) var geometry: AvatarOverlayGeometry
    public private(set) var visibilityPolicy: AvatarVisibilityPolicy
    public let playbackController: AvatarPlaybackController
    public private(set) var isVisible: Bool
    public private(set) var ignoresMouseEvents: Bool
    public private(set) var isOptionKeyHeld: Bool

    @ObservationIgnored private let baseSize: CGSize
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var contentBuilder: (() -> AnyView)?
    @ObservationIgnored private var globalFlagsMonitor: Any?
    @ObservationIgnored private var localFlagsMonitor: Any?

    public init(
        initialGeometry: AvatarOverlayGeometry = AvatarOverlayGeometry(),
        visibilityPolicy: AvatarVisibilityPolicy = AvatarVisibilityPolicy(),
        playbackController: AvatarPlaybackController = AvatarPlaybackController(),
        isVisible: Bool = false,
        contentBuilder: (() -> AnyView)? = nil,
    ) {
        geometry = initialGeometry
        self.visibilityPolicy = visibilityPolicy
        self.playbackController = playbackController
        self.isVisible = isVisible
        ignoresMouseEvents = true
        isOptionKeyHeld = false
        let divisor = initialGeometry.scale > 0 ? initialGeometry.scale : 1.0
        baseSize = CGSize(
            width: initialGeometry.frame.width / divisor,
            height: initialGeometry.frame.height / divisor,
        )
        self.contentBuilder = contentBuilder
    }

    isolated deinit {
        stopOptionKeyMonitoring()
    }

    public var hasInstantiatedPanel: Bool { panel != nil }
    public var isMonitoringOptionKey: Bool { globalFlagsMonitor != nil || localFlagsMonitor != nil }

    public var panelSharingType: NSWindow.SharingType {
        visibilityPolicy.hideDuringScreenSharing ? .none : .readOnly
    }

    public func setContent(@ViewBuilder _ builder: @escaping () -> some View) {
        contentBuilder = { AnyView(builder()) }
        if let panel {
            panel.contentView = makeTransparentHostingView(rootView: AnyView(builder()))
        }
    }

    public func show(presentPanel: Bool = false) {
        isVisible = true
        guard presentPanel else { return }
        let target = ensurePanel()
        if !playbackController.state.isHiddenByStealthPolicy {
            target.orderFrontRegardless()
        }
    }

    public func hide() {
        isVisible = false
        stopOptionKeyMonitoring()
        panel?.orderOut(nil)
    }

    public func updateVisibilityPolicy(
        _ policy: AvatarVisibilityPolicy,
        isFrontmostAppFullScreen: Bool = false,
        isScreenSharingActive: Bool = false,
    ) {
        visibilityPolicy = policy
        if policy.stayPutLocked {
            ignoresMouseEvents = true
            playbackController.setInteractiveMode(false)
            panel?.ignoresMouseEvents = true
        } else {
            applyOptionInteractivity(isPressed: isOptionKeyHeld)
        }
        reconcileStealth(
            isFrontmostAppFullScreen: isFrontmostAppFullScreen,
            isScreenSharingActive: isScreenSharingActive,
        )
    }

    /// Toggles temporary interactive drag/resize when Option (`⌥`) is held, unless `stayPutLocked` is active.
    public func handleOptionModifierChanged(_ isPressed: Bool) {
        isOptionKeyHeld = isPressed
        applyOptionInteractivity(isPressed: isPressed)
    }

    /// Translates the overlay with display clamping and 18pt magnetic edge snapping (no-op when `stayPutLocked`).
    public func applyDrag(
        deltaX: Double,
        deltaY: Double,
        within displays: [AvatarDisplayBounds],
        snapThreshold: Double = 18.0,
    ) {
        guard !visibilityPolicy.stayPutLocked else { return }
        let dx = deltaX.isFinite ? deltaX : 0.0
        let dy = deltaY.isFinite ? deltaY : 0.0
        let moved = AvatarRect(
            x: geometry.frame.x + dx,
            y: geometry.frame.y + dy,
            width: geometry.frame.width,
            height: geometry.frame.height,
        )
        let clamped = AvatarOverlayGeometryPolicy.clampToAvailableDisplays(frame: moved, displays: displays)
        let targetDisplay = displays.first { $0.id == clamped.displayID }
        let snapped: (frame: AvatarRect, snappedEdge: AvatarSnappedEdge?) = if let targetDisplay {
            AvatarOverlayGeometryPolicy.snapToEdges(
                frame: clamped.frame,
                within: targetDisplay.visibleFrame,
                threshold: snapThreshold,
            )
        } else {
            (clamped.frame, nil)
        }
        geometry = AvatarOverlayGeometry(
            frame: snapped.frame,
            scale: geometry.scale,
            snappedEdge: snapped.snappedEdge,
            displayID: clamped.displayID,
        )
        syncPanelFrame()
    }

    /// Proportionally scales the overlay within `0.5...2.5` while keeping its center anchored and on-screen.
    public func applyScale(_ nextScale: Double, within displays: [AvatarDisplayBounds]) {
        guard !visibilityPolicy.stayPutLocked else { return }
        let safeScale = nextScale.isFinite ? nextScale : geometry.scale
        let clampedScale = min(AvatarOverlayGeometry.maxScale, max(AvatarOverlayGeometry.minScale, safeScale))
        let nextW = max(AvatarRect.minimumSide, baseSize.width * clampedScale)
        let nextH = max(AvatarRect.minimumSide, baseSize.height * clampedScale)
        let resized = AvatarRect(
            x: geometry.frame.midX - nextW * 0.5,
            y: geometry.frame.midY - nextH * 0.5,
            width: nextW,
            height: nextH,
        )
        let clamped = AvatarOverlayGeometryPolicy.clampToAvailableDisplays(frame: resized, displays: displays)
        geometry = AvatarOverlayGeometry(
            frame: clamped.frame,
            scale: clampedScale,
            snappedEdge: nil,
            displayID: clamped.displayID,
        )
        syncPanelFrame()
    }

    /// Recovers the avatar onto an active display when monitors are added, reordered, or unplugged.
    public func reconcileDisplays(_ displays: [AvatarDisplayBounds]) {
        let clamped = AvatarOverlayGeometryPolicy.clampToAvailableDisplays(frame: geometry.frame, displays: displays)
        geometry = AvatarOverlayGeometry(
            frame: clamped.frame,
            scale: geometry.scale,
            snappedEdge: geometry.snappedEdge,
            displayID: clamped.displayID,
        )
        syncPanelFrame()
    }

    /// Updates stealth visibility and screen-sharing invisibility (`sharingType = .none`) deterministically.
    public func reconcileStealth(isFrontmostAppFullScreen: Bool, isScreenSharingActive: Bool) {
        let shouldHide = AvatarOverlayGeometryPolicy.shouldHideAvatar(
            policy: visibilityPolicy,
            isFrontmostAppFullScreen: isFrontmostAppFullScreen,
            isScreenSharingActive: isScreenSharingActive,
        )
        playbackController.setStealthHidden(shouldHide)
        panel?.sharingType = panelSharingType
        if shouldHide {
            panel?.orderOut(nil)
        } else if isVisible {
            panel?.orderFrontRegardless()
        }
    }

    /// Registers global + local `.flagsChanged` monitors so holding `⌥` unlocks drag/resize without app focus.
    public func startOptionKeyMonitoring() {
        guard globalFlagsMonitor == nil, localFlagsMonitor == nil else { return }
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let isOptionPressed = event.modifierFlags.contains(.option)
            Task { @MainActor [weak self] in
                self?.handleOptionModifierChanged(isOptionPressed)
            }
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let isOptionPressed = event.modifierFlags.contains(.option)
            Task { @MainActor [weak self] in
                self?.handleOptionModifierChanged(isOptionPressed)
            }
            return event
        }
    }

    /// Removes active Option-key `NSEvent` monitors cleanly (zero leaks).
    public func stopOptionKeyMonitoring() {
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
    }

    @discardableResult
    public func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let frameRect = NSRect(
            x: geometry.frame.x,
            y: geometry.frame.y,
            width: geometry.frame.width,
            height: geometry.frame.height,
        )
        let created = NSPanel(
            contentRect: frameRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = false
        created.isFloatingPanel = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.ignoresMouseEvents = ignoresMouseEvents
        created.sharingType = panelSharingType
        created.contentView = makeTransparentHostingView(rootView: contentBuilder?() ?? AnyView(EmptyView()))
        panel = created
        return created
    }

    /// Enumerates live macOS displays into pure `AvatarDisplayBounds` values.
    public static func currentSystemDisplays() -> [AvatarDisplayBounds] {
        let screens = NSScreen.screens
        let primaryScreen = screens.first
        return screens.enumerated().map { index, screen in
            let vf = screen.visibleFrame
            return AvatarDisplayBounds(
                id: "display-\(index)",
                visibleFrame: AvatarRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height),
                isPrimary: screen == primaryScreen,
            )
        }
    }

    private func applyOptionInteractivity(isPressed: Bool) {
        let interactive = isPressed && !visibilityPolicy.stayPutLocked
        ignoresMouseEvents = !interactive
        playbackController.setInteractiveMode(interactive)
        panel?.ignoresMouseEvents = ignoresMouseEvents
    }

    private func syncPanelFrame() {
        panel?.setFrame(
            NSRect(
                x: geometry.frame.x,
                y: geometry.frame.y,
                width: geometry.frame.width,
                height: geometry.frame.height,
            ),
            display: true,
        )
    }

    private func makeTransparentHostingView(rootView: AnyView) -> NSView {
        let view = KithFirstMouseHostingView(rootView: rootView)
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = CGColor.clear
        return view
    }
}
