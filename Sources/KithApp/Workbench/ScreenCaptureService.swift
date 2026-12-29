// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import AppKit
import Foundation
import KithContracts
import Observation
@preconcurrency import ScreenCaptureKit

/// Explicit manual capture triggers — silent background or scheduled recording is strictly prohibited.
public enum ScreenCaptureTrigger: String, Sendable, Equatable, Codable {
    case manualButton
    case manualHotkey
}

/// Pure `Sendable` descriptor of a desktop window evaluated by `ScreenCaptureFilterPolicy`.
public struct CapturableWindowDescriptor: Sendable, Equatable, Identifiable {
    public let windowID: UInt32
    public let ownerPID: pid_t
    public let title: String
    public let isOnScreen: Bool

    public var id: UInt32 { windowID }

    public init(windowID: UInt32, ownerPID: pid_t, title: String, isOnScreen: Bool = true) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.title = title
        self.isOnScreen = isOnScreen
    }
}

/// Deterministic output of filtering desktop windows to exclude Kith's own process surfaces.
public struct ScreenCaptureFilterResult: Sendable, Equatable {
    public let includedWindows: [CapturableWindowDescriptor]
    public let excludedOwnWindowCount: Int

    public init(includedWindows: [CapturableWindowDescriptor], excludedOwnWindowCount: Int) {
        self.includedWindows = includedWindows
        self.excludedOwnWindowCount = excludedOwnWindowCount
    }
}

/// Pure `Sendable` filter unconditionally stripping all windows owned by Kith's own PID.
public enum ScreenCaptureFilterPolicy: Sendable {
    public static func filterExcludingOwnProcess(
        selfPID: pid_t,
        windows: [CapturableWindowDescriptor],
    ) -> ScreenCaptureFilterResult {
        var included: [CapturableWindowDescriptor] = []
        var excludedCount = 0
        for window in windows {
            if window.ownerPID == selfPID {
                excludedCount += 1
            } else {
                included.append(window)
            }
        }
        return ScreenCaptureFilterResult(
            includedWindows: included,
            excludedOwnWindowCount: excludedCount,
        )
    }
}

/// Captured PNG preview waiting for explicit owner confirmation before attaching to an outbound message.
public struct PendingScreenCapturePreview: Sendable, Equatable, Identifiable {
    public let id: String
    public let trigger: ScreenCaptureTrigger
    public let pngData: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let excludedOwnWindowCount: Int
    public let capturedAt: Date

    public init(
        id: String = UUID().uuidString,
        trigger: ScreenCaptureTrigger,
        pngData: Data,
        pixelWidth: Int,
        pixelHeight: Int,
        excludedOwnWindowCount: Int,
        capturedAt: Date = Date(),
    ) {
        self.id = id
        self.trigger = trigger
        self.pngData = pngData
        self.pixelWidth = max(0, pixelWidth)
        self.pixelHeight = max(0, pixelHeight)
        self.excludedOwnWindowCount = max(0, excludedOwnWindowCount)
        self.capturedAt = capturedAt
    }
}

/// Testable abstraction over one-shot macOS `ScreenCaptureKit` capture.
public protocol ScreenCaptureBackend: Sendable {
    func capturePrimaryDisplayExcludingOwnProcess(
        trigger: ScreenCaptureTrigger,
        selfPID: pid_t,
    ) async throws -> PendingScreenCapturePreview
}

/// Production `ScreenCaptureKit` one-shot capture excluding all Kith windows (`ownerPID == selfPID`).
public struct SystemScreenCaptureBackend: ScreenCaptureBackend, Sendable {
    public init() {}

    public func capturePrimaryDisplayExcludingOwnProcess(
        trigger: ScreenCaptureTrigger,
        selfPID: pid_t,
    ) async throws -> PendingScreenCapturePreview {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "No active display available for ScreenCaptureKit capture.",
                isRetryable: true,
            )
        }
        let ownApps = content.applications.filter { $0.processID == selfPID }
        let excludedWindowCount = content.windows.count(where: { $0.owningApplication?.processID == selfPID })
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = display.width
        config.height = display.height
        config.showsCursor = false

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "Failed to encode captured CGImage to PNG.",
                isRetryable: true,
            )
        }
        return PendingScreenCapturePreview(
            trigger: trigger,
            pngData: pngData,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            excludedOwnWindowCount: excludedWindowCount,
        )
    }
}

/// Manual-only screen capture controller staging shots in `pendingPreview` until explicitly confirmed.
@Observable
@MainActor
public final class ScreenCaptureController {
    /// Hard architectural invariant: background polling or silent recording is permanently disabled.
    public static let allowsBackgroundOrScheduledCapture = false

    public private(set) var pendingPreview: PendingScreenCapturePreview?
    public private(set) var confirmedAttachments: [PendingScreenCapturePreview] = []
    public private(set) var isCapturing = false
    public private(set) var lastErrorMessage: String?

    private let backend: any ScreenCaptureBackend
    private let selfPID: pid_t

    public init(
        backend: any ScreenCaptureBackend = SystemScreenCaptureBackend(),
        selfPID: pid_t = ProcessInfo.processInfo.processIdentifier,
    ) {
        self.backend = backend
        self.selfPID = selfPID
    }

    /// Executes a single manual screenshot and holds it in `pendingPreview` (never auto-sends).
    @discardableResult
    public func captureOnce(trigger: ScreenCaptureTrigger) async -> PendingScreenCapturePreview? {
        guard !isCapturing else { return nil }
        isCapturing = true
        lastErrorMessage = nil
        defer { isCapturing = false }
        do {
            let preview = try await backend.capturePrimaryDisplayExcludingOwnProcess(
                trigger: trigger,
                selfPID: selfPID,
            )
            pendingPreview = preview
            return preview
        } catch {
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func confirmAttachPendingPreview() -> PendingScreenCapturePreview? {
        guard let preview = pendingPreview else { return nil }
        pendingPreview = nil
        confirmedAttachments.append(preview)
        return preview
    }

    public func discardPendingPreview() {
        pendingPreview = nil
    }

    public func removeConfirmedAttachment(id: String) {
        confirmedAttachments.removeAll(where: { $0.id == id })
    }
}
