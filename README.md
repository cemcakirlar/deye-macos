# Deye Solar Monitor for macOS

A modern, lightweight, native macOS menu bar and desktop monitoring application for Deye solar inverters and home energy storage systems.

Seamlessly integrates with the DeyeCloud Open API across global regions (Europe, Turkey & Africa, Americas, India, or custom HTTPS endpoints) to display live PV production, household consumption, grid feed-in/purchase, and battery status directly in the macOS menu bar and in an elegant desktop dashboard window.

---

## Features

- **Menu Bar Monitoring:**
  - Live solar generation and battery state of charge (SOC): `☀️ 2.4 kW · 🔋 85%`
  - Multiple display modes: *Solar & Battery*, *Solar Only*, *Full Summary*, or *Icon Only*.
  - Fast, responsive popover dashboard when clicking the menu bar icon.
- **Dual Display Modes (Menu Bar & Independent Desktop Window):**
  - Use it as an unobtrusive menu bar companion or open a full desktop dashboard.
  - Interactive live energy flow diagram (PV Array ➔ Inverter ➔ Grid / Home / Battery directional arrows and real-time power readings).
  - Configurable startup preference (start silently in menu bar or open desktop window on launch).
  - **Dock visibility** toggle (default: hidden / menu-bar-only via `NSApp.setActivationPolicy(.accessory)`).
  - **Open at Login** via modern `SMAppService` Login Items API.
- **Global Multi-Region & Custom Data Center Support:**
  - Direct selection of official Deye Cloud data centers:
    - **Europe, Turkey & Africa (`eu1`)**
    - **North & South America (`us1`)**
    - **India (`india`)**
  - **Custom / New Data Center URL:** Enter a Deye OpenAPI v1.0 root endpoint to future-proof against new cloud regions without requiring app updates. Custom URLs must use `https://` and end in `/v1.0` or `/v1.0/` (normalized to `/v1.0/`; host required; optional port 1–65535; no embedded credentials, query string, or fragment). Validation errors are shown inline before login. If a stored data center is later invalid, the app falls back to the default Europe server, repairs the saved preference, and shows a notice.
  - The selected data center is remembered across sessions in the app's preferences (`UserDefaults`; it is not a secret) and displayed in Settings.
- **Real-Time Energy Metrics:**
  - Solar generation (PV - W / kW)
  - Battery State of Charge (SOC %) with dynamic gradient indicators
  - Battery charge / discharge power (W)
  - Household consumption (W)
  - Grid import / export power (W)
- **Directional Power Thresholds & Noise Filtering:**
  - Independent threshold controls for positive (+) and negative (-) directional power flows:
    - **Grid Import Threshold:** Filters small fluctuations when drawing power from the grid.
    - **Grid Export (Sell) Threshold:** Prevents micro-export readings from triggering false grid feed-in states when home and solar are balanced.
    - **Battery Charge Threshold:** Filters idle battery trickle or measurement jitter.
    - **Battery Discharge (Draw) Threshold:** Filters small battery BMS drain fluctuations.
  - Values below the chosen threshold are treated as balanced / idle (0 W).
- **Security-First Architecture:**
  - Sensitive credentials (App Secret, account password, access token) are stored as generic-password items in the macOS login (file-based) Keychain, scoped to the app's service (`com.deye.DeyeMacOS.credentials`) with accounts `app_secret`, `password`, and `access_token`. The App ID and email/username are not secrets and live in app preferences (`UserDefaults`). The file-based Keychain ignores `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` (that attribute only applies to the data protection Keychain), so the app does not set or claim it. Legacy plaintext `UserDefaults` keys (`deye_cred_*`, plus older base64 `deye_sec_store_*` keys) are migrated once at startup and deleted; a legacy key never overwrites an existing Keychain value.
  - The app suppresses legacy Keychain password prompts and treats an unreadable item as a request to sign in again. Ad-hoc signed builds (no Developer ID certificate) have a code identity tied to the binary hash, so Keychain items created by a previous build may not be readable after rebuilding or updating the app; signing in again replaces the unreadable item. A Developer ID signed build keeps the login across updates.
  - SHA-256 via CryptoKit is used only for the DeyeCloud API password hash, not for credential storage. Release archive checksums are computed separately with `shasum -a 256` during packaging.
  - App Sandbox is enabled with only the outgoing network client entitlement (`com.apple.security.network.client`).
