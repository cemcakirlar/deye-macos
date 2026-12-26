# AGENTS.md

Repo-specific rules for agents and contributors working on **Deye Solar Monitor** (`deye-macos`).

## Project overview

Native macOS menu-bar-first SwiftUI app for monitoring Deye solar inverters and home batteries through the DeyeCloud Open API. The Xcode project (`DeyeMacOS.xcodeproj`) is the build source of truth.

Architecture map:

| Path | Responsibility |
|---|---|
| `DeyeMacOS/App/DeyeMacOSApp.swift` | Entry point (`AppDelegate` + `@main` app). Sets Dock visibility before launch and declares the main `Window` (`id: "main"`), `MenuBarExtra` (`.window` style), and `Settings` scene. |
| `DeyeMacOS/App/AppState.swift` | `@MainActor` `ObservableObject`: session/login state, polling timer, station selection, snapshot cache, config accessors, login/logout/refresh. |
| `DeyeMacOS/Models/` | `AppConfig` (persisted settings, legacy threshold migration), `DeyeModels` (API DTOs, credentials, menu-bar modes, data centers), `StationSnapshot` (normalized telemetry, threshold helpers, staleness). |
| `DeyeMacOS/Services/` | `DeyeAPI` (actor `URLSession` client), `CredentialStore` (Keychain-backed credential storage and legacy `UserDefaults` migration), `KeychainClient` (generic-password Keychain wrapper with injectable backend), `CryptoHelper` (SHA-256 hex), `WindowManager` (main window lifecycle), `LaunchIntegration` (Dock policy and login item), `Formatters`. |
| `DeyeMacOS/Services/WindowManager.swift` | Owns the main window: closing hides it (`orderOut`), reopening shows it, startup visibility follows `showMainWindowOnLaunch`; app stays alive with no visible windows. |
| `DeyeMacOS/Views/` | `MainDashboardView`, `MenuBarLabelView`, `MenuBarPopoverView`, `LoginView`, `StationPickerView`, `SettingsView`. |
| `DeyeMacOS/Views/Components/` | `EnergyCard`, `BatterySOCView`, `PowerFlowDiagram`. |
| `DeyeMacOS/Resources/` | `Info.plist`, `DeyeMacOS.entitlements`, `Assets.xcassets`. |

Menu-bar-first behavior: the Dock icon is hidden by default (`showInDock = false`, activation policy `.accessory`); the main dashboard window is opt-in at launch.

## Build and toolchain

- Xcode project: `DeyeMacOS.xcodeproj` (scheme `DeyeMacOS`), deployment target macOS 14.0+, `SWIFT_VERSION = 5.0` (Swift 5 language mode).
- `Package.swift` is a secondary SPM executable target only (it excludes `Resources/`); do not treat it as replacing the Xcode build.
- Run commands from the repo root. The `Makefile` wraps scripts in `scripts/`:

| Command | Action |
|---|---|
| `make build` | Compile Debug configuration (`scripts/build.sh --debug`). |
| `make release` | Compile Release configuration (`scripts/build.sh --release`). |
| `make run` / `make run-fg` | Build Debug and launch in background / run in foreground with console output. |
| `make stop` | Terminate the running app. |
| `make clean` | Remove `.build/DerivedData`. |
| `make logs` | Stream unified logs for `DeyeMacOS`. |
| `make package` | Release build plus zipped app and `.sha256` under `dist/`. |
| `make install` | Release build, install to `/Applications` (falls back to `~/Applications`), ad-hoc sign, launch. |
| `make help` | Default goal; list commands. |
| `make release-patch` / `release-minor` / `release-major` | Release with SemVer bump. |
| `make release-publish VERSION=x.y.z` | Release a specific version (defaults to patch when `VERSION` is unset). |
| `make release-dry-run` | Simulate the release cycle without permanent changes. |

- Build output: `.build/DerivedData/Build/Products/<Config>/DeyeMacOS.app`.
- **Tests:** `DeyeMacOSTests` XCTest target covers pure model, config, formatter, epoch, credential store, and Keychain wrapper logic. Run `make test` (or `xcodebuild test -project DeyeMacOS.xcodeproj -scheme DeyeMacOS -destination 'platform=macOS'`). Tests are hermetic: no network calls, no `UserDefaults.standard` use, and no real Keychain access (credential tests inject in-memory fakes).
- **CI:** manual-only. The only workflow is `.github/workflows/manual-build-test.yml` (`workflow_dispatch` only, no automatic triggers), which runs the unit tests and app build on a pinned `macos-26` runner with Xcode 26.6 and uploads logs and test results. Trigger it only on explicit owner request (see Workflow).

## Conventions

- `AppState` is `@MainActor`; keep UI state changes on the main actor.
- Threshold sign conventions:
  - Grid/wire power: **positive = import/buying**, **negative = export/selling**.
  - Battery power: **positive = discharge**, **negative = charge**; `chargePowerW` and `dischargePowerW` are positive magnitudes.
  - Thresholds are positive deadbands: values between import/export or charge/discharge thresholds are treated as balanced/idle (`0 W`).
- User-facing UI strings are **Turkish**; documentation, new/edited code comments, and commit messages are **English**.
- Use **Conventional Commits** (`feat:`, `fix:`, `refactor:`, `docs:`, `chore:`, `perf:`, `test:`, etc.); `scripts/release.sh` parses them to build the changelog.
- Persist user settings through `AppConfig`; store credentials only through `CredentialStore`.

