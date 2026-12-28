# Kith-server

Standalone native macOS Apple Silicon AI companion server and desktop architecture built with Swift 6 strict concurrency, headless local Unix Domain Socket (UDS) daemon isolation, multi-channel IM gateways, on-device MLX voice & inference, and per-character four-layer timeline memory.

> **Current Status**: Active development on v1.0 foundation. **Phase 0** (audit & dependency lock) and **Phase 1** (7-module SPM DAG, security guards, dual-track secrets, adaptive memory/power governor, and local UDS daemon + supervisor) are complete; **Phase 2** (per-character GRDB v7 memory, FTS5, vector search, and controllable persona evolution) is in progress.

---

## Core v1.0 Pillars

1. **Zero-XPC Native macOS Headless Architecture**
   - Menu-bar host (`KithApp`, `SMAppService.mainApp`) decoupled from the 24/7 headless daemon (`KithDaemon`) over a strict `0600` local-only Unix Domain Socket (`AF_UNIX`), exposing zero network ports in v1.0.
   - `DaemonSupervisor` manages `posix_spawn` lifecycle, automatic crash recovery, and rapid-crash circuit breaking into `.diagnosticSafeMode`.
2. **Equal Multi-Channel IM Gateways (`KithChannels`)**
   - Platform-agnostic `ChannelAdapter` protocol, canonical `<platform>:<kind>:<rawID>` entity IDs, capability matrix (`ChannelCaps`), and four-state `DeliveryOutcome` (`.uncertain` forbids automatic duplicate retries).
   - v1.0 planned built-in adapters: **OneBot v11 / Milky** and **Telegram Long-Polling** (zero single-platform core special-casing).
3. **Per-Character Isolated Four-Layer Timeline Memory (`KithMemory`)**
   - Physically isolated `<KITH_ROOT>/data/characters/<char_id>/kith.sqlite` databases on GRDB v7 (`WAL` + sequential migrations + downgrade refusal + `.broken-*` corruption self-healing).
   - Native `NaturalLanguage.NLTokenizer` CJK/multilingual FTS5 index with trigger-enforced cascade deletion, hybrid vector search (Step 11b/12), and controllable persona evolution (Step 14).
4. **On-Device Apple Silicon MLX & Cloud LLM Gateway (`KithAI`)**
   - Exact-locked `mlx-swift 0.33.1`, `mlx-swift-lm 3.33.0`, and `mlx-audio-swift v0.2.2` for local voice (ASR/TTS) and helper inference alongside cloud OpenAI-compatible/DeepSeek providers with `BudgetGuard`.
   - Reserved forward-compatible WebRTC audio-track SDP/ICE signaling contracts (`WebRTCAudioTrackSignal`) for future remote voice clients.
5. **On-Demand Isolated Heavy Multimodal Workers**
   - Heavy Python workflows (`mflux` image generation, RoFormer + zero-shot SVC singing cover, `MatAnyone 2` alpha matting) run on demand in isolated `uv` virtual environments inside dedicated POSIX process groups (`setpgid`) with strict environment hijacking into `KithPaths`.
6. **Defense-in-Depth Security & Single-Root Containment**
   - Dual-track credential storage (macOS Keychain & `0600` AES-256-GCM `secrets.enc`), mandatory endpoint-change key clearing, 4-tier `LogRedactor`, IPv4/IPv6 `SSRFGuard` (with proxy Fake-IP `198.18.0.0/15` allowlist), APFS-aware `PathGuard`, and L0–L3 tool security tiers (L3 hidden from LLMs).

---

## Apple Silicon Unified Memory Compatibility Matrix

`HardwareMemoryGovernor` automatically classifies host unified memory at startup and scales GPU caches, subprocess concurrency, and idle unload timers dynamically (never hardcoding a single 16 GB ceiling):

| Tier (`HardwareMemoryTier`) | Physical Unified Memory | Default MLX GPU Cache Limit | Default `mflux` Cache Limit | Concurrent Voice + Helper LM | Max Concurrent Heavy Subprocesses | Idle Unload Window |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `compact16GB` | `< 20 GiB` (e.g. 16 GB) | `2 GiB` | `4 GB` | No (serialized) | `1` (strict mutex) | `180 s` |
| `balanced24To36GB` | `20 GiB – < 44 GiB` (24–36 GB) | `6 GiB` | `8 GB` | Yes | `1` | `600 s` |
| `abundant48GBPlus` | `≥ 44 GiB` (48 GB+) | `12 GiB` | `16 GB` | Yes | `2` | `1800 s` |

