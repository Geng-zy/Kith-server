// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Strongly typed localization keys backed by `Sources/KithApp/Resources/Localizable.xcstrings`.
public enum L10nKey: String, CaseIterable, Sendable, Codable {
    // App & primary navigation
    case appName = "app.name"
    case navWorkbench = "nav.workbench"
    case navMemory = "nav.memory"
    case navEvolution = "nav.evolution"
    case navStorage = "nav.storage"
    case navSettings = "nav.settings"

    // Curated Liquid Glass theme presets
    case themePresetAuroraMistName = "theme.preset.aurora_mist.name"
    case themePresetAuroraMistDesc = "theme.preset.aurora_mist.desc"
    case themePresetSakuraAmberName = "theme.preset.sakura_amber.name"
    case themePresetSakuraAmberDesc = "theme.preset.sakura_amber.desc"
    case themePresetMintBreezeName = "theme.preset.mint_breeze.name"
    case themePresetMintBreezeDesc = "theme.preset.mint_breeze.desc"
    case themePresetMidnightVelvetName = "theme.preset.midnight_velvet.name"
    case themePresetMidnightVelvetDesc = "theme.preset.midnight_velvet.desc"

    // Appearance, custom palette, contrast & import/export
    case themeAppearanceSystem = "theme.appearance.system"
    case themeAppearanceLight = "theme.appearance.light"
    case themeAppearanceDark = "theme.appearance.dark"
    case themePaletteTitle = "theme.palette.title"
    case themePaletteHueShift = "theme.palette.hue_shift"
    case themePaletteSaturation = "theme.palette.saturation"
    case themePaletteGlassIntensity = "theme.palette.glass_intensity"
    case themePaletteCharacterAccent = "theme.palette.character_accent"
    case themeContrastAutoCorrected = "theme.contrast.auto_corrected"
    case themeExportButton = "theme.export.button"
    case themeImportButton = "theme.import.button"
    case themeImportInvalid = "theme.import.invalid"

    // Window & 6-item menu bar control card
    case menuBarOpenMainWindow = "menubar.open_main_window"
    case menuBarToggleFloatingPanel = "menubar.toggle_floating_panel"
    case menuBarToggleVoiceCall = "menubar.toggle_voice_call"
    case menuBarToggleIncognito = "menubar.toggle_incognito"
    case menuBarDaemonHealth = "menubar.daemon_health"
    case menuBarPauseOrQuit = "menubar.pause_or_quit"
    case menuBarStatusMuted = "menubar.status.muted"
    case menuBarStatusInCall = "menubar.status.in_call"
    case menuBarStatusIncognitoActive = "menubar.status.incognito_active"
    case menuBarStatusChannelAlert = "menubar.status.channel_alert"
    case menuBarStatusHealthHealthy = "menubar.status.health_healthy"
    case menuBarStatusHealthDegraded = "menubar.status.health_degraded"
    case menuBarStatusHealthOffline = "menubar.status.health_offline"
    case menuBarStatusOutreachPaused = "menubar.status.outreach_paused"
    case menuBarActionPauseOutreach = "menubar.action.pause_outreach"
    case menuBarActionResumeOutreach = "menubar.action.resume_outreach"
    case menuBarActionQuitKith = "menubar.action.quit_kith"
    case memoryTierCompact = "memory.tier.compact"
    case memoryTierBalanced = "memory.tier.balanced"
    case memoryTierAbundant = "memory.tier.abundant"
    case windowFloatingPin = "window.floating.pin"
    case windowFloatingUnpin = "window.floating.unpin"
    case windowFloatingStatusReady = "window.floating.status_ready"

    // Graceful exit & active leases
    case exitConfirmQuitTitle = "exit.confirm.quit_title"
    case exitConfirmRestartTitle = "exit.confirm.restart_title"
    case exitConfirmSubtitle = "exit.confirm.subtitle"
    case exitActionWaitAndProceed = "exit.action.wait_and_proceed"
    case exitActionAbortAndProceed = "exit.action.abort_and_proceed"
    case leaseKindVoiceCall = "lease.kind.voice_call"
    case leaseKindMediaSubprocess = "lease.kind.media_subprocess"
    case leaseKindIMDelivery = "lease.kind.im_delivery"
    case leaseKindBackupOrMigration = "lease.kind.backup_or_migration"

