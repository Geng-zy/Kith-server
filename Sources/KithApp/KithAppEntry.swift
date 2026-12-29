// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore
import SwiftUI

/// Process bootstrap allowing real-window visual snapshot export when explicitly requested via env var.
@main
public enum KithAppBootstrap {
    @MainActor
    public static func main() {
        let env = ProcessInfo.processInfo.environment
        if let outDir = env["KITH_CAPTURE_UI_SCREENSHOTS_DIR"], !outDir.isEmpty {
            let round = env["KITH_SCREENSHOT_ROUND"] ?? "round1"
            KithVisualSnapshotExporter.runAndExit(outputDirectory: outDir, roundName: round)
        }
        KithAppEntry.main()
    }
}

/// Native macOS Liquid Glass desktop application entry point (strictly isolated from daemon business layers).
public struct KithAppEntry: App {
    public static let mainWindowID = "main-workbench"

    @State private var controller = KithDesktopAppController.makePreviewDemo()

    public init() {}

    public static func wiredModules() -> [String] {
        [
            KithContractsModule.moduleName,
            KithCoreModule.moduleName,
        ]
    }

    public var body: some Scene {
        WindowGroup(id: Self.mainWindowID) {
            KithDesktopRootView(controller: controller)
                .onAppear {
                    Task {
                        _ = await controller.activationCoordinator.windowDidOpen(id: Self.mainWindowID)
                    }
                }
                .onDisappear {
                    Task {
                        _ = await controller.activationCoordinator.windowDidClose(id: Self.mainWindowID)
                    }
                }
        }

        MenuBarExtra(L10n.text(.appName), systemImage: "sparkles") {
            MenuBarControlCardView(
                state: controller.menuBarState,
                palette: controller.themeStore.resolvedPalette,
                onAction: { action in
                    handleMenuBarAction(action)
                },
                onTogglePauseOutreach: {
                    controller.isProactiveOutreachPaused.toggle()
                },
                onRequestQuit: {
                    Task {
                        _ = await controller.gracefulExitCoordinator.requestTermination(.quitApplication)
                    }
                },
            )
        }
        .menuBarExtraStyle(.window)
    }

    @MainActor
    private func handleMenuBarAction(_ action: MenuBarControlAction) {
        switch action {
        case .openMainWindow:
            Task { _ = await controller.activationCoordinator.windowDidOpen(id: Self.mainWindowID) }
        case .toggleFloatingPanel:
            controller.floatingPanelController.toggle(
                characterID: controller.sidebarViewModel.selectedCharacterID,
                presentPanel: true,
            )
        case .toggleVoiceCall:
            controller.isVoiceCallHUDVisible.toggle()
        case .toggleIncognito:
            controller.isIncognitoEnabled.toggle()
        case .openResourceMonitor:
            controller.selectedSection = .storageAndDiagnostics
        case .pauseOutreachOrQuit:
            break
        }
    }
}
