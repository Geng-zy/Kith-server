# Kith-server

**Kith-server v1.0.0** is a standalone native macOS Apple Silicon AI companion server and desktop application built with Swift 6 strict concurrency, headless local Unix Domain Socket (UDS) daemon isolation, equal multi-channel IM gateways, per-character four-layer timeline memory, on-device Apple Silicon MLX voice & inference, and on-demand isolated multimodal workers.

---

## v1.0.0 Feature Architecture (7-Layer Native Stack)

1. **Zero-XPC Native macOS Architecture (`KithApp` + `KithDaemon`)**
   - Native SwiftUI desktop & menu-bar host (`KithApp`, `SMAppService.mainApp`, macOS 26 Liquid Glass styling with macOS 15+ compatibility) decoupled from the 24/7 headless daemon (`KithDaemon`) over a strict `0600` local-only Unix Domain Socket (`AF_UNIX`), exposing **zero network ports** in v1.0.
   - `DaemonSupervisor` manages `posix_spawn` lifecycle, automatic crash recovery with backoff reset, and rapid-crash circuit breaking into `.diagnosticSafeMode`.
2. **Per-Character Isolated Four-Layer Timeline Memory (`KithMemory`)**
   - Physically isolated `<KITH_ROOT>/data/characters/<char_id>/kith.sqlite` databases powered by GRDB v7 (`WAL` mode, forward-only sequential migrations, `PRAGMA user_version` downgrade refusal, and `.broken-*` corruption self-healing).
   - Four-channel hybrid recall combining `NaturalLanguage.NLTokenizer` CJK/multilingual FTS5, statically compiled `sqlite-vec v0.1.9` Float32 cosine search, privacy-scoped 1–2 hop entity graph traversal, and DST-safe colloquial timeline windows.
   - Built-in transactional regret cascade cleanup with `memory_deletions` tombstones (preventing deleted facts from ever resurrecting), controllable persona evolution, 7-day `VACUUM INTO` rolling snapshots, and AES-256-GCM encrypted `.kma` migration bundles.
3. **On-Device Apple Silicon MLX & Cloud Dual-Track AI (`KithAI`)**
   - Local-first Apple Silicon voice and helper inference combining Apple `SpeechAnalyzer` with exact-locked `mlx-swift 0.33.1`, `mlx-swift-lm 3.33.0`, and `mlx-audio-swift v0.2.2` (`Qwen3-ASR` / `Qwen3-TTS`) alongside OpenAI-compatible and DeepSeek cloud providers with `BudgetGuard`.
   - Zero-external-network voice prefetch path (`VoicePrefetcher`) and forward-compatible WebRTC audio-track SDP/ICE signaling contracts (`WebRTCAudioTrackSignal`).
4. **Equal Multi-Channel IM Gateways (`KithChannels`)**
   - Platform-agnostic `ChannelAdapter` protocol, canonical `<platform>:<kind>:<rawID>` entity identifiers, capability matrix (`ChannelCaps`), and four-state `DeliveryOutcome` (`.uncertain` forbids automatic duplicate retries).
   - Ships with **OneBot v11 / Milky** and **Telegram Long-Polling** built-in adapters with zero single-platform core special-casing.
5. **Transparent Desktop Avatar & On-Demand Heavy Multimodal Workers**
   - Always-on-top transparent desktop avatar (`AvatarRenderer`) with multi-display anti-loss geometry clamping, edge snapping, and temporal alpha smoothing.
   - On-demand heavy Python workflows (`mflux` image generation, `SoulX-Singer` / `YingMusic-SVC` zero-shot singing cover, `MatAnyone 2` alpha matting) run inside isolated `uv` virtual environments and dedicated POSIX process groups (`setpgid`) with strict environment hijacking into `KithPaths` and `-pgid` grandchild reaping, plus built-in short-video understanding, PDF reading, and `SSRFGuard`-protected `web_read`.
