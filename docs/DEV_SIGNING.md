# Local Development Signing & macOS Permissions Guide

This document explains `Kith-server`'s macOS Hardened Runtime configuration, minimal permission footprint, and persistent local self-signing workflow.

---

## 1. Why App Sandbox Is Disabled & Hardened Runtime Is Enabled

`Kith-server` explicitly sets `com.apple.security.app-sandbox = false` while enabling Hardened Runtime (`codesign --options runtime`):

- **Headless Local UDS Daemon**: `KithApp` spawns and supervises `KithDaemon` via `posix_spawn` in its own process group (`setpgid`) without XPC or `SMAppService.daemon`.
- **Managed On-Demand Subprocesses**: `KithDaemon` launches isolated `uv` / Python workers and SHA-256 verified `ffmpeg` binaries constrained via `SubprocessEnvironment` and `PathGuard`.
- **Optional External SSD Model Library**: Users may place large MLX and multimodal weights on an external APFS volume verified by `ExternalVolumeGuard`.
- **Hardened Runtime Protection**: Keeps library validation, runtime hardening, and explicit entitlement opt-ins active while avoiding paid notarization lock-in for open-source contributors.

---

## 2. Entitlements & Minimal `Config/Info.plist` Permissions

### Entitlements (`Config/Entitlements/`)

| File | Entitlement Keys | Scope |
| :--- | :--- | :--- |
| `Config/Entitlements/KithApp.entitlements` | `com.apple.security.app-sandbox = false`<br>`com.apple.security.network.client = true`<br>`com.apple.security.device.audio-input = true` | Desktop host UI, voice call audio input, outbound client checks |
| `Config/Entitlements/KithDaemon.entitlements` | `com.apple.security.app-sandbox = false`<br>`com.apple.security.network.client = true` | Headless daemon outbound IM / cloud API connections (zero listening network ports) |

### Minimal `Config/Info.plist` Usage Descriptions

`Config/Info.plist` declares only the three permissions required by v1.0 user-initiated capabilities (zero camera, contacts, calendar, photos, location, or Accessibility keys):

- **`NSMicrophoneUsageDescription`**: Used exclusively when the user initiates a voice call or voice message recording.
- **`NSScreenCaptureUsageDescription`**: Used exclusively when the user explicitly triggers the region screenshot shortcut and confirms preview (background or silent recording is strictly forbidden).
- **`NSLocalNetworkUsageDescription`**: Used exclusively to connect to user-configured local/LAN IM gateways (such as OneBot v11 / Milky).
- **`LSUIElement = true`**: Starts as a menu-bar accessory; `AppActivationCoordinator` dynamically switches activation policy to `.regular` when a main window is open.
- **`LSMinimumSystemVersion = 15.0`**: Aligns with `Package.swift` `.macOS(.v15)`.

---

## 3. Persistent Local Self-Signing (`scripts/setup_dev_signing.sh`)

Ad-hoc signing (`codesign -s -`) changes the binary CDHash on every local rebuild, which causes macOS TCC to repeatedly prompt for Microphone and Screen Capture permissions. Signing with a persistent local self-signed certificate keeps the designated requirement stable across rebuilds.

### Step 1: Check for an Existing Identity

```bash
bash scripts/setup_dev_signing.sh check
```

By default, the helper looks for a Code Signing certificate named **`Kith Local Development`** (override via `KITH_DEV_SIGN_IDENTITY` or `--identity "<name>"`).

### Step 2: Create the Local Certificate Once (If Absent)

1. Open **Keychain Access** → **Keychain Access > Certificate Assistant > Create a Certificate...**
2. Set:
   - **Name**: `Kith Local Development`
   - **Identity Type**: `Self Signed Root`
   - **Certificate Type**: `Code Signing`
3. Click **Create**, then open the created certificate in the `login` keychain → expand **Trust** → set **Code Signing** to **Always Trust**.
4. Re-verify:
   ```bash
   bash scripts/setup_dev_signing.sh check
   ```

### Step 3: Sign & Verify Local Builds

```bash
# Sign the desktop app bundle with KithApp.entitlements + Hardened Runtime
bash scripts/setup_dev_signing.sh sign /path/to/Kith.app

# Sign the standalone daemon binary with KithDaemon.entitlements + Hardened Runtime
bash scripts/setup_dev_signing.sh sign /path/to/KithDaemon --daemon

# Optional custom identity or entitlements
bash scripts/setup_dev_signing.sh sign /path/to/Kith.app \
  --identity "Kith Local Development" \
  --entitlements Config/Entitlements/KithApp.entitlements
```

The script automatically runs `codesign --force --options runtime --timestamp=none` followed by `codesign --verify --deep --strict --verbose=2` and exits non-zero if verification fails.
