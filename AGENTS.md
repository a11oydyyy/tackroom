# Tackroom Agent Guide

Native macOS app and CLI for managing Agent Skills across AI coding agents.

## Layout

- `Sources/TackroomKit/` — pure domain library (scanning, adapters, git store, operations, updates, MCP, docs).
- `Sources/TackroomApp/` — SwiftUI app shell (`AppModel`, views, menu bar, preview/confirm flow).
- `Sources/tackroom/` — inspection, proposal submission, and the local MCP launcher.
- `Tests/TackroomKitTests/` — Swift Testing suite including `ArchitectureBoundaryTests`.
- `Localization/` — `zh-Hant` source keys; `zh-Hans` and `en` `.lproj` string tables.
- `scripts/` — build, gate, live agent cross-checks, and isolated verification harness.

## Architecture Invariants

See `Tests/TackroomKitTests/ArchitectureBoundaryTests.swift`.
1. `TackroomKit` never imports UI/macOS frameworks (`SwiftUI`, `AppKit`, `QuickLook`, `Observation`, `UniformTypeIdentifiers`, `CoreServices`).
2. The CLI inspects state and submits proposals via `ProposalQueue().submit`. `tackroom mcp run <id>` reads an approved launch from Keychain and starts its program. The CLI cannot edit settings or skills or call `Operations.execute`.
3. Only `Sources/TackroomKit/Paths.swift` resolves the real home. Use `Paths.home` or `Paths.expand` to honor `TACKROOM_HOME`.
4. User changes require a `Plan` preview and explicit confirmation in `TackroomApp`. This includes edits to Claude Code and Codex MCP settings.

## Standard Commands

- `./scripts/check.sh` — primary gate: `swift build`, parallel `swift test`, and zero-missing localization check (auto-sets Xcode `DEVELOPER_DIR` when CommandLineTools is active).
- `./scripts/build-app.sh` — builds locally signed `build/Tackroom.app`.
- `./scripts/verify-loaded.sh` — compares Tackroom inventory with real agent loaders.
- `./scripts/verify-mcp.sh` — compares Tackroom MCP overview with real agent configs.

## Localization Rules

- Traditional Chinese (`zh-Hant`) string literals are both source text and localization keys via `L(...)`.
- `./scripts/check.sh` fails if `zh-Hans` or `en` has any missing translation.

## Verification & Workflow

- Runtime verification skill: `.agents/skills/verify-tackroom/SKILL.md`
- Control CLI: `scripts/verify-tackroom.sh` (`doctor`, `seed`, `cli`, `snapshot`, `inspect`, `cleanup`) using isolated `TACKROOM_VERIFY_DIR` / `TACKROOM_HOME`.
- Feature Map: `docs/features/README.md` (update it alongside `scripts/verify-tackroom.sh` whenever user-facing flows change).
- Concurrency/state changes: when modifying async sync, journal recovery, or multi-actor proposal races, document state transitions and invariants first and add concurrency tests.
- Before review, verify user-facing behavior with the built binary in isolation.