Manual tier overrides are supported; overriding above detected hardware sets `isOverridingAboveHardware = true` for non-blocking UI advisories.

---

## Roadmap & Implementation Status

| Phase | Scope | Status |
| :--- | :--- | :--- |
| **Phase 0** | Codebase audit, stable dependency lock (`Package.resolved`), v1.0 slimmed blueprint | Completed |
| **Phase 1** | 7-module SPM DAG, `KithContracts`, `KithPaths`/`PathGuard`/`ExternalVolumeGuard`, `ProcessGroupRunner`/`SubprocessEnvironment`/`ManagedFFmpeg`, dual-track `SecretStore`, `LogRedactor`/`KithLogger`, `SSRFGuard`, `HardwareMemoryGovernor`, `PowerKeepaliveController` (IOKit + App Nap), `LoginItemController`, local UDS IPC & `KithDaemonRuntime`/`DaemonSupervisor`, WebRTC signaling contracts | Completed |
| **Phase 2** | GRDB v7 9-table per-character store + FTS5 triggers + `NLTokenizer` (`Step 11a` done); vector index backend (`Step 11b`), hybrid retrieval, memory governance, persona evolution, reminders, encrypted backup (`Steps 12–16`) | In Progress |
| **Phase 3–6** | `KithAI` LLM/MLX voice, `KithChannels` IM gateways, heavy `uv` multimodal workers, native SwiftUI `KithApp` & transparent desktop avatar | Planned |

---

## Building & Testing from Source

### Prerequisites

- Apple Silicon Mac (`arm64`) running macOS 15+
- Xcode with Swift `6.3+` toolchain and **Metal Toolchain** installed (`xcrun metal --version`; install via `xcodebuild -downloadComponent MetalToolchain` if missing)

### Mandatory Dual Gates

Because `KithAI` links `mlx-swift` Metal shaders, **never rely on bare `swift test`** (which skips Metal shader compilation). Always run the two repository gates:

```bash
# 1. Static governance, sanitization, dependency-lock, and security hygiene scan
bash scripts/ci_guard.sh

# 2. Mandatory xcodebuild MLX/Metal test gate (verifies 0 warnings, executed tests > 0, and default.metallib)
bash scripts/xcode_test_gate.sh
```

---

## Running Unsigned / Locally Signed Open-Source Builds on macOS

v1.0 open-source builds are distributed without paid Apple Developer notarization and disable App Sandbox while enabling Hardened Runtime:

1. If macOS Gatekeeper warns on a downloaded build, either right-click → **Open** (or allow via **System Settings → Privacy & Security → Open Anyway**), or clear the quarantine attribute on the local app bundle:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Kith.app
   ```
2. For local development, use a persistent self-signed code-signing certificate via `scripts/setup_dev_signing.sh` so macOS TCC permissions (Microphone, Screen Capture) do not reset on every rebuild. See [docs/DEV_SIGNING.md](docs/DEV_SIGNING.md).

---

## Documentation

- [ARCHITECTURE.md](ARCHITECTURE.md) — 7-module SPM DAG, Swift vs Python `uv` boundary, local UDS daemon & memory architecture
- [docs/API.md](docs/API.md) — Local UDS binary framing, IPC RPC/events, WebRTC signaling contracts, internal protocols & error codes
- [docs/CONFIG.md](docs/CONFIG.md) — `KithPaths` layout, subprocess env/proxy/mirror isolation, secrets, memory/power & login item config
- [CHANGELOG.md](CHANGELOG.md) — Release and unreleased engineering change log
- [docs/UPGRADING.md](docs/UPGRADING.md) — Schema migrations, downgrade refusal, corruption self-healing & backup strategy
- [docs/DEV_SIGNING.md](docs/DEV_SIGNING.md) — Hardened Runtime entitlements, `Config/Info.plist` & persistent local self-signing
- [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) — Third-party library, tool, and model license disclosures

---

## License

Original source code, documentation, and assets in `Kith-server` are licensed under the **MIT + No Capture License (`MITNC-1.1` / `LicenseRef-MITNC-1.1`)** — see [LICENSE](LICENSE). Third-party libraries, tools, and model weights remain governed by their respective upstream licenses listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
