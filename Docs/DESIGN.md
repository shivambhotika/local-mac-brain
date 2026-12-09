# Dowse — Design spec

Dowse is the product name (it was "Local Mac Brain"). The pictures in `Docs/design/` are the source of truth for layout. This file gives the exact values to build them in SwiftUI/AppKit.

**Principle:** it should feel like part of macOS, at the polish level of Raycast. Native materials, the system font, keyboard first, monochrome, and one accent colour used sparingly.

## 1. Screens (see `Docs/design/`)

| File | Screen | Notes |
|---|---|---|
| 00-brand.png | Name, icon, colour, type | Reference only |
| 01-command-bar-search.png | Command Bar, search + ⌘K action panel | Main surface |
| 02-command-bar-ask.png | Command Bar, `?` ask mode with sources | Answer on the left, sources on the right |
| 03-main-window-cleanup.png | Main Window, Cleanup view | Sidebar + content + bottom action bar |
| 04-undo-sheet.png | Undo sheet (attached to the window) | Fixes the undo-conflict bugs in the UI |
| 05-first-run.png | First run, step 2 of 3 (folders) | Centred window |

The pictures are dark mode. **Light mode is required too.** Use the light tokens below with the same layouts.

## 2. Tokens

Use semantic SwiftUI colours where they exist (`.primary`, `.secondary`, `.tertiary`, system materials). Use the custom values only where they are listed.

| Token | Dark | Light | Use |
|---|---|---|---|
| canvas | #0B0B0D | #F5F5F7 | Window background behind content |
| panel | `.regularMaterial` (≈ rgba 24,24,27,.82) | `.regularMaterial` (≈ rgba 255,255,255,.80) | Command Bar, sheets, popovers |
| row-selected | white 7% | black 6% | Selected list row |
| hairline | white 7–9% | black 8% | Dividers, panel border |
| text | #F2F2F3 (.primary) | #1D1D1F (.primary) | |
| secondary | #9A9AA2 (.secondary) | #6E6E73 (.secondary) | |
| tertiary | #6E6E76 (.tertiary) | #8E8E93 (.tertiary) | Section labels, hints |
| accent "ore" | #F5B84A | #9A5B0B (text) / #F5B84A (fills) | Only: highlighted match text, the caret, Cleanup total, primary destructive-but-undoable button, the logo |
| status | systemGreen / systemOrange / systemRed | same | Never use the accent for status |

