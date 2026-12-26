# Changelog

All notable changes to the Deye Solar Monitor for macOS project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

> **macOS Gatekeeper note:** Because this open-source build is distributed outside the Mac App Store without a paid Apple Developer ID, release archives are ad-hoc signed and not notarized, so macOS Gatekeeper may show a warning on first launch after downloading from GitHub Releases. See [Installing from GitHub Releases (macOS Gatekeeper)](README.md#3-installing-from-github-releases-macos-gatekeeper) in the README for how to verify the SHA-256 checksum and open the app with **System Settings ➔ Privacy & Security ➔ Open Anyway**.

## [v1.1.0] - 2026-12-27

### 🚀 Features
- feat(security): store credentials in macOS Keychain with migration (#15) (`9df1b70`)

### 🐛 Bug Fixes
- fix(security): validate custom data center URLs strictly (#22) (`8aef502`)
- fix(api): page through all stations in listStations (#21) (`4b3de41`)
- fix(api): validate HTTP status and report DeyeAPI errors accurately (#18) (`272ae56`)
- fix(release): fail closed in build and release scripts (#17) (`b04fda8`)
- fix(auth): refresh expired access tokens on every API call (#16) (`012a94d`)

### ⚡ Performance & Refactoring
- refactor: centralize derived power-flow presentation across views (#19) (`877d5eb`)

### 🔧 Maintenance & Tooling
- docs(install): record ad-hoc signing decision and replace Gatekeeper bypass guidance (#24) (`67292ac`)
- docs: align README with actual behavior and dedupe Gatekeeper notes (#23) (`0904e26`)
- ci: add manual workflow_dispatch build-and-test workflow (#20) (`e4acca7`)
- test: add hermetic unit test target and make test command (#14) (`8ea3273`)
- docs: add AGENTS.md with repo rules, architecture map, and workflow (#13) (`812875e`)

---

### 🍏 macOS Installation & Gatekeeper Note
First launch from the downloaded zip may be blocked by Gatekeeper because the app is ad-hoc signed and not notarized. See [Installing from GitHub Releases (macOS Gatekeeper)](README.md#3-installing-from-github-releases-macos-gatekeeper) in the README to verify the SHA-256 checksum and open the app with **System Settings ➔ Privacy & Security ➔ Open Anyway**.


## [v1.0.4] - 2026-09-26

### 🚀 Features
- feat(menubar): add Settings gear next to refresh in popover (`5b64848`)
- feat(settings): add Dock visibility and Open at Login toggles (`9a2a2b2`)

### ⚡ Performance & Refactoring
- refactor(settings): move startup toggles to Başlangıç tab (`ea5664d`)

### 🔧 Maintenance & Tooling
- docs(release): default release is patch unless explicitly minor/major (`6a18aec`)

### 📦 Other Changes
- Revert "chore(release): v1.1.0" (`51ae979`)
- merge: Dock/Login settings, Başlangıç tab, popover gear (`f3d497c`)

## [v1.0.3] - 2026-09-24

### 🐛 Bug Fixes
- fix(window): prevent main window from showing on launch when disabled (`a6c24dd`)

### 🔧 Maintenance & Tooling
- chore(scripts): fix eof handling in changelog parser (`216453b`)

## [v1.0.2] - 2026-09-24

### ⚡ Performance & Refactoring
- refactor(window): improve main window management and settings integration (`a0d1f87`)
- refactor(window): own main window lifecycle in WindowManager (`0215dae`)
- refactor(settings): type settings behind AppConfig (`4b6fad9`)

### 🔧 Maintenance & Tooling
- docs: add window and settings refactor prompts (`159c653`)

## [v1.0.1] - 2026-09-24

### 🚀 Features
- feat: allow user-selected and custom Deye data centers at login (`ec79c29`)
- feat: add directional power thresholds and fix grid import/export sign convention (`3f62ec7`)

## [v1.0.0] - 2026-09-24

### 🚀 Features
- **license**: Open-sourced under the MIT License (`6e48380`)
- **app**: Initial release of Deye Solar Monitor native macOS menu bar application (`67b9bab`)
- **auth & storage**: Apple sandbox-secured CredentialStore with persistent session management (`410e83e`)
- **station switcher**: Multi-station discovery and quick switcher interface (`410e83e`)
- **thresholds**: Configurable grid power thresholds and dynamic solar status indicators (`3b099d8`)
- **window management**: Menu bar popover with configurable launch window visibility preferences (`9a94188`)
- **automation & scripts**: CLI build, run, stop, install, package, and release scripts with Makefile integration (`51e59dd`)
- **branding**: macOS HIG-compliant custom squircle application icon set (`a4cc0d9`)
- **security**: Security disclaimers, privacy policy strings, and expanded .gitignore rules (`79bf026`)