    // Common buttons & gentle two-layer error templates
    case commonSave = "common.save"
    case commonCancel = "common.cancel"
    case commonRetry = "common.retry"
    case commonReset = "common.reset"
    case commonCopySanitizedDiagnostics = "common.copy_sanitized_diagnostics"
    case errorGentleTitle = "error.gentle.title"
    case errorGentleSubtitle = "error.gentle.subtitle"
    case errorDetailsDisclosure = "error.details.disclosure"

    // Conversation workbench, regret, manual capture & PDF preview
    case workbenchLoadOlder = "workbench.load_older"
    case workbenchInputPlaceholder = "workbench.input.placeholder"
    case workbenchInputSend = "workbench.input.send"
    case workbenchInputCaptureScreen = "workbench.input.capture_screen"
    case workbenchInputAttachPDF = "workbench.input.attach_pdf"
    case workbenchRegretEditResend = "workbench.regret.edit_resend"
    case workbenchRegretRegenerate = "workbench.regret.regenerate"
    case workbenchRegretDeleteForget = "workbench.regret.delete_forget"
    case workbenchRegretDegradedLocal = "workbench.regret.degraded_local"
    case workbenchResumeQueueTitle = "workbench.resume_queue.title"
    case workbenchResumeQueueResume = "workbench.resume_queue.resume"
    case workbenchResumeQueueDiscard = "workbench.resume_queue.discard"
    case workbenchCodeBlockLabel = "workbench.code_block.label"
    case workbenchPreviewConfirmAttach = "workbench.preview.confirm_attach"
    case workbenchPreviewDiscard = "workbench.preview.discard"
    case workbenchPDFPages = "workbench.pdf.pages"
    case workbenchPDFTruncated = "workbench.pdf.truncated"
    case workbenchPDFToggleViewer = "workbench.pdf.toggle_viewer"

    // Real-time voice HUD & call summary card
    case voicePhaseIdle = "voice.phase.idle"
    case voicePhaseConnecting = "voice.phase.connecting"
    case voicePhaseListening = "voice.phase.listening"
    case voicePhaseThinking = "voice.phase.thinking"
    case voicePhaseSpeaking = "voice.phase.speaking"
    case voicePhaseMuted = "voice.phase.muted"
    case voicePhaseEnded = "voice.phase.ended"
    case voiceTTSLocalMLX = "voice.tts.local_mlx"
    case voiceTTSCloudStreaming = "voice.tts.cloud_streaming"
    case voiceBargeInSensitive = "voice.barge_in.sensitive"
    case voiceBargeInBalanced = "voice.barge_in.balanced"
    case voiceBargeInConservative = "voice.barge_in.conservative"
    case voiceControlMute = "voice.control.mute"
    case voiceControlUnmute = "voice.control.unmute"
    case voiceControlPTT = "voice.control.ptt"
    case voiceControlSplitMic = "voice.control.split_mic"
    case voiceControlHangup = "voice.control.hangup"
    case voiceBadgeOfflineDegraded = "voice.badge.offline_degraded"
    case voiceSummaryTitle = "voice.summary.title"
    case voiceSummaryTranscriptDisclosure = "voice.summary.transcript_disclosure"
    case voiceSummaryMemoryQueued = "voice.summary.memory_queued"
    case voiceTranscriptSpeakerOwner = "voice.transcript.speaker_owner"

    // Gentle Brain Inspector drawer
    case brainDrawerTitle = "brain.drawer.title"
    case brainCardMemories = "brain.card.memories"
    case brainCardMemoriesEmpty = "brain.card.memories_empty"
    case brainCardModelCache = "brain.card.model_cache"
    case brainCardCacheHit = "brain.card.cache_hit"
    case brainCardCacheMiss = "brain.card.cache_miss"
    case brainCardBudget = "brain.card.budget"
    case brainCardSafetyTier = "brain.card.safety_tier"
    case brainSourceHotCache = "brain.source.hot_cache"
    case brainSourceLocalFTS = "brain.source.local_fts"
    case brainSourceLocalVector = "brain.source.local_vector"
    case brainSourceEntityGraph = "brain.source.entity_graph"
    case brainSafetyL0 = "brain.safety.l0"
    case brainSafetyL1 = "brain.safety.l1"
    case brainSafetyL2 = "brain.safety.l2"
    case brainSafetyL3 = "brain.safety.l3"