## Security guardrails

- Never commit credentials, tokens, keys, or secrets, and never print or paste them into logs, issues, PRs, or chat.
- Credentials (`appSecret`, `password`, `access_token`) are stored via `CredentialStore` as macOS Keychain generic-password items: service `com.deye.DeyeMacOS.credentials`, accounts `app_secret` / `password` / `access_token`. The default file-based Keychain is used; it ignores `kSecAttrAccessible*`, so do not set or claim data-protection accessibility attributes for these items. Never store secrets in `UserDefaults` or any other plaintext store. Legacy plaintext `deye_cred_*` keys (and the older base64 `deye_sec_store_*` keys) are migrated once at startup and deleted; a legacy key never overwrites an existing Keychain value. Do not add another secret store in the meantime.
- App Sandbox with `com.apple.security.network.client` is intentional. Do not weaken, remove, or broaden entitlements or permissions without explicit owner approval.
- Custom data-center endpoints must use **HTTPS**. URL validation is tracked separately; do not introduce plain HTTP or non-TLS endpoints.

## Signing & distribution

- **Current path: ad-hoc signing.** Release archives are ad-hoc signed (`codesign --sign -`) and not notarized because the project does not have a paid Apple Developer ID. Homebrew cask distribution is not chosen; releases are published only on GitHub Releases.
- **Developer ID / notarization is a future owner decision** with an annual Apple fee. If chosen later, signing keys and secrets must live in CI secrets or the local macOS keychain, never in the repository, build logs, or release notes; update `scripts/package.sh` and `scripts/release.sh` as part of that change.
- **User-facing guidance:** keep the README Gatekeeper section honest and point users to verify the SHA-256 checksum and open the app with **System Settings ➔ Privacy & Security ➔ Open Anyway**. Never put quarantine-clearing commands in the README or generated release notes.

## Workflow

- Open or reference an issue first for non-trivial work, and wait for owner/lead approval before implementing.
- Branch from an up-to-date `main` as `task/<issue>-<slug>` (for example `task/3-agents-md`). One branch and one PR per work item. Never push directly to `main`.
- PR body includes goal, changes, `Risk: routine` or `Risk: owner-required`, checks/evidence (every command with its result; skipped checks as `not run — <reason>`), and risks/follow-ups.
- Review and QA happen before merge. Merge policy is **risk-based under lead authority**: routine PRs may be merged by the lead after review/QA and checks pass; owner-required PRs, including changes to repository rules such as `AGENTS.md`, security, dependencies, CI, or broad changes, wait for Cem's explicit approval. Developers, reviewers, and QA never merge or force-push shared branches.
- Manual CI only: agents never add, change, or trigger CI on their own. The manual `.github/workflows/manual-build-test.yml` workflow uses `workflow_dispatch` only (no `push`/`pull_request` triggers) and runs build + unit tests, always uploading logs and test results as artifacts. Trigger it only on explicit owner request from the GitHub **Actions** tab (**Manual Build and Test** → **Run workflow**) or with `gh workflow run manual-build-test.yml`; local `make test` and `make build` remain primary.

## Release rules

- Default release is **patch**. Use minor or major only when Cem explicitly asks.
- The release flow (`scripts/release.sh`) updates `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` in `project.pbxproj`, prepends categorized release notes to `CHANGELOG.md`, commits `chore(release): vX.Y.Z`, creates annotated tag `vX.Y.Z`, pushes, and publishes a GitHub Release with zip and checksum via `gh`.
- Changelog/tag discipline: follow Keep a Changelog + Conventional Commits, one annotated tag per release, and **never force-push or rewrite release tags**. Releases are owner-driven; run release commands only on explicit Cem request.
- Use `make release-dry-run` to simulate without mutations.

## Known pitfalls

- `scripts/build.sh` pipes `xcodebuild` through `grep ... || true` and can report success from a stale `.app` bundle; `scripts/release.sh` can hide commit failures and force-pushes tags. Tracked in #5.
- Derived grid/battery power-flow and threshold logic is duplicated across `MainDashboardView`, `MenuBarPopoverView`, `MenuBarLabelView`, `PowerFlowDiagram`, and `SettingsView`; update all surfaces together until centralized in #7.
- Keychain and ad-hoc signing: the data-protection keychain (`kSecUseDataProtectionKeychain`) needs restricted `keychain-access-groups` / application-identifier entitlements authorized by a provisioning profile; ad-hoc signed builds get `errSecMissingEntitlement` (and adding the entitlement ad-hoc kills the process). The data-protection-only `kSecAttrAccessible*` attributes are ignored by the file-based keychain, so do not set or claim them there. The file-based keychain's item ACL is bound to the creating binary's cdhash, so a rebuild with a new cdhash cannot read older items (`errSecAuthFailed`). `SystemKeychainBackend` disables user interaction so this never turns into recurring system password prompts; the app surfaces an error and asks for a fresh sign-in. Saving fresh credentials over an unreadable item skips the unusable backup and replaces it (delete + re-add), so re-login works. Login persists across relaunches of the same build; prompt-free persistence across rebuilds/updates requires Developer ID signing (or provisioning-authorized keychain entitlements, which requires owner approval). Do not "fix" this by adding entitlements or signing identities on your own.