- **Multi-Station Support:**
  - Automatic detection of multiple power stations linked to your account with a quick station switcher (`StationPickerView`). Station discovery pages through `station/list` (50 per page, up to 20 pages) and deduplicates by station ID.
  - Automatically selects single-station setups.
- **Automatic & Manual Refresh:**
  - Configurable background refresh intervals: 1m, 3m, 5m (default), 10m, 15m, or 30m.
  - One-click immediate manual refresh button.
  - Visual stale data indicators (warning when data is older than 15 minutes) with relative timestamps.
  - Access tokens are refreshed proactively before expiry (5-minute safety margin) and retried once on HTTP 401; a failed refresh asks you to sign in again.

---

## Technology Stack

| Component | Technology |
|---|---|
| **Language** | Swift 5 language mode (`SWIFT_VERSION = 5.0` in `project.pbxproj`; no strict-concurrency setting) |
| **User Interface** | SwiftUI on macOS 14.0+ (Sonoma or later) |
| **macOS Native Components** | `MenuBarExtra` (`.window`), `Window` scene, `Settings` scene, SF Symbols, `SMAppService` |
| **Networking & API** | `URLSession` (async/await), Codable JSON; actor-based API client with HTTP status validation and paginated station lookup |
| **Auth & Storage** | `TokenCoordinator` (proactive refresh and single 401 retry), macOS Keychain (generic passwords), `UserDefaults` for non-secret preferences, App Sandbox |
| **Cryptography** | Apple CryptoKit (SHA-256 for the DeyeCloud API password hash only) |
| **Build System** | Xcode project (`DeyeMacOS.xcodeproj`, source of truth). `Package.swift` is a secondary SPM executable manifest that excludes `Resources/` and is not used by the Makefile or CI. |

---

## Project Structure

```
deye-macos/
├── .github/
│   └── workflows/
│       └── manual-build-test.yml # Manual workflow_dispatch build-and-test workflow
├── scripts/
│   ├── build.sh                 # Debug/Release compilation script (ad-hoc signs output)
│   ├── run.sh                   # App build and launch script
│   ├── stop.sh                  # Process termination script
│   ├── test.sh                  # Hermetic unit test runner (xcodebuild test)
│   ├── install.sh               # Install to /Applications script
│   ├── package.sh               # Release distribution packaging (.zip + .sha256)
│   ├── release.sh               # End-to-end automated release cycle orchestrator
│   └── logs.sh                  # Live unified system log streaming script
├── dist/                        # Release distribution archives and checksums (git-ignored)
├── AGENTS.md                    # Repository rules and architecture notes for contributors
├── CHANGELOG.md                 # Keep a Changelog & Conventional Commits changelog
├── Makefile                     # CLI shortcuts (run, stop, install, package, release-*)
├── DeyeMacOS.xcodeproj/         # Xcode project bundle
│   └── project.pbxproj
├── DeyeMacOS/
│   ├── App/
│   │   ├── DeyeMacOSApp.swift   # App lifecycle, Window, MenuBarExtra & Settings definitions
│   │   └── AppState.swift       # ObservableObject, state management & polling logic
│   ├── Models/
│   │   ├── AppConfig.swift      # Persisted settings, defaults, legacy threshold migration
│   │   ├── DeyeModels.swift     # API DTOs, Credentials, MenuBarDisplayMode, data centers & URL validator
│   │   ├── PowerFlowPresentation.swift # Shared thresholds/deadbands and derived power-flow model
│   │   └── StationSnapshot.swift# Normalized real-time snapshot, threshold helpers & staleness
│   ├── Services/
│   │   ├── DeyeAPI.swift        # URLSession actor client: HTTP validation, error mapping, station paging
│   │   ├── TokenCoordinator.swift # Token cache, proactive refresh & single 401 retry
│   │   ├── TokenExpiry.swift    # Token expiry parsing and refresh safety margin
│   │   ├── CredentialStore.swift# Keychain-backed credential store + legacy migration
│   │   ├── KeychainClient.swift # Generic-password Keychain wrapper (injectable backend)
│   │   ├── CryptoHelper.swift   # CryptoKit SHA-256 hex utilities
│   │   ├── WindowManager.swift  # Main window lifecycle and startup visibility
│   │   ├── LaunchIntegration.swift # Dock visibility and SMAppService login item
│   │   └── Formatters.swift     # Power (W/kW), percentage, and timestamp formatters
│   ├── Views/
│   │   ├── MainDashboardView.swift  # Expanded desktop dashboard window
│   │   ├── MenuBarLabelView.swift   # Menu bar live status label (☀️/🔋)
│   │   ├── MenuBarPopoverView.swift # Menu bar quick popup view
│   │   ├── LoginView.swift          # Authentication screen with inline custom URL validation
│   │   ├── StationPickerView.swift  # Multi-station switcher modal
│   │   ├── SettingsView.swift       # Settings window (Genel, Başlangıç, Hesap, Hakkında tabs)
│   │   └── Components/
│   │       ├── EnergyCard.swift     # Metric status card component
│   │       ├── BatterySOCView.swift # Battery charge bar indicator
│   │       └── PowerFlowDiagram.swift # Dynamic animated energy flow diagram
│   ├── Resources/
│   │   ├── Info.plist               # App metadata (version linked to build settings)
│   │   ├── DeyeMacOS.entitlements   # App Sandbox & Network Client entitlements
│   │   └── Assets.xcassets/         # App icons and theme accent colors
├── DeyeMacOSTests/              # Hermetic XCTest suite (models, config, API stubs, token/credentials, formatters)
├── Package.swift                # Secondary SPM executable manifest (excludes Resources/; not used by Make/CI)
└── README.md
```