6. **Defense-in-Depth Security & One-Click Diagnostics (`KithCore`)**
   - Single-root `KithPaths` containment, APFS-aware `PathGuard`, external-volume offline read-only fallback, dual-track secret storage (macOS Keychain & `0600` AES-256-GCM `secrets.enc`) with mandatory endpoint-change key clearing, IPv4/IPv6 `SSRFGuard` (allowing proxy Fake-IP `198.18.0.0/15`), 4-tier `LogRedactor`, L0–L3 tool security tiers (L3 strictly hidden from LLMs), and one-click sanitized `.zip` diagnostic bundle export.

---

## Installation

`Kith-server v1.0.0` requires an **Apple Silicon Mac (`arm64`)** running **macOS 15 (Sequoia) or later**.

### Channel A: GitHub Releases `.dmg` (Direct Download)

1. Download `Kith-1.0.0-arm64.dmg` and `SHA256SUMS.txt` from [GitHub Releases](https://github.com/Geng-zy/Kith-server/releases).
2. Verify the download checksum before mounting:
   ```bash
   shasum -a 256 -c SHA256SUMS.txt
   ```
3. Open `Kith-1.0.0-arm64.dmg` and drag **Kith.app** into **Applications**.

### Channel B: Homebrew Tap Cask

Install via the official Homebrew Tap:

```bash
brew tap Geng-zy/tap
brew install --cask kith
```

Upgrade to future releases with:

```bash
brew upgrade --cask kith
```

---

## First Launch on macOS (Unsigned Open-Source Build)

Open-source `v1.0.0` releases ship with **Hardened Runtime enabled**, **App Sandbox disabled**, and without paid Apple Developer notarization. If macOS Gatekeeper blocks the first launch, use any of the three steps below:

1. **Right-click Open**: In Finder, right-click `/Applications/Kith.app` → choose **Open** → confirm **Open** in the dialog.
2. **System Settings**: Open **System Settings → Privacy & Security**, scroll to the security notice for **Kith.app**, and click **Open Anyway**.
3. **Clear Quarantine Attribute**: Remove the macOS download quarantine attribute from Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Kith.app
   ```

For local development with persistent macOS TCC permissions (Microphone, Screen Capture), configure a local self-signed certificate using `scripts/setup_dev_signing.sh`. See [docs/DEV_SIGNING.md](docs/DEV_SIGNING.md).

---

## Apple Silicon Unified Memory Compatibility Matrix

`HardwareMemoryGovernor` automatically classifies host unified memory at startup and scales MLX GPU caches, `mflux` budgets, model residency, heavy-subprocess concurrency, and idle unload timers without hardcoding a single 16 GB ceiling:

| Tier (`HardwareMemoryTier`) | Physical Unified Memory | Default MLX GPU Cache Limit | Default `mflux` Cache Limit | Voice + Helper LM Coexistence | Max Concurrent Heavy Subprocesses | Idle Unload Window |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `compact16GB` | `≤ 16 GB` (`< 22 GiB`) | `2 GiB` | `4 GB` | No (serialized; `SpeechAnalyzer` fast path preferred) | `1` (strict serial; reclaims local MLX before heavy GPU jobs) | `180 s` |
| `balanced24To36GB` | `24–36 GB` (`22–44 GiB`) | `6 GiB` | `8 GB` | Yes (`Qwen3-ASR` + `Qwen3-TTS` resident) | `1` | `600 s` |
| `abundant48GBPlus` | `≥ 48 GB` (`≥ 44 GiB`) | `12 GiB` | `16 GB` | Yes (full local stack resident) | `2` | `1800 s` |

Manual tier overrides are supported; overriding above detected hardware sets `isOverridingAboveHardware = true` for non-blocking UI advisories. See [docs/BENCHMARKS.md](docs/BENCHMARKS.md) for quantitative real-hardware performance measurements.

---

## On-Demand Downloads & Zero-Local-GPU Mode

- **Zero Silent Downloads**: `Kith-server` never downloads local AI weights, `ffmpeg`, or Python `uv` worker environments in the background. Every heavy runtime requires explicit user confirmation in the desktop UI; `MatAnyone 2` additionally requires explicit confirmation of its upstream `S-Lab License 1.0` non-commercial license before installation.
- **Zero-Local-GPU Option (Cloud API / Open in Colab)**: On 16 GB Macs or setups where you prefer zero local GPU usage, you can run chat and voice through Cloud APIs and route image generation to Cloud APIs or **Open in Colab** remote notebooks without downloading any local model weights.

---

## Building from Source, Test Gates & Local Packaging

### Prerequisites

- Apple Silicon Mac (`arm64`) running macOS 15+
- Xcode with Swift `6.3+` toolchain and **Metal Toolchain** installed (`xcrun metal --version`; install via `xcodebuild -downloadComponent MetalToolchain` if missing)

### Mandatory Test Gates & Local Packaging

Because `KithAI` links `mlx-swift` Metal shaders, **never rely on bare `swift test`** (which skips Metal shader compilation). Always validate and package with the repository scripts:

```bash
# 1. Static governance, sanitization, dependency-lock, and security hygiene gate (10 checks)
bash scripts/ci_guard.sh

# 2. Mandatory xcodebuild MLX/Metal test gate (verifies 0 warnings, executed tests > 0, and default.metallib)
bash scripts/xcode_test_gate.sh

# 3. Build arm64 Release Kith.app, Kith-<version>-arm64.dmg, and SHA256SUMS.txt into ./dist/
bash scripts/package_dmg.sh --output-dir dist

# 4. Run 5-gate release bundle verification (DMG/checksum, arm64 lipo, Hardened Runtime codesign, entitlements, Metal/lproj/rpath)
bash scripts/verify_release_bundle.sh \
  --app dist/Kith.app \
  --dmg dist/Kith-1.0.0-arm64.dmg \
  --checksums dist/SHA256SUMS.txt
```

---

## Governance & Living Documentation

| Document | Scope |
| :--- | :--- |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 7-module SPM DAG, Swift vs Python `uv` isolation boundary, local UDS daemon & memory architecture |
| [docs/API.md](docs/API.md) | Local UDS binary framing, IPC RPC/events, release update checker, WebRTC signaling & error contracts |
| [docs/CONFIG.md](docs/CONFIG.md) | `KithPaths` layout, subprocess env/proxy/mirror isolation, dual-track secrets, memory/power & login config |
| [docs/BENCHMARKS.md](docs/BENCHMARKS.md) | Quantitative 6-KPI real-hardware benchmarks and three-tier memory budget baseline |
| [docs/UPGRADING.md](docs/UPGRADING.md) | Schema migrations, downgrade refusal, corruption self-healing, encrypted `.kma` backups & v1.0.0 upgrades |
| [docs/DEV_SIGNING.md](docs/DEV_SIGNING.md) | Hardened Runtime entitlements, `Config/Info.plist` & persistent local self-signing |
| [CHANGELOG.md](CHANGELOG.md) | Versioned release history (`[1.0.0]`) and unreleased changes |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Contribution workflow, coding standards, and pull request checklist |
| [SECURITY.md](SECURITY.md) | Threat model, security boundaries, and responsible vulnerability disclosure |
| [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) | Complete upstream license disclosures reconciled with `Package.resolved` and vendored components |
| [LICENSE](LICENSE) | Project license (`MIT + No Capture License (MITNC-1.1)`) |

---

## License

Original source code, documentation, and assets in `Kith-server` are licensed under the **MIT + No Capture License (`MITNC-1.1` / `LicenseRef-MITNC-1.1`)** — see [LICENSE](LICENSE). Third-party libraries, tools, and model weights remain governed by their respective upstream licenses listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