Rules:
- One accent moment per screen. Everything else is grey.
- Primary (non-destructive) button: a white fill with black text in dark mode; black fill with white text in light mode.
- A primary button for an undoable Trash or move uses the ore fill with #1A1408 text.
- Check contrast at 4.5:1 for body text in both modes (light-mode accent text must be #9A5B0B, not #F5B84A).

## 3. Type

- App UI: system font (SF Pro). Body 13–14 pt, Command Bar query 19 pt, section labels 11 pt semibold, screen titles 15 pt semibold (window) and 24 pt bold (first run).
- Monospaced (SF Mono): only file paths, sizes, numbers in tables and keycaps.
- Highlight matched text in results with the accent colour, not a background box.

## 4. Command Bar (⌥Space by default, configurable)

- Floating `NSPanel` (non-activating, `.hudWindow`-style), width 760, height grows to max 500. Corner radius 16. Material background, 1 px hairline border, large soft shadow. Centred horizontally, ~20% from the top of the active screen.
- **Header (60 pt):** search glyph, query field (19 pt), filter tokens on the right (`Kind: PDF`, `Last 60 days`). Tokens are created by typing (`kind:pdf`) or by Tab-completion.
- **Results:** grouped with 11 pt section labels: Best match, Files, Screenshots, Do. Rows are 44 pt high with a 26 pt file-kind icon (rounded square, tinted by kind), title, a snippet in secondary text with the match in accent, and the location on the right. Max ~8 rows visible; scroll beyond.
- **Footer bar (40 pt):** small app glyph + status ("48,210 files · 0.09 s · offline"), then on the right the primary action and its key (`Open ↵`) and `Actions ⌘K`. This bar is also where toasts appear ("Moved 3 files. Undo ⌘Z").
- **⌘K action panel:** popover anchored bottom-right, width 300. Rows are 36 pt with the shortcut keycaps right-aligned. Order: Open, Show in Finder, Quick Look, Copy path, Ask about this file, divider, Move to…, Move to Trash (system red text). Fuzzy-filter by typing.
- **Modes:** an empty query starting with `?` switches to Ask. One starting with `>` switches to Do. The mode shows as a small chip at the start of the field (Ask = ore-tinted chip).
- **Ask view:** the answer sits on the left, with a big one-line answer (26 pt semibold) then 15 pt prose with numbered citation keycaps. Sources are listed in a 270 pt right column; ↵ opens the selected source. Follow-up actions are offered as buttons (each one opens a dry-run preview). Footer: "No source, no answer". If retrieval finds nothing relevant, say so and show the closest 3 files instead.
- **Do view:** shows a dry-run preview (the files that will change and the resulting names/locations). ↵ runs it, Esc cancels. Every run is undoable.
- **Keyboard:** ↑↓ select, ↵ default action, ⌘↵ reveal, Space Quick Look, ⌘K actions, Tab accept a token, Esc back/close. Everything must be reachable without a mouse.

## 5. Main Window

- `NavigationSplitView`. Sidebar 220 pt with a vibrant sidebar material.
- **Sidebar items:** Inbox (count), Library, Cleanup (reclaimable size in accent), Rules, History. Then a "Watching" section listing the folders, with unplugged drives shown dimmed ("Backup SSD · unplugged"). The footer shows a green dot, "Offline", and the searchable file count.
- **Content header (52 pt):** title, a one-line explainer in secondary text, and a secondary button on the right.
- **Cleanup:** three summary tiles (duplicates, installers, old screenshots; the selected tile has an accent border). Below them is a table of the selected category with checkbox, item, which copy is kept, copies and size (mono). A green "Yesterday: moved 23 receipts to Finance. Undo" strip comes next, then the bottom action bar with "13 of 14 selected · keeps one copy of each · goes to Trash, undoable for 30 days" and the accent button "Move 1.46 GB to Trash".
- Nothing is changed by opening a view. Every change goes through preview → confirm → undoable.

## 6. Undo sheet

- A native sheet attached to the window, width 560.
- Title: `Undo "<batch name>"?`, followed by a one-line summary ("20 files go straight back. 3 changed since, so choose for each.").
- A grouped list with one status dot per row:
  - green: ready (collapsed into one row with a count);
  - orange: conflict, with a per-row pop-up. Name taken → Keep both (default) / Replace / Leave it. Edited since → Move it back, keep edits (default) / Leave it;
  - red: can't undo now, with the reason (volume unplugged, file gone).
- The footer note says: "If this stops halfway, History shows exactly where, and you can resume."
- Buttons: Cancel, and a primary "Undo N files" where N excludes the skipped files.
- Never overwrite a file silently. Content chores never restore an older version over later edits without a "Replace" choice.

## 7. First run (3 steps)

1. Welcome + privacy promise (one screen, one button).
2. **Folders:** checklist with file counts and time estimates. Defaults are Downloads, Desktop/Screenshots and Documents, plus "Add a folder or drive…". A toggle sets "Search by meaning, not just words", with its 865 MB one-time download. The Start button begins indexing, and the user can search during indexing.
3. **Shortcut:** shows ⌥Space, detects a conflict (Raycast, Spotlight, another app) and offers to change it. Then: "Try it now".

## 8. Brand

- **Name:** Dowse ("to search for what's hidden"). The wordmark is the system font, bold, letter-spacing −1.4 at 40 pt.
- **App icon:** a macOS squircle in dark graphite (#3C3C43 → #101012 vertical gradient) with faint facet lines. One gold curved line (gradient #E8892A → #F5B84A → #FFE2A6) rises left to right and ends in a bright dot (#FFE9BC), meaning "the line to the find". The SVG is in `Docs/design/icon.svg`. Make the 1024 px master from it and generate the `.icns` sizes.
- **Menu bar glyph:** the gold line and dot only, monochrome template image (18 pt).
- **Voice:** short and literal. "Moved 23 files to Finance. Undo?" Never cute, no "Oops", no exclamation marks. Say what happened and how to reverse it.

## 9. Motion

- Command Bar appears with a 120 ms fade plus a 0.98→1 scale, and disappears in 80 ms. No bounce.
- List selection does not animate. Results update in place without layout jumps: reserve row heights.
- Respect Reduce Motion and Reduce Transparency (fall back to a solid panel colour).

## 10. Accessibility

- Every control has a VoiceOver label. Results announce "title, kind, location, match".
- Full keyboard access. Focus ring visible on all interactive elements.
- Dynamic system text size is respected in the Main Window. The Command Bar may cap at the large size.
