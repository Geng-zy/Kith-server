// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import KithContracts
import KithCore
import SwiftUI

/// Native macOS Liquid Glass desktop application entry point (strictly isolated from daemon business layers).
@main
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