    // Memory Archive & Personality Evolution Review
    case memorySearchPlaceholder = "memory.search.placeholder"
    case memoryOwnerPrivateLock = "memory.owner_private_lock"
    case memoryActionDelete = "memory.action.delete"
    case evolutionGrowthDotBanner = "evolution.growth_dot.banner"
    case evolutionGrowthDotMarkRead = "evolution.growth_dot.mark_read"
    case evolutionTraitsTitle = "evolution.traits.title"
    case evolutionTraitPinned = "evolution.trait.pinned"
    case evolutionTraitPin = "evolution.trait.pin"
    case evolutionTraitUnpin = "evolution.trait.unpin"
    case evolutionSnapshotsTitle = "evolution.snapshots.title"
    case evolutionSnapshotCurrent = "evolution.snapshot.current"
    case evolutionSnapshotBaseline = "evolution.snapshot.baseline"
    case evolutionSnapshotRollback = "evolution.snapshot.rollback"

    // Storage Center, External SSD, Resources & Credential Self-Healing
    case storageMemoryTierTitle = "storage.memory_tier.title"
    case storageMemoryTierAboveHardwareWarning = "storage.memory_tier.above_hardware_warning"
    case storageExternalSSDOfflineBanner = "storage.external_ssd.offline_banner"
    case storageAssetsTitle = "storage.assets.title"
    case storageBusyCannotDelete = "storage.assets.busy_cannot_delete"
    case storageAssetsDelete = "storage.assets.delete"
    case storageAssetsInUse = "storage.assets.in_use"
    case storageOffPeakToggle = "storage.offpeak.toggle"
    case storageBackupTitle = "storage.backup.title"
    case storageBackupExportArchive = "storage.backup.export_archive"
    case storageBackupRestoreSnapshot = "storage.backup.restore_snapshot"
    case storageDiagnosticsExport = "storage.diagnostics.export"
    case storageResourcesTitle = "storage.resources.title"
    case storageResourcesReclaimModels = "storage.resources.reclaim_models"
    case storageCredentialsTitle = "storage.credentials.title"
    case storageCredentialsIssueDetected = "storage.credentials.issue_detected"
    case storageCredentialsResetAction = "storage.credentials.reset_action"
    case storageCredentialsResetDone = "storage.credentials.reset_done"

    // 60-second 2-step cold-start onboarding
    case onboardingTitle = "onboarding.title"
    case onboardingRestoreTitle = "onboarding.restore.title"
    case onboardingRestoreSubtitle = "onboarding.restore.subtitle"
    case onboardingRestoreAction = "onboarding.restore.action"
    case onboardingStep1Title = "onboarding.step1.title"
    case onboardingStep1Provider = "onboarding.step1.provider"
    case onboardingStep1APIKeyPlaceholder = "onboarding.step1.api_key_placeholder"
    case onboardingStep1EndpointPlaceholder = "onboarding.step1.endpoint_placeholder"
    case onboardingStep1UnlockAction = "onboarding.step1.unlock_action"
    case onboardingStep1APIKeyRequired = "onboarding.step1.api_key_required"
    case onboardingStep2Title = "onboarding.step2.title"
    case onboardingStep2BotIDPlaceholder = "onboarding.step2.bot_id_placeholder"
    case onboardingStep2OwnerIDPlaceholder = "onboarding.step2.owner_id_placeholder"
    case onboardingBotEqualsOwnerError = "onboarding.step2.bot_equals_owner"
    case onboardingStep2ExistingIMReady = "onboarding.step2.existing_im_ready"
    case onboardingStep2BindIMAction = "onboarding.step2.bind_im_action"
    case onboardingStep2MirrorLabel = "onboarding.step2.mirror_label"
    case onboardingStep2TCCTitle = "onboarding.step2.tcc_title"
    case onboardingStep2TCCMic = "onboarding.step2.tcc_mic"
    case onboardingStep2TCCScreen = "onboarding.step2.tcc_screen"
    case onboardingStep2TCCRequest = "onboarding.step2.tcc_request"
    case onboardingStep2TCCGranted = "onboarding.step2.tcc_granted"
    case onboardingStep2TCCDenied = "onboarding.step2.tcc_denied"
    case onboardingStep2SkipFinish = "onboarding.step2.skip_finish"
    case onboardingMirrorOfficial = "onboarding.mirror.official"
    case onboardingMirrorChinaDefault = "onboarding.mirror.china_default"
    case onboardingMirrorCustom = "onboarding.mirror.custom"
    case onboardingStepBadge1 = "onboarding.step_badge.step1"
    case onboardingStepBadge2 = "onboarding.step_badge.step2"

