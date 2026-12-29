// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import AppKit
import Foundation
import Observation
import SwiftUI

/// Persistable geometry for the non-activating corner quick panel.
public struct FloatingPanelFrame: Sendable, Equatable, Codable {
    public let originX: Double
    public let originY: Double
    public let width: Double
    public let height: Double

    public static let defaultFrame = FloatingPanelFrame(originX: 0, originY: 0, width: 360, height: 440)

    public init(originX: Double = 0, originY: Double = 0, width: Double = 360, height: Double = 440) {
        self.originX = originX.isFinite ? originX : 0
        self.originY = originY.isFinite ? originY : 0
        self.width = (width.isFinite && width >= 240) ? width : 360
        self.height = (height.isFinite && height >= 260) ? height : 440
    }

    public var cgRect: CGRect { CGRect(x: originX, y: originY, width: width, height: height) }
}

/// Pure `Sendable` state for the floating quick panel (headless-testable without instantiating AppKit windows).
public struct FloatingPanelState: Sendable, Equatable {
    public var isVisible: Bool
    public var isPinned: Bool
    public var activeCharacterID: String?
    public var draftText: String
    public var frame: FloatingPanelFrame

    public init(
        isVisible: Bool = false,
        isPinned: Bool = false,
        activeCharacterID: String? = nil,
        draftText: String = "",
        frame: FloatingPanelFrame = .defaultFrame,
    ) {
        self.isVisible = isVisible
        self.isPinned = isPinned
        self.activeCharacterID = activeCharacterID
        self.draftText = draftText
        self.frame = frame
    }

    @discardableResult
    public mutating func show(characterID: String? = nil) -> Bool {
        if let characterID { activeCharacterID = characterID }
        let changed = !isVisible
        isVisible = true
        return changed
    }

    @discardableResult
    public mutating func hide() -> Bool {
        let changed = isVisible
        isVisible = false
        return changed
    }

    @discardableResult
    public mutating func toggle(characterID: String? = nil) -> Bool {
        isVisible ? hide() : show(characterID: characterID)
    }

    public mutating func setPinned(_ pinned: Bool) { isPinned = pinned }
    public mutating func togglePinned() { isPinned.toggle() }

    /// Auto-hides the panel on focus loss only when unpinned, preserving unsent `draftText`.
    @discardableResult
    public mutating func handleWindowDidResignKey() -> Bool {
        guard isVisible, !isPinned else { return false }
        isVisible = false
        return true
    }

    public mutating func updateDraft(_ text: String) { draftText = text }
    public mutating func clearDraft() { draftText = "" }
}

/// Pure transition helpers returning updated state and whether window visibility should be synchronized.
public enum FloatingPanelStateMachine: Sendable {
    public static func show(
        _ state: FloatingPanelState,
        characterID: String? = nil,
    ) -> (state: FloatingPanelState, visibilityChanged: Bool) {
        var next = state
        return (next, next.show(characterID: characterID))
    }

    public static func hide(_ state: FloatingPanelState) -> (state: FloatingPanelState, visibilityChanged: Bool) {
        var next = state
        return (next, next.hide())
    }

    public static func resignKey(_ state: FloatingPanelState) -> (state: FloatingPanelState, didAutoHide: Bool) {
        var next = state
        return (next, next.handleWindowDidResignKey())
    }
}

/// Hosting view overriding `acceptsFirstMouse` so clicks on a non-activating floating panel act immediately.
public final class KithFirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Weak `NSWindowDelegate` bridge forwarding resign-key and frame changes to `FloatingQuickPanelController`.
@MainActor
private final class FloatingPanelDelegateProxy: NSObject, NSWindowDelegate {
    weak var controller: FloatingQuickPanelController?

    init(controller: FloatingQuickPanelController) {
        self.controller = controller
    }

    func windowDidResignKey(_ notification: Notification) {
        controller?.handleResignKey()
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        controller?.syncFrameFromWindow(window.frame)
    }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        controller?.syncFrameFromWindow(window.frame)
    }
}

/// Thin AppKit controller for the non-activating corner quick panel.
/// Decoupled from `AppActivationCoordinator`: toggling this panel never alters `.accessory` / `.regular`.
@Observable
@MainActor
public final class FloatingQuickPanelController {
    public private(set) var state: FloatingPanelState

    private var panel: NSPanel?
    private var delegateProxy: FloatingPanelDelegateProxy?
    private var contentBuilder: (() -> AnyView)?

    public init(initialState: FloatingPanelState = FloatingPanelState(), contentBuilder: (() -> AnyView)? = nil) {
        state = initialState
        self.contentBuilder = contentBuilder
    }

    public var hasInstantiatedPanel: Bool { panel != nil }

    public func setContent(@ViewBuilder _ builder: @escaping () -> some View) {
        contentBuilder = { AnyView(builder()) }
        if let panel {
            panel.contentView = KithFirstMouseHostingView(rootView: AnyView(builder()))
        }
    }

    public func show(characterID: String? = nil, presentPanel: Bool = false) {
        state.show(characterID: characterID)
        guard presentPanel else { return }
        let target = ensurePanel()
        target.orderFrontRegardless()
        target.makeKey()
    }

    public func hide() {
        state.hide()
        panel?.orderOut(nil)
    }

    public func toggle(characterID: String? = nil, presentPanel: Bool = false) {
        if state.isVisible { hide() } else { show(characterID: characterID, presentPanel: presentPanel) }
    }

    public func setPinned(_ pinned: Bool) { state.setPinned(pinned) }
    public func togglePinned() { state.togglePinned() }
    public func updateDraft(_ text: String) { state.updateDraft(text) }
    public func clearDraft() { state.clearDraft() }

    /// Invoked on focus loss; auto-hides only when unpinned while preserving unsent draft text.
    @discardableResult
    public func handleResignKey() -> Bool {
        let didHide = state.handleWindowDidResignKey()
        if didHide { panel?.orderOut(nil) }
        return didHide
    }

    func syncFrameFromWindow(_ rect: CGRect) {
        state.frame = FloatingPanelFrame(
            originX: rect.origin.x,
            originY: rect.origin.y,
            width: rect.size.width,
            height: rect.size.height,
        )
    }

    @discardableResult
    public func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let created = NSPanel(
            contentRect: state.frame.cgRect,
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false,
        )
        created.titleVisibility = .hidden
        created.titlebarAppearsTransparent = true
        created.isFloatingPanel = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.isOpaque = false
        created.backgroundColor = .clear
        created.contentView = KithFirstMouseHostingView(rootView: contentBuilder?() ?? AnyView(EmptyView()))
        let proxy = FloatingPanelDelegateProxy(controller: self)
        created.delegate = proxy
        delegateProxy = proxy
        panel = created
        return created
    }
}
