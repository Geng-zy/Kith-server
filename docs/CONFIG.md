# Configuration, Storage & Runtime Containment Reference

This guide documents `KithPaths`, external SSD sentinel protection, subprocess environment/proxy/mirror isolation, dual-track secret storage, memory/power controls, and logging configuration.

---

## 1. Single-Root Directory Layout (`KithPaths`)

All persistent state, configuration, caches, logs, and runtime sockets live under a single root (`<KITH_ROOT>`, defaulting to `<HOME>/Library/Application Support/Kith`), with an optional independent `modelsRootURL` for external SSD model storage:

```text
<KITH_ROOT>/
├── config/                     # POSIX 0700
│   ├── settings.json           # Application & daemon settings
│   └── secrets.enc             # POSIX 0600 AES-256-GCM encrypted secrets (portable mode)
├── data/                       # POSIX 0700
│   ├── shared/
│   │   └── owner_card.json     # POSIX 0600 optional cross-character owner profile card
│   └── characters/
│       └── <character_id>/
│           └── kith.sqlite     # Isolated GRDB v7 WAL store (+ -wal / -shm)
├── models/                     # Default modelsRoot (or external SSD mount path)
│   ├── .kith-volume-sentinel.json
│   ├── mlx/                    # Local MLX LLM & MLX Audio weights
│   ├── multimodal/             # Heavy mflux / SVC / MatAnyone 2 weights
│   └── hf-cache/               # HF_HOME (with hub/ mapped to HUGGINGFACE_HUB_CACHE)
├── runtime/                    # POSIX 0700
│   ├── kithd.sock              # POSIX 0600 local-only AF_UNIX socket
│   ├── kithd.pid               # POSIX 0600 exclusive flock PID file
│   ├── bin/
│   │   ├── ffmpeg              # SHA-256 verified managed static binary
│   │   └── uv                  # On-demand managed uv binary (subprocess-only)
│   ├── uv/
│   │   ├── python/             # UV_PYTHON_INSTALL_DIR (managed Python only)
│   │   └── venvs/<name>/       # 5 task-isolated sub-venvs (venv-mflux/sep/svc/colab/matanyone2)
│   ├── sandbox-home/           # Subprocess HOME jail
│   └── sandbox-config/         # Subprocess XDG_CONFIG_HOME jail
├── cache/
│   ├── uv/                     # Shared UV_CACHE_DIR across all 5 sub-venvs
│   ├── tmp/                    # Subprocess TMPDIR
│   └── xdg-cache/              # Subprocess XDG_CACHE_HOME
├── logs/
│   └── kith.jsonl              # POSIX 0600 rotating redacted structured logs
└── backups/                    # Snapshots & encrypted migration bundles
```

### Path Traversal & External SSD Protection

- **`PathGuard`**: Validates every user/external path against its allowed root using real ancestor resolution, `dev:ino` checks, APFS case-insensitive boundary comparison, and symlink escape rejection. `assertSafeForDeletion` permanently blocks `/`, `<HOME>`, macOS personal folders (`Desktop`, `Documents`, `Downloads`, `Library`, `Pictures`, `Movies`, `Music`, `Public`), and the allowed root itself.
- **`ExternalVolumeGuard`**: Writes `.kith-volume-sentinel.json` (with a generated UUID) onto external model volumes. When an external SSD is unplugged or its sentinel UUID does not match, `KithDaemon` transitions cleanly to `.offlineReadOnly(expectedVolumeID:)` and never creates ghost directories under `/Volumes/`.

---

## 2. Subprocess Isolation, Proxy & Mirror Fallback (`SubprocessEnvironment`)

Every external child process (`uv`, Python workers, `ffmpeg`) executes via `ProcessGroupRunner` with host environment variables stripped and **12 protected isolation variables** forcibly hijacked (attempts to override any of these via `extraVariables` throw `.securityPathTraversal`):

| Protected Variable | Hijacked Value | Purpose |
| :--- | :--- | :--- |
| `HOME` | `<KITH_ROOT>/runtime/sandbox-home` | Prevents writes to `<HOME>` |
| `TMPDIR` | `<KITH_ROOT>/cache/tmp` | Confines temporary files |
| `XDG_CONFIG_HOME` | `<KITH_ROOT>/runtime/sandbox-config` | Isolates XDG config writes |
| `XDG_CACHE_HOME` | `<KITH_ROOT>/cache/xdg-cache` | Isolates XDG cache writes |
| `HF_HOME` | `<MODELS_ROOT>/hf-cache` | Redirects Hugging Face root |
| `HUGGINGFACE_HUB_CACHE` | `<MODELS_ROOT>/hf-cache/hub` | Prevents pinned `huggingface_hub` cache leaks |
| `HF_HUB_DISABLE_XET` | `1` | Disables Xet transport to guarantee deterministic HTTP/LFS downloads & mirror stability |
| `UV_CACHE_DIR` | `<KITH_ROOT>/cache/uv` | Shares wheel/package cache across all 5 isolated sub-venvs |
| `UV_PYTHON_INSTALL_DIR` | `<KITH_ROOT>/runtime/uv/python` | Isolates managed Python installs |
| `UV_PYTHON_PREFERENCE` | `only-managed` | Blocks system/Homebrew Python leakage |
| `UV_NO_CONFIG` | `1` | Ignores host/project `uv.toml` files to keep execution hermetically isolated |
| `PYTHONNOUSERSITE` | `1` | Blocks `<HOME>/.local` site-packages |

