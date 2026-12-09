# VoiceOver and accessibility notes (Milestone 2)

Every interactive control has a VoiceOver label; this file records the intent per screen
(DESIGN.md §10) so future changes can be checked against it.

## Command Bar
- Query field: "Search query". Mode chips announce "Ask mode" / "Do mode".
- Results rows are combined accessibility elements announcing "title, kind, location, match".
- Section labels (Best match / Files / Do) are plain text, read as the group boundaries.
- Footer buttons: "Open selection", "Open actions panel". Keycaps are decorative text.
- Full keyboard control: up/down selection, Return default action, Command-Return reveal,
  Space Quick Look, Command-K actions, Escape back/close.

## Main Window
- Sidebar footer is a single combined element: "Offline, N files searchable".
- Unplugged drives read the folder name plus "unplugged".
- Cleanup tiles are buttons with the selected trait; each announces "title, detail".
- Row checkboxes: "Select <filename>". Size/count columns are monospaced text.

## Undo sheet
- Status dots carry labels ("Ready", "Conflict", "Can't undo") — colour is never the
  only signal.
- Each conflict row's picker is "Resolution for <filename>" with the per-state choices.
- The primary button announces "Undo N files" with N excluding skipped rows.

## First run
- Wordmark is plain text. Folder checkboxes: "Include <folder>".
- The shortcut display reads "Shortcut ⌥Space"; conflicts are one combined element.

## Settings → Network
- The kill switch reads "Network off switch" and persists across launches.
- Log rows combine into "allowed/denied <purpose> request to <host> at <time>, <bytes>";
  the status icon alone never carries the outcome.

## Motion and transparency
- Reduce Motion: the Command Bar appears/disappears instantly, no fade or scale.
- Reduce Transparency: panels fall back to the solid panel colour instead of materials.
- Dynamic type is respected in the Main Window; the Command Bar caps at large sizes.
