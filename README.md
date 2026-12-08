# Local Mac Brain

A free, open-source, local-first Mac app that finds anything on your Mac, keeps it tidy and does file chores safely, all on-device.

## Current status

Milestone 1 is implemented locally: the Swift package scaffold, default-deny `NetworkGate`, GRDB/sqlite-vec database schema, layered file identity store, and undoable Action Ledger.

Implemented and tested:

- Swift 6 package targeting macOS 15+, with `App`, `Engine`, `Models`, `Actions`, `Evals`, `Docs`, and `EngineTests` targets.
- Default-deny outbound networking with a single kill switch and production-source static audits.
- SQLite in WAL mode with `auto_vacuum=INCREMENTAL`, foreign keys enabled, the schema from `Docs/SPEC.md` section 6.1, the `volumes` table, FTS5 triggers, and a working sqlite-vec `vec0` table.
- Layered file identity using bookmark data, inode plus volume UUID, path, and lazy SHA-256.
- Action Ledger move, Trash, and content-change undo, including APFS `clonefile`, non-APFS copy fallback, batch undo, and interrupted-operation recovery.
- GitHub Actions CI workflow running `swift build` and `swift test` on macOS.

Not started, per the milestone boundary: file watching, indexing extractors, search, XPC inference, Command Bar UI, Main Window UI, MCP, phone access, rules, and cleanup.

## Build and test

```sh
swift build
swift test
```

The current local verification result is 31 Swift Testing tests passed, 0 failed, 0 skipped, with zero compiler warnings.

## Repository layout

| Path | What it is |
| --- | --- |
| `App/` | Minimal SwiftUI app entry target. |
| `Engine/` | Core safety foundation: network gate, database, file identity, action ledger. |
| `Models/` | Model-provider interfaces only; no model weights or inference in the app process. |
| `Actions/` | File-action planning primitives. |
| `Evals/` | Evaluation harness placeholder for later milestones. |
| `Vendor/grdb-vector/` | Vendored GRDB + sqlite-vec + custom SQLite build (see dependency note). |
| `Tests/EngineTests/` | Milestone 1 safety, schema, identity, and undo tests. |
| `Docs/PRD.md` | Product scope, milestones and acceptance criteria. Wins on scope. |
| `Docs/SPEC.md` | Engineering spec: schema, file identity, models, budgets. Wins on technical detail. |
| `Docs/DECISIONS.md` | Open questions and implementation decisions. |
| `DEVIN_PROMPT.md` | Milestone prompt used to guide the implementation. |

## Dependency note

The schema requires sqlite-vec's `vec0` virtual table, which Apple's system SQLite cannot load as an extension. The package therefore vendors `grdb-vector` (GRDB 7.10.0 + sqlite-vec v0.1.7 + custom SQLite build with FTS5) at pinned upstream commit `69f32e30a48cadb6121d45de6fe33b8ae9903a5b` into `Vendor/grdb-vector` and depends on it by local path, so builds never depend on network access or upstream availability. Licenses are bundled in the vendor directory; details and the exact trimming rationale are in `Docs/DECISIONS.md`.