    // On-demand multimodal download & non-commercial license consent
    case multimodalConsentIMRedirectHint = "multimodal.consent.im_redirect_hint"
    case multimodalConsentTitle = "multimodal.consent.title"
    case multimodalConsentSubtitle = "multimodal.consent.subtitle"
    case multimodalConsentPythonVersion = "multimodal.consent.python_version"
    case multimodalConsentDownloadSize = "multimodal.consent.download_size"
    case multimodalConsentSharedCacheNote = "multimodal.consent.shared_cache_note"
    case multimodalConsentLicenseLabel = "multimodal.consent.license_label"
    case multimodalConsentNonCommercialTitle = "multimodal.consent.non_commercial_title"
    case multimodalConsentNonCommercialBody = "multimodal.consent.non_commercial_body"
    case multimodalConsentNonCommercialCheckbox = "multimodal.consent.non_commercial_checkbox"
    case multimodalConsentConfirmDownload = "multimodal.consent.confirm_download"
    case multimodalConsentViewLicense = "multimodal.consent.view_license"
    case multimodalKindMflux = "multimodal.kind.mflux"
    case multimodalKindAudioSeparator = "multimodal.kind.audio_separator"
    case multimodalKindZeroShotSVC = "multimodal.kind.zero_shot_svc"
    case multimodalKindColab = "multimodal.kind.colab"
    case multimodalKindMatAnyone2 = "multimodal.kind.mat_anyone_2"
}

/// Centralized localization lookup bound strictly to `KithApp`'s `Bundle.module`.
public enum L10n: Sendable {
    public static let supportedLocalizations: [String] = ["zh-Hans", "en"]

    public static var resourceBundle: Bundle {
        Bundle.module
    }

    public static func resolvedLocalizationIdentifier(preferred: String? = nil) -> String {
        if let preferred, supportedLocalizations.contains(preferred) {
            return preferred
        }
        if let envOverride = ProcessInfo.processInfo.environment["KITH_UI_LOCALE"],
           supportedLocalizations.contains(envOverride) {
            return envOverride
        }
        for language in Locale.preferredLanguages {
            let lowered = language.lowercased()
            if lowered.hasPrefix("zh") {
                return "zh-Hans"
            }
            if lowered.hasPrefix("en") {
                return "en"
            }
        }
        return "zh-Hans"
    }

    public static func resolvedBundle(preferredLocalization: String? = nil) -> Bundle {
        let localization = resolvedLocalizationIdentifier(preferred: preferredLocalization)
        if let lprojPath = Bundle.module.path(forResource: localization, ofType: "lproj"),
           let localizedBundle = Bundle(path: lprojPath) {
            return localizedBundle
        }
        return Bundle.module
    }

    public static func text(_ key: L10nKey, localization: String? = nil) -> String {
        let bundle = resolvedBundle(preferredLocalization: localization)
        let resolved = bundle.localizedString(forKey: key.rawValue, value: nil, table: "Localizable")
        if resolved != key.rawValue {
            return resolved
        }
        return String(localized: String.LocalizationValue(key.rawValue), bundle: .module)
    }

    public static func localized(_ key: L10nKey) -> LocalizedStringResource {
        LocalizedStringResource(
            String.LocalizationValue(key.rawValue),
            bundle: .atURL(Bundle.module.bundleURL),
        )
    }

    /// Returns the URL of the compiled `Localizable.strings` table for a specific localization (e.g. `"zh-Hans"`,
    /// `"en"`).
    public static func localizationTableURL(for localization: String) -> URL? {
        Bundle.module.url(
            forResource: "Localizable",
            withExtension: "strings",
            subdirectory: nil,
            localization: localization,
        )
    }

    /// Returns the catalog JSON URL when bundled uncompiled, or the primary compiled `.strings` table URL.
    public static func catalogJSONURL() -> URL? {
        if let rawCatalog = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings") {
            return rawCatalog
        }
        return localizationTableURL(for: "zh-Hans")
    }

    /// Loads the full key-value dictionary for a compiled localization table inside `Bundle.module`.
    public static func loadLocalizedTable(for localization: String) throws -> [String: String] {
        guard let tableURL = localizationTableURL(for: localization) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "Missing compiled Localizable.strings for localization '\(localization)'.",
                isRetryable: false,
            )
        }
        let data = try Data(contentsOf: tableURL)
        let plist = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil,
        )
        guard let table = plist as? [String: String] else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: L10nKey.errorGentleTitle.rawValue,
                diagnosticDetail: "Compiled Localizable.strings for '\(localization)' is not a string map.",
                isRetryable: false,
            )
        }
        return table
    }
}