### Proxy Configuration (`SubprocessProxyConfig`)

Optional explicit proxy fields forwarded in both uppercase and lowercase forms:
- `httpProxy` → `HTTP_PROXY`, `http_proxy`
- `httpsProxy` → `HTTPS_PROXY`, `https_proxy`
- `allProxy` → `ALL_PROXY`, `all_proxy`
- `noProxy` → `NO_PROXY`, `no_proxy`

All proxy URLs are strictly validated to permit only `http`, `https`, `socks5`, or `socks5h` schemes with a non-empty host and zero whitespace, newlines, or control characters.

### Mirror Fallback Presets (`SubprocessMirrorConfig`)

Supports ordered fallback lists for `hfEndpoints`, `pypiIndexURLs`, and `githubMirrorPrefixes`, validating every URL against the same strict scheme/control-character rules and injecting primary values into `HF_ENDPOINT`, `UV_INDEX_URL`, `PIP_INDEX_URL`, and `KITH_GITHUB_MIRROR`:

| Preset | Primary `HF_ENDPOINT` | Primary `UV_INDEX_URL` / `PIP_INDEX_URL` | Primary `KITH_GITHUB_MIRROR` |
| :--- | :--- | :--- | :--- |
| `.official` | `https://huggingface.co` | `https://pypi.org/simple` | *(unset)* |
| `.chinaDefault` | `https://hf-mirror.com` (fallback: `huggingface.co`) | `https://mirrors.tuna.tsinghua.edu.cn/pypi/web/simple` (fallbacks: Aliyun, PyPI) | `https://ghfast.top/` (fallback: `gh-proxy.com/`) |
| `.custom(...)` | User-specified ordered list | User-specified ordered list | User-specified ordered list |

---

## 3. Dual-Track Secret Storage & Endpoint Binding

1. **macOS Keychain (`KeychainSecretStore`)**: Uses `Security.framework` under configurable service (default `"com.kith.secrets"`) with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
2. **Portable Encrypted File (`EncryptedFileSecretStore`)**: Stores secrets in `0600` `<KITH_ROOT>/config/secrets.enc` using `CryptoKit.AES.GCM` with a fresh 96-bit random nonce per write. Supports either a 32-byte `SymmetricKey` or user passphrase derived via `PBKDF2-HMAC-SHA256` (`210,000` iterations, random 32-byte salt). Written atomically (`O_CREAT|O_EXCL`, `0600`, `fsync`, `rename`). Any corruption, tampering, or wrong key throws `.secretStoreFailure` and never overwrites the existing file.
3. **Endpoint-Change Secret Wipe (`EndpointBoundSecretManager`)**: Whenever a provider or normalized `baseURL` changes (scheme/host/port/path), the previously bound credential is cleared unless the same patch explicitly sets a new secret, preventing accidental API key exfiltration to a different endpoint. Supports three-state `SecretPatchValue` (absent → `.unchanged`, JSON `null` → `.clear`, string → `.set`).

---

## 4. Runtime Governance, Power, Login Item & Logging

- **Memory Governor (`HardwareMemoryGovernor`)**: Automatically classifies `compact16GB` (`< 20 GiB`), `balanced24To36GB` (`20–<44 GiB`), and `abundant48GBPlus` (`≥ 44 GiB`). Accepts optional `setManualOverride(_:)`.
- **Keepalive & App Nap (`PowerKeepaliveController`)**: Default `lowBatteryThreshold = 20` (1–99%). Holds both IOKit `IOPMAssertion` and `ProcessInfoAppNapBackend` token while active; defers both when unplugged and `≤ 20%` battery unless `.activeVoiceCall` is active.
- **Launch at Login (`LoginItemController`)**: Wraps `SMAppService.mainApp` only (never `SMAppService.daemon`), exposing `status()` (`enabled`, `notRegistered`, `requiresApproval`, `notFound`) and idempotent `setEnabled(_:)`.
- **Structured Logging (`KithLogger` + `LogRedactor`)**:
  - Rotates JSONL logs at `5 MiB` (retaining `5` archives by default), enforcing POSIX `0600` permissions.
  - Passes all messages and metadata through 4-priority `LogRedactor` (Auth/Cookie headers → API keys/bot tokens/URL query secrets → generic JSON/KV secret fields → high-sensitivity IDs/cards/phones) before writing to disk or `os.Logger`.
  - Tolerates single truncated trailing lines after abrupt power loss when reading `recentEntries(limit:)`.
