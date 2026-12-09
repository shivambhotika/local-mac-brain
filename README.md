# Dowse

A free, open-source, local-first Mac app that finds anything on your Mac, keeps it tidy and does file chores safely, all on-device.

## Current status

Milestone 2 (Dowse app foundation) is implemented: everything from Milestone 1 plus the real macOS app, all five design screens, and the full undo architecture. The work is under review in a pull request; `main` holds Milestone 1.

Implemented and tested:

- Swift 6 package targeting macOS 15+, with `App`, `Engine`, `Models`, `Actions`, `Evals`, `Docs`, `DesignSystem`, `AppUI`, and `EngineTests` targets.
- Default-deny outbound networking with a persisted kill switch, per-purpose authorization contexts, an audit log of every decision, and production-source static audits.
- SQLite in WAL mode with `auto_vacuum=INCREMENTAL`, foreign keys enabled, the schema from `Docs/SPEC.md` section 6.1, the `volumes` table, FTS5 file-name search, and a working sqlite-vec `vec0` table.
- Layered file identity using bookmark data, inode plus volume UUID, path, and lazy SHA-256; inode-reuse detection; 10,000 files register in about a second.
- Action Ledger move, Trash, and content-change undo: resumable and idempotent per-entry undo states, post-change fingerprints, Keep-both/Replace/Leave-it conflict resolution, atomic writes, APFS `clonefile` with same-volume snapshots, batch undo, and interrupted-operation recovery.
- The Dowse menu bar app (`com.dowsemac.Dowse`): Command Bar on ⌥Space with Ask/Do mode chips and a fuzzy action panel, Main Window with Cleanup, undo sheet wired to the real ledger, first-run flow, and Settings → Network with the live audit log. XcodeGen produces the shippable `Dowse.app`.
- Lexical search over a 50,000-file index returns in under 50 ms; Command Bar warm-open measures about 120 ms (budget 150 ms), instrumented with signposts.
- Real window captures of every screen in light and dark, produced by a fixture pipeline the UI test suite runs on CI.
- GitHub Actions CI running `swift build`, `swift test` and the UI test capture matrix on macOS.

Not started, per the milestone boundary: file watching, indexing extractors, semantic retrieval, XPC inference, MCP, phone access, rules, and cleanup automation.

## Build and test

```sh
swift build
swift test
```

The current verification result is 46 Swift Testing tests passed, 0 failed, 0 skipped, with zero compiler warnings, plus the UI test capture matrix.

## Repository layout

| Path | What it is |
| --- | --- |
| `App/` | Dowse app entry, menu bar agent, fixture capture pipeline. |
| `AppUI/` | All five screens as an SPM library so CI compiles them. |
| `DesignSystem/` | DESIGN.md tokens: colour, type, motion. |
| `UITests/` | UI test driving the fixture capture matrix. |
| `project.yml` | XcodeGen spec for the shippable `Dowse.app`. |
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

## What this app can ever contact

Dowse is local-first and default-deny: all networking goes through a single audited gate, the kill switch persists across launches, and `file://` reads are never gated because they are not network. The only remote hosts the app can ever contact, each only at the user's explicit action and each logged in Settings → Network:

- **huggingface.co** — one-time download of the on-device semantic search models, only if you enable semantic search.
- **github.com** — automatic update checks, only if turned on in Settings.
- Web capture and the paired phone are future milestones and will be documented here before they ship.

No analytics, no telemetry, no account, no other hosts.

## License

Dowse is open source under the [MIT license](LICENSE). Vendored dependencies keep their own licenses in `Vendor/grdb-vector/` (GRDB: MIT; sqlite-vec: MIT/Apache-2.0; see `Docs/DECISIONS.md`).