---

## Build, Run, and Installation

You can build, run, and manage the project directly from the terminal without opening Xcode:

### 1. Developer CLI Shortcuts (Make)

```bash
# Show available commands (Default when running 'make'):
make

# Build Debug configuration and launch in background:
make run

# Run in foreground with live console output:
make run-fg

# Terminate running app instance:
make stop

# Compile in Debug mode only:
make build

# Run unit tests (hermetic, no network):
make test

# Compile in Release (Production) mode only:
make release

# Package distribution archive (.zip & .sha256) under dist/:
make package

# Stream live system logs:
make logs

# Clean DerivedData cache and rebuild Debug:
make clean
```

### 2. Permanent macOS Installation (Production)

To install the app directly into your system's `/Applications` directory:

```bash
make install
# or: ./scripts/install.sh --release
```

This automated installation:
1. Compiles the app in **Release (Production)** configuration.
2. Performs local macOS ad-hoc code signing and clears Gatekeeper quarantine flags.
3. Installs the bundle into **`/Applications/Deye Solar Monitor.app`** (falling back to `~/Applications` if `/Applications` is not writable).
4. Registers with macOS LaunchServices so it appears instantly in **Spotlight (Cmd + Space)** and **Launchpad**.
5. Starts the menu bar app.

> **Tip:** To start the app automatically at login, use the **Başlangıç** tab in Settings (`Cmd + ,`) or add `Deye Solar Monitor` under *System Settings ➔ General ➔ Login Items*.

### 3. Installing from GitHub Releases (macOS Gatekeeper)

**Signing status:** Release archives are **ad-hoc signed** and **not notarized** by Apple, because this open-source project does not have a paid Apple Developer ID. macOS therefore cannot verify the app automatically, and Gatekeeper shows a warning the first time you open a downloaded copy:
> *“Deye Solar Monitor” Not Opened — Apple could not verify “Deye Solar Monitor” is free of malware...*

**Install only from this repository's [GitHub Releases](https://github.com/cemcakirlar/deye-macos/releases)** and check the download before opening it:

