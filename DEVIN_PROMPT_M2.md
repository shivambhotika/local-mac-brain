# Paste this into Devin

You are continuing work on a native macOS app in this repo (the folder is `local-mac-brain`, branch `milestone-1-foundation`). The product is now called **Dowse**.

## Read first, in this order
1. `Docs/PRODUCT_DECISIONS.md`: latest decisions. It wins over the other docs where they disagree.
2. `Docs/BUGS.md`: 14 bugs found in Milestone 1, with fixes and the tests to add.
3. `Docs/DESIGN.md` and every image in `Docs/design/`: the UI to build. The images are the source of truth for layout.
4. `Docs/PRD.md`, `Docs/SPEC.md`, `Docs/DECISIONS.md`: the full product and engineering spec (older name "Local Mac Brain").

## Hard rules (unchanged)
- Tests run only in temporary folders. Never read, move, trash or modify anything in my real home folders (Desktop, Documents, Downloads, Pictures and so on).
- No telemetry, no analytics, no API keys, no paid services, no network calls except through NetworkGate.
- Deleting means moving to the Trash. Never permanently delete user files.
- Swift 6 strict concurrency, macOS 15+. Keep the existing invariants: `foreign_keys=ON`, the FTS triggers, unmounted volumes are never treated as deleted, and the main app never loads model weights.
- Work on a new branch `milestone-2-dowse` off `milestone-1-foundation`. Make small commits with clear messages. Open a PR at the end; do not merge.

## Work, in this order. Finish each phase green before starting the next.

### Phase A: fix the bugs (Docs/BUGS.md items 1–11, 13, 14)
- For each bug, write the failing test first, then fix it. Use the test list at the bottom of BUGS.md.
- Schema changes go in a new GRDB migration (never edit the Milestone 1 migration): `ledger_entries.seq`, per-entry undo state, `files.needs_reindex`, stored trashed URL, post-change file fingerprint.
- Gate: `swift build` and `swift test` pass with zero warnings in the targets you touched. Add the results to the PR description.

### Phase B: rename to Dowse
- Rename the user-facing name, the README, the app target and product name (`Dowse`), the bundle ID `com.dowsemac.Dowse` and the log subsystem.
- Keep module names only if renaming them would be risky; note it in the PR.
- Update the titles of PRD.md and SPEC.md to Dowse. Add a line at the top: "Formerly Local Mac Brain".

### Phase C: a real app bundle + the design system (bug 12)
- Add an XcodeGen `project.yml` that builds `Dowse.app` with:
  - Info.plist and entitlements (no sandbox; hardened runtime);
  - the app icon generated from `Docs/design/icon.svg` (1024 master → asset catalog);
  - an `LSUIElement` agent that also offers a window, with a menu bar template glyph (DESIGN.md §8, no popover; the menu has Open Dowse, Search ⌥Space, Pause indexing, Settings, Quit);
  - Engine, Models and Actions kept as SPM packages.
- Document the build in README: `brew install xcodegen && xcodegen && xcodebuild …`.
- Create a `DesignSystem` module: colour tokens for light and dark (DESIGN.md §2), type styles, the `Keycap` view, `ResultRow`, `SectionLabel`, `FooterBar`, `ActionPanel`, primary, ore and secondary buttons, and `StatusDot`. Respect Reduce Motion and Reduce Transparency.
- Gate: the app launches, the menu bar glyph shows, and SwiftUI previews of each component render in both light and dark.

### Phase D: build the screens against the real engine
1. **Command Bar** (DESIGN.md §4, image 01):
   - global hotkey ⌥Space, configurable with conflict detection (PRODUCT_DECISIONS §3);
   - non-activating panel, lexical (FTS) search wired to the engine, grouped results, match highlighting;
   - ⌘K action panel with Open, Show in Finder, Quick Look, Copy path, Move to…, and Move to Trash (via the ledger);
   - footer status and toasts with Undo;
   - the `?` and `>` modes show their UI states. Wire them to real logic only where the engine already supports it; otherwise show a clear "coming in Milestone 3" empty state, never fake data.
2. **Main Window** (§5, image 03): sidebar and the five views. Cleanup is fully working for exact duplicates (hash-based, keep oldest by default, preview → confirm → Trash via the ledger). The other views can be empty states for now.
3. **Undo sheet** (§6, image 04): driven by the new per-entry undo states and conflict detection from Phase A. Make it reachable from History and from toasts.
4. **First run** (§7, image 05): all 3 steps, folder bookmarks, time estimates from a fast file count, and the shortcut step with conflict detection. The model-download toggle only records the choice for now.
5. **Settings → Network** (PRODUCT_DECISIONS §6): a live NetworkGate log and the persisted network-off switch.
- Gate:
  - **Command Bar:** opens in under 150 ms when warm, and lexical results appear in under 50 ms on a 50k-file test index (measured in a perf test with generated fixtures in a temp folder).
  - **Screenshots:** every screen in light and dark, attached to the PR next to the matching design image.
  - **Accessibility:** a VoiceOver smoke check, with notes in the PR.

## When done
Open the PR `milestone-2-dowse → milestone-1-foundation` with:
- a checklist of every bug (fixed + test name);
- screenshots, light and dark, beside the design images;
- perf numbers;
- anything you could not do and why;
- any place you departed from DESIGN.md and why.

Stop after opening the PR.
