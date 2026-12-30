// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Pure `Sendable` screen-space rectangle for the transparent desktop avatar (enforcing finite values and min 64pt).
public struct AvatarRect: Sendable, Equatable, Codable, Hashable {
    public static let minimumSide: Double = 64.0

    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x.isFinite ? x : 0.0
        self.y = y.isFinite ? y : 0.0
        self.width = (width.isFinite && width >= Self.minimumSide) ? width : Self.minimumSide
        self.height = (height.isFinite && height >= Self.minimumSide) ? height : Self.minimumSide
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedX = try container.decode(Double.self, forKey: .x)
        let decodedY = try container.decode(Double.self, forKey: .y)
        let decodedWidth = try container.decode(Double.self, forKey: .width)
        let decodedHeight = try container.decode(Double.self, forKey: .height)
        self.init(x: decodedX, y: decodedY, width: decodedWidth, height: decodedHeight)
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }
}

/// Magnetic screen edge snapped by `AvatarOverlayGeometryPolicy`.
public enum AvatarSnappedEdge: String, Sendable, Equatable, Codable, Hashable {
    case leading
    case trailing
    case top
    case bottom
}

/// Snapshot of an active display's visible workspace bounds for multi-display anti-loss clamping.
public struct AvatarDisplayBounds: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let visibleFrame: AvatarRect
    public let isPrimary: Bool

    public init(id: String, visibleFrame: AvatarRect, isPrimary: Bool) {
        self.id = id
        self.visibleFrame = visibleFrame
        self.isPrimary = isPrimary
    }
}

/// Persistable geometry for the transparent desktop avatar overlay.
public struct AvatarOverlayGeometry: Sendable, Equatable, Codable {
    public static let minScale: Double = 0.5
    public static let maxScale: Double = 2.5

    public let frame: AvatarRect
    public let scale: Double
    public let snappedEdge: AvatarSnappedEdge?
    public let displayID: String?

    public init(
        frame: AvatarRect = AvatarRect(x: 1640, y: 40, width: 240, height: 240),
        scale: Double = 1.0,
        snappedEdge: AvatarSnappedEdge? = nil,
        displayID: String? = nil,
    ) {
        self.frame = frame
        let safeScale = scale.isFinite ? scale : 1.0
        self.scale = min(Self.maxScale, max(Self.minScale, safeScale))
        self.snappedEdge = snappedEdge
        self.displayID = displayID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let frame = try container.decode(AvatarRect.self, forKey: .frame)
        let scale = try container.decodeIfPresent(Double.self, forKey: .scale) ?? 1.0
        let snappedEdge = try container.decodeIfPresent(AvatarSnappedEdge.self, forKey: .snappedEdge)
        let displayID = try container.decodeIfPresent(String.self, forKey: .displayID)
        self.init(frame: frame, scale: scale, snappedEdge: snappedEdge, displayID: displayID)
    }
}

/// Visibility, stealth, and "stay-put lock" policy governing the desktop avatar overlay.
public struct AvatarVisibilityPolicy: Sendable, Equatable, Codable {
    public var hideInFullScreenApps: Bool
    public var hideDuringScreenSharing: Bool
    public var stayPutLocked: Bool

    public init(
        hideInFullScreenApps: Bool = true,
        hideDuringScreenSharing: Bool = true,
        stayPutLocked: Bool = false,
    ) {
        self.hideInFullScreenApps = hideInFullScreenApps
        self.hideDuringScreenSharing = hideDuringScreenSharing
        self.stayPutLocked = stayPutLocked
    }
}

/// Immutable playback snapshot for the 5-slot HEVC-with-Alpha desktop avatar.
public struct AvatarPlaybackState: Sendable, Equatable, Codable {
    public var activeSlot: AvatarSlot
    public var loadedSlots: [AvatarSlot]
    public var isInteractiveModeEnabled: Bool
    public var isHiddenByStealthPolicy: Bool
    public var audioEnvelopeLevel: Double

    public init(
        activeSlot: AvatarSlot = .idle,
        loadedSlots: [AvatarSlot] = [],
        isInteractiveModeEnabled: Bool = false,
        isHiddenByStealthPolicy: Bool = false,
        audioEnvelopeLevel: Double = 0.0,
    ) {
        self.activeSlot = activeSlot
        self.loadedSlots = loadedSlots
        self.isInteractiveModeEnabled = isInteractiveModeEnabled
        self.isHiddenByStealthPolicy = isHiddenByStealthPolicy
        let safeLevel = audioEnvelopeLevel.isFinite ? audioEnvelopeLevel : 0.0
        self.audioEnvelopeLevel = min(1.0, max(0.0, safeLevel))
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let activeSlot = try container.decodeIfPresent(AvatarSlot.self, forKey: .activeSlot) ?? .idle
        let loadedSlots = try container.decodeIfPresent([AvatarSlot].self, forKey: .loadedSlots) ?? []
        let interactive = try container.decodeIfPresent(Bool.self, forKey: .isInteractiveModeEnabled) ?? false
        let hidden = try container.decodeIfPresent(Bool.self, forKey: .isHiddenByStealthPolicy) ?? false
        let envelope = try container.decodeIfPresent(Double.self, forKey: .audioEnvelopeLevel) ?? 0.0
        self.init(
            activeSlot: activeSlot,
            loadedSlots: loadedSlots,
            isInteractiveModeEnabled: interactive,
            isHiddenByStealthPolicy: hidden,
            audioEnvelopeLevel: envelope,
        )
    }
}