1. Download both `Deye-Solar-Monitor-vX.Y.Z-macOS.zip` and `Deye-Solar-Monitor-vX.Y.Z-macOS.zip.sha256` from the same release (replace `vX.Y.Z` with the release version you downloaded).
2. Verify the checksum in Terminal from the folder where you downloaded them:
   ```bash
   shasum -a 256 -c Deye-Solar-Monitor-vX.Y.Z-macOS.zip.sha256
   ```
   The command must print `Deye-Solar-Monitor-vX.Y.Z-macOS.zip: OK`. If it reports a failure, do not open the app; delete the download and download it again from the release page.
3. Unzip the archive and move `Deye Solar Monitor.app` to `/Applications`.

**Open the app the first time (recommended macOS route):**

1. Try to open **Deye Solar Monitor** from `/Applications`. macOS blocks the launch and shows the warning above.
2. Open **System Settings** ➔ **Privacy & Security**.
3. Scroll down to the **Security** section and click **Open Anyway** next to the message about *"Deye Solar Monitor"*. Authenticate with Touch ID or your password and confirm.
4. macOS remembers the approval; later launches open normally.

If you do not see **Open Anyway**, opening the app once (step 1) makes the message appear. If the setting is locked, click the lock icon and authenticate first.

**Do not disable Gatekeeper or strip the download quarantine flag** to get past the warning. **Open Anyway** allows only this app after your confirmation, whereas turning off Gatekeeper or clearing quarantine weakens protection for everything else you download.

---

## Manual CI

The repository includes a manual GitHub Actions workflow at `.github/workflows/manual-build-test.yml`. It runs only when a human starts it with `workflow_dispatch`; there are no `push`, `pull_request`, or scheduled triggers.

- **From GitHub:** open **Actions** → **Manual Build and Test** → **Run workflow**, then choose a branch and optionally a build configuration (default `Debug`).
- **From the terminal:** run `gh workflow run manual-build-test.yml` (add `-f configuration=Release` to build the Release configuration).

Use it as optional extra evidence before risky PRs or release preparation, not as a required status check. Local `make test` and `make build` remain the primary verification. The workflow runs `xcodebuild test` in Debug and `xcodebuild build` in the selected configuration (with `CODE_SIGNING_ALLOWED=NO`) on a pinned `macos-26` runner with Xcode 26.6. It requests only `contents: read`, needs no secrets, does not publish releases, and uploads logs and test results as artifacts.

---

## Networking & Authentication

- **Base URL validation:** Official data centers resolve to `https://<region>-developer.deyecloud.com/v1.0/`. Custom URLs are validated before use: HTTPS only, non-empty host, optional port 1–65535, and path `/v1.0` or `/v1.0/` (normalized to `/v1.0/`). Embedded credentials, query strings, and fragments are rejected. An invalid stored data center is replaced by the default Europe endpoint, repaired in preferences, and reported to the user once.
- **Token lifecycle (`TokenCoordinator`):** `DeyeAPI.fetchToken` parses `expiresIn` (seconds) into `AccessToken`. `TokenCoordinator` refreshes proactively 5 minutes before expiry (the margin is capped at half the token lifetime), persists only the non-secret refresh deadline, coalesces concurrent refreshes, and retries an authenticated call at most once after HTTP 401. A second 401 or a failed refresh clears the token and asks the user to sign in again.
- **API client (`DeyeAPI` actor):** Validates HTTP status before decoding (401 becomes `unauthorized`; 400/403 on `account/token` become invalid credentials; other 4xx are request errors; 5xx are server errors), sanitizes server messages (control characters collapsed, 200-character cap, markup ignored), reports decoding and network failures separately, and pages `station/list` at 50 items per page (up to 20 pages) while deduplicating by station ID.

---

## Initial Setup & Configuration

Upon first launch, enter your DeyeCloud API developer credentials:

1. **Veri Merkezi (Data Center):** Choose the region where your Deye account was registered (*Europe, Turkey & Africa*, *Americas*, *India*, or enter a *Custom URL* using HTTPS and ending in `/v1.0` or `/v1.0/`, normalized to `/v1.0/`).
2. **App ID:** Your App ID from the DeyeCloud Developer Portal.
3. **App Secret:** Your App Secret from the DeyeCloud Developer Portal.
4. **Email / Username:** Your Deye registered user account.
5. **Password:** Your Deye account password.

