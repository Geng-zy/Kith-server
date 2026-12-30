// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import Testing

@Suite("Phase 7 Step 36b — MultimodalConsentSheetView & Bilingual L10n Parity")
struct MultimodalConsentSheetTests {
    @Test
    @MainActor
    func `MultimodalConsentSheetView enforces non-commercial checkbox gating for MatAnyone 2 while allowing standard MIT mflux`(
    ) throws {
        let lightPalette = ThemeConfiguration(preset: .auroraMist).resolvedPalette(for: false)
        let darkPalette = ThemeConfiguration(preset: .midnightVelvet).resolvedPalette(for: true)

        // 1. Standard MIT mflux: no non-commercial checkbox required -> confirm enabled immediately.
        let mfluxSpec = UVSubVenvSpec.catalogSpec(for: .mflux)
        let mfluxView = MultimodalConsentSheetView(
            spec: mfluxSpec,
            palette: lightPalette,
            onConfirm: {},
            onCancel: {},
        )
        #expect(mfluxView.currentState.canConfirmDownload == true)
        #expect(!mfluxView.currentState.formattedEstimatedSize.isEmpty)

        // 2. MatAnyone 2 (S-Lab License 1.0): confirm strictly locked until explicit checkbox opt-in.
        let matSpec = UVSubVenvSpec.catalogSpec(for: .matAnyone2)
        let matLockedView = MultimodalConsentSheetView(
            spec: matSpec,
            palette: darkPalette,
            initiallyAcceptedNonCommercial: false,
            onConfirm: {},
            onCancel: {},
        )
        #expect(matLockedView.currentState.canConfirmDownload == false)

        let matAcceptedView = MultimodalConsentSheetView(
            spec: matSpec,
            palette: darkPalette,
            initiallyAcceptedNonCommercial: true,
            onConfirm: {},
            onCancel: {},
        )
        #expect(matAcceptedView.currentState.canConfirmDownload == true)

        // 3. Verify all 5 UVSubVenvKind display keys and multimodal consent keys exist in both zh-Hans & en tables.
        let zhTable = try L10n.loadLocalizedTable(for: "zh-Hans")
        let enTable = try L10n.loadLocalizedTable(for: "en")
        #expect(zhTable.count == L10nKey.allCases.count)
        #expect(enTable.count == L10nKey.allCases.count)

        for kind in UVSubVenvKind.allCases {
            let key = MultimodalConsentSheetState.displayNameKey(for: kind)
            #expect(zhTable[key.rawValue]?.isEmpty == false)
            #expect(enTable[key.rawValue]?.isEmpty == false)
        }
        #expect(zhTable[L10nKey.multimodalConsentIMRedirectHint.rawValue]?.isEmpty == false)
        #expect(enTable[L10nKey.multimodalConsentIMRedirectHint.rawValue]?.isEmpty == false)
    }
}