/// Pure deterministic geometry, edge-snap, multi-display anti-loss, stealth, and envelope policy engine.
public enum AvatarOverlayGeometryPolicy: Sendable {
    public static func snapToEdges(
        frame: AvatarRect,
        within visibleFrame: AvatarRect,
        threshold: Double = 18.0,
    ) -> (frame: AvatarRect, snappedEdge: AvatarSnappedEdge?) {
        let safeThreshold = threshold.isFinite ? max(0.0, threshold) : 18.0
        let distTrailing = abs(visibleFrame.maxX - frame.maxX)
        let distLeading = abs(frame.minX - visibleFrame.minX)
        let distBottom = abs(frame.minY - visibleFrame.minY)
        let distTop = abs(visibleFrame.maxY - frame.maxY)

        let candidates: [(AvatarSnappedEdge, Double)] = [
            (.trailing, distTrailing),
            (.leading, distLeading),
            (.bottom, distBottom),
            (.top, distTop),
        ]
        guard let best = candidates.filter({ $0.1 <= safeThreshold }).min(by: { $0.1 < $1.1 }) else {
            return (frame, nil)
        }

        var nextX = frame.x
        var nextY = frame.y
        switch best.0 {
        case .leading: nextX = visibleFrame.minX
        case .trailing: nextX = visibleFrame.maxX - frame.width
        case .bottom: nextY = visibleFrame.minY
        case .top: nextY = visibleFrame.maxY - frame.height
        }
        return (AvatarRect(x: nextX, y: nextY, width: frame.width, height: frame.height), best.0)
    }

    public static func clampToAvailableDisplays(
        frame: AvatarRect,
        displays: [AvatarDisplayBounds],
        margin: Double = 12.0,
    ) -> (frame: AvatarRect, displayID: String?) {
        guard !displays.isEmpty else { return (frame, nil) }
        let safeMargin = margin.isFinite ? max(0.0, margin) : 12.0

        let containing = displays.first { display in
            let vf = display.visibleFrame
            return frame.midX >= vf.minX && frame.midX <= vf.maxX
                && frame.midY >= vf.minY && frame.midY <= vf.maxY
        }

        let target = containing ?? displays.first(where: \.isPrimary) ?? displays[0]
        let vf = target.visibleFrame
        let clampedW = min(frame.width, max(AvatarRect.minimumSide, vf.width))
        let clampedH = min(frame.height, max(AvatarRect.minimumSide, vf.height))
        let effMarginX = min(safeMargin, max(0.0, (vf.width - clampedW) * 0.5))
        let effMarginY = min(safeMargin, max(0.0, (vf.height - clampedH) * 0.5))

        let minAllowedX = vf.minX + effMarginX
        let maxAllowedX = vf.maxX - effMarginX - clampedW
        let minAllowedY = vf.minY + effMarginY
        let maxAllowedY = vf.maxY - effMarginY - clampedH

        let nextX: Double
        let nextY: Double
        if containing != nil {
            nextX = min(maxAllowedX, max(minAllowedX, frame.x))
            nextY = min(maxAllowedY, max(minAllowedY, frame.y))
        } else {
            // Lost off-screen (e.g., unplugged external monitor): recover cleanly to primary bottom-right safe corner.
            nextX = maxAllowedX
            nextY = minAllowedY
        }
        return (AvatarRect(x: nextX, y: nextY, width: clampedW, height: clampedH), target.id)
    }

    public static func shouldHideAvatar(
        policy: AvatarVisibilityPolicy,
        isFrontmostAppFullScreen: Bool,
        isScreenSharingActive: Bool,
    ) -> Bool {
        (policy.hideInFullScreenApps && isFrontmostAppFullScreen)
            || (policy.hideDuringScreenSharing && isScreenSharingActive)
    }

    public static func resolveEnvelopeSlot(
        currentSlot: AvatarSlot,
        isSpeakingActive: Bool,
        envelopeLevel: Double,
        threshold: Double = 0.08,
    ) -> AvatarSlot {
        let clamped = envelopeLevel.isFinite ? min(1.0, max(0.0, envelopeLevel)) : 0.0
        let safeThreshold = threshold.isFinite ? max(0.0, threshold) : 0.08
        if isSpeakingActive, clamped >= safeThreshold {
            return .speaking
        }
        if currentSlot == .speaking {
            return .idle
        }
        return currentSlot
    }
}
