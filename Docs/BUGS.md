# Milestone 1 review — bug list

This review was done by reading the code on branch `milestone-1-foundation`. I could not run the build or the tests from where I was, so check each item by writing its test first.

Ranked by severity. Items 1–5 are critical: they can lose or corrupt user data.

| # | Where | Problem | Fix |
|---|---|---|---|
| 1 | `ActionLedger.undo(batchID:)` | Undo can't resume after it stops partway. Entries already undone are tried again and fail, and the batch stays stuck. | Give each entry its own undo state (`pending / undone / skipped / failed`). Skip entries already undone, so undo is idempotent and resumable. Record a resumable batch status. |
| 2 | `performContentChange` + undo | Undoing a content chore copies the snapshot over the file, wiping edits made after the chore. | Before restoring, compare the current file (size + mtime + SHA-256) with the post-chore state recorded in the ledger. If it differs, it's a conflict: let the user choose in the undo sheet (DESIGN.md §6). Never overwrite silently. |
| 3 | `undo` moves | Undo fails (or would overwrite) when a different file now sits at the original path. | Check the destination first. On a clash, use "Keep both" (`name 2.ext`), offered in the undo sheet. |
| 4 | `FileIdentityStore.findByBookmark` | Resolves every stored bookmark for every registration: O(n²) and very slow at 10k+ files. | Look up candidates by inode + volume UUID first. Resolve bookmarks only for those candidates, or lazily on a miss. Cache resolved bookmarks per session. |
| 5 | `FileIdentityStore.findByInode` | Doesn't filter deleted/missing records, so a reused inode attaches a new file to an old record. | Filter `deleted_at IS NULL`. Also confirm with size + creation date (or a hash on ambiguity) before reusing a record. |
| 6 | `performContentChange` + `recoverIncompleteOperations` | Content chores edit in place. After a crash mid-write, recovery marks the operation completed. | Write to a temp file in the same directory, `fsync`, then atomically replace (`replaceItemAt`). Recovery must check the actual file state against the intent entry and mark the op failed and restorable, not completed. |
| 7 | Snapshot location | Snapshots of files on external drives are cloned into one `snapshotRoot` on the internal disk. That's a full copy, not a clone, and it fills the internal disk. | Keep snapshots on the same volume as the file (`.dowse-snapshots` at the volume root, or the volume's temporary items directory) so `clonefile` works. Fall back to an explicit copy with a size warning. |
| 8 | `undo` ordering | Reverse order relies on `rowid`, which isn't guaranteed to be insertion order. | Add an explicit `seq INTEGER` per batch and order by `seq DESC`. |
| 9 | NetworkGate audit | The audit treats local file URL reads as network access and blocks them. | Only gate `http(s)`/`ws(s)` schemes and sockets. `file://` is never network. |
| 10 | Schema | No `needs_reindex` flag, so files changed while Dowse wasn't running aren't picked up reliably. | Add `files.needs_reindex INTEGER NOT NULL DEFAULT 0`. Set it from FSEvents history replay (`sinceWhen` = last event id) and on mtime mismatch at startup. |
| 11 | `findTrashedItem` | Only searches `~/.Trash`. Files trashed on external volumes go to `/Volumes/X/.Trashes/<uid>`. | Store the actual trashed URL returned by `FileManager.trashItem(at:resultingItemURL:)` in the ledger, and use that for undo. Searching becomes a fallback only. |
| 12 | Packaging | An SPM executable target can't ship as a proper `.app` (Info.plist, entitlements, icon, XPC service, Sparkle). | XcodeGen `project.yml` in Milestone 3. Keep SPM for Engine/Models/Actions as libraries. |
| 13 | NetworkGate | The global network on/off switch isn't persisted. | Store it in the database `settings` table (or UserDefaults) and read it at gate init. |
| 14 | Ledger performance | One transaction per ledger entry, which is slow for big batches. | Write intent entries for a batch in one transaction. Write completions in chunks of about 200. |

## Tests to add (Swift Testing, temp folders only)
- Undo resumes after being stopped at entry k (1).
- Undo of a content chore after a later edit produces a conflict, never an overwrite (2).
- Undo with the original path occupied gives "keep both" (3).
- Registering 10k files stays under 2 s on M1 (4, performance test).
- An inode reused after deletion gets a new record (5).
- A crash simulated between write and replace is recovered as failed and restorable (6).
- A snapshot of a file on a mounted disk image is created on the same volume (7). Use `hdiutil` to make a temp DMG and skip if unavailable.
- Undo order follows `seq` even when rowids are out of order (8).
- A `file://` read is allowed with the network off (9).
- A file changed while the app was "closed" is flagged `needs_reindex` (10).
- Trash + undo on a mounted disk image restores the file from `.Trashes` (11).
- The network off switch survives a restart (13).
- A batch of 1,000 moves writes in ≤ 10 transactions (14).