Secrets (App Secret, password, access token) are saved in the macOS Keychain, while App ID, email/username, and data center selection live in the app's sandboxed preferences. Subsequent launches will automatically log in and begin streaming data without prompting (ad-hoc signed local builds may need a fresh sign-in after a rebuild; see Security-First Architecture above).

### Threshold & Sensitivity Tuning

To filter out CT clamp and BMS measurement noise or calibrate when power flow arrows activate:
1. Open **Settings** (`Cmd + ,`) and select the **Genel** tab.
2. Fine-tune:
   - **Grid Import Threshold:** Wattage sensitivity when purchasing power from the grid (default: 150 W).
   - **Grid Export (Sell) Threshold:** Wattage sensitivity when selling power to the grid (default: 150 W).
   - **Battery Charge Threshold:** Wattage sensitivity when charging the battery (default: 200 W).
   - **Battery Discharge Threshold:** Wattage sensitivity when draining the battery to supply household loads (default: 200 W).
3. Each threshold accepts 0–1000 W (25 W steps) or quick presets of 0, 50, 100, 150, 200, and 300 W; the default preset is marked in Settings.
4. Readings below these thresholds are considered stable / idle (0 W).

---

## Release Management & Release Cycle

The project adheres to **[Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html)**, **[Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/)**, **[Keep a Changelog](https://keepachangelog.com/en/1.1.0/)**, and **GitHub Releases** standards.

**Default release = patch.** Agents and humans should run `make release-patch` (or `make release-publish` / `make release-dry-run`, which default to patch) unless Cem explicitly asks for a minor or major bump.

### Single-Command Release Orchestration

Run any of the following commands to execute the full release cycle in a single automated step:

```bash
# 1. Patch Release — DEFAULT (e.g. 1.0.3 -> 1.0.4)
make release-patch

# 2. Minor Release — only when explicitly requested (e.g. 1.0.0 -> 1.1.0)
make release-minor

# 3. Major Release — only when explicitly requested (e.g. 1.0.0 -> 2.0.0)
make release-major

# 4. Explicit Version Specification (omit VERSION to default to patch)
make release-publish VERSION=1.2.0

# 5. Safe Simulation (Dry-Run; defaults to patch unless VERSION is set)
make release-dry-run
```

### What Happens During the Release Cycle?

1. **Preflight Checks:** Checks required tools (`git`, `xcodebuild`, `ditto`, `shasum`; `gh` is required for publishing unless `--no-push` or `--dry-run`), warns when the current branch is not `main`, requires a clean git working tree unless `--allow-dirty` or `--dry-run`, and refuses to reuse an existing local or remote release tag.
2. **Version Bump:** Updates `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` (build number) in `DeyeMacOS.xcodeproj/project.pbxproj`.
3. **Dynamic UI Synchronization:** The application UI dynamically reads the version string from the main bundle.
4. **Changelog & Release Notes Generation:** Automatically parses Conventional Commits (`feat:`, `fix:`, `perf:`, `chore:`, etc.) since the previous git tag and prepends the categorized release notes plus a short Gatekeeper note linking to the README to `CHANGELOG.md`.
5. **Production Build & Artifact Packaging:**
   - Compiles in Release mode.
   - Archives the `.app` bundle via Apple's official `ditto -c -k --keepParent` command to preserve permissions, symlinks, and macOS metadata into `dist/Deye-Solar-Monitor-vX.Y.Z-macOS.zip`.
   - Computes SHA-256 integrity checksum into `dist/Deye-Solar-Monitor-vX.Y.Z-macOS.zip.sha256`.
6. **Git Commit & Tag:**
   - Commits version bumps with `chore(release): vX.Y.Z`.
   - Creates an annotated Git tag `vX.Y.Z`.
7. **Git Push & GitHub Release:**
   - Pushes the current branch and annotated tag to the remote repository without force-pushing.
   - Uses `gh release create` to publish the official GitHub Release with release notes, zip archive, and SHA-256 checksum asset attached (or updates an existing release with `gh release edit`/`upload`).

---

## License

This project is licensed under the [MIT License](LICENSE).
