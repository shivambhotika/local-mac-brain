# Devin launch prompt — Milestone 1

Paste everything inside the box into a new Devin session. Choose **macOS** as the platform and connect the `local-mac-brain` GitHub repo first.

For later milestones: change the "Task for this session" line to the next milestone, and replace the "Done means" list with that milestone's checklist from `Docs/PRD.md`.

```text
Setup: If Docs/PRD.md and Docs/SPEC.md are not already in the repo, save the attached files there (the PRD as Docs/PRD.md, the engineering spec as Docs/SPEC.md), create an empty Docs/DECISIONS.md, and commit them before writing any code.

You are building Local Mac Brain, a free, open-source, local-first macOS app. Run on the macOS platform.

Read first:
1. Docs/PRD.md - product scope, milestones, acceptance criteria. Wins on scope.
2. Docs/SPEC.md - engineering spec. Wins on any technical detail.

Task for this session: Milestone 1 only (network gate, database, Action Ledger). Do not start Milestone 2.

Stack: Swift 6, SwiftUI + AppKit, Swift Package Manager, GRDB (SQLite). Target macOS 15.0+, with #available(macOS 26.0, *) gates for Apple Foundation Models.

Invariants, from the first commit:
1. Every outbound network call goes through NetworkGate. Allowed only: user-started web capture, model download, update check, paired Bonjour/Tailscale phone access. One switch blocks all four. A CI test fails on any other connection.
2. Every file change goes through ActionLedger. Deletes use FileManager.trashItem, never rm or unlink on user files. Moves are undone by moving back. Content-changing chores clone first (clonefile on the same APFS volume; full copy elsewhere; refuse if space is short).
3. File identity is layered: bookmark, then inode + volume UUID, then path, then lazy SHA-256. Never mark files on an unmounted volume as deleted.
4. SQLite: WAL, auto_vacuum=INCREMENTAL at creation, foreign_keys=ON on every connection, schema exactly as Docs/SPEC.md section 6.1, including the volumes table and the chunks_ai / chunks_ad / chunks_au triggers.
5. The main app process never loads model weights; inference belongs in an XPC service (later milestone).
6. Skip .git, node_modules, DerivedData, .build, target. Only touch folders the user granted.
7. No telemetry, no API keys, no paid services, no dependencies beyond those named without asking.

Working rules:
- Write tests first. File tests run only in temporary directories, never on real user folders.
- Apple Foundation Models may not be available in this virtual machine: keep Tier 0 behind an interface that tests can replace with a stand-in.
- Small commits. Open one pull request at the end of the milestone.
- If the spec is unclear or looks wrong, stop and write the question in Docs/DECISIONS.md and the PR instead of guessing.

Done means:
- swift build and swift test pass in CI.
- NetworkGate: an unapproved URLSession call fails in a test.
- File identity: rename, move, atomic save (new inode, same path) and a simulated unmounted volume all keep the right record.
- Ledger: move + undo, Trash + undo, clone + undo for a content change, the non-APFS fallback, a 1,000-file batch undo, and a crash between steps leaves a recoverable state.
- Report test counts, any skipped tests and why, and open questions.
```
