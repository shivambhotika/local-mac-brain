# Dowse — Product decisions (Dec 2026)

These settle the open questions from the Milestone 1 review. Where this file and `PRD.md` / `SPEC.md` disagree, this file wins. Fold its content into those files when convenient.

## 1. Name and identity
- The product is **Dowse**. Rename everything user-facing, the bundle, the targets where it is cheap, and the README.
- Bundle ID: `com.dowsemac.Dowse` (placeholder until the domain is bought; it is easy to change before the first public release).
- The repo folder can stay `local-mac-brain` for now.
- A trademark check is still to do (owner: Shivam) before public launch.

## 2. Positioning
**One line:** Dowse finds anything on your Mac and tidies it up, with every change previewed and undoable. Free, open source, and nothing leaves your Mac.

Why not just Spotlight? Since macOS 26, Spotlight has files, actions and a clipboard, and on macOS 27 it can send a question to an Apple Intelligence model. We do not compete on basic file search. Our wedge:
1. **Answers with sources:** every claim in an Ask answer links to the file and passage it came from. No source, no answer.
2. **Chores you can trust:** a dry run before every change, Trash only, and full undo with conflict handling.
3. **Cleanup:** duplicates, stale installers and old screenshots, with the text kept searchable.
4. **Agents:** a local MCP server, so Claude, Cursor and others can search your files.
5. **Phone:** search your Mac from your phone on the same network, through a web app the Mac serves.

**Closest competitor:** Trove (NYRAI LLC). It is a local search + organize + undo app on ⌥Space, with a paid license for organizing. Dowse differs by being free, open source, citation-backed, MCP-enabled and phone-accessible. Never copy its UI or copy text.

## 3. Hotkey
- Default ⌥Space, configurable in Settings.
- On first run and on every change, check for a conflict by trying to register the shortcut. If that fails, say which shortcut failed and offer ⌃⌥Space or "Record a shortcut".

## 4. Distribution and updates
- **Not** the Mac App Store: broad, non-sandboxed file access rules it out.
- Signed with Developer ID and notarized. Use a DMG from GitHub Releases. Sparkle 2 for updates, with an EdDSA-signed appcast on GitHub Pages.
- Update checks are off until the user turns them on (NetworkGate `updateCheck`). Also a Homebrew cask.
- The Apple Developer account ($99/yr) is the only cost, paid by the maintainer. Until it exists, ship ad-hoc-signed builds for testers only, with clear Gatekeeper instructions.
- Milestone 3 moves the app to an XcodeGen project (review bug 12) so it builds a real `.app` with an Info.plist, entitlements, icon and an XPC service.

## 5. Permissions
- Ask for folder access per folder (security-scoped bookmarks). Full Disk Access is optional and is explained only if the user adds a protected location.
- Never ask for Accessibility, Screen Recording or Contacts.

## 6. Trust you can see
- **Settings → Network:** a live log of every request NetworkGate allowed or denied, with time, purpose, host and bytes. Empty on a fresh install unless the user started something.
- A "Network off" switch that persists across launches (review bug 13).
- Open source under the MIT license. README states exactly which hosts can ever be contacted and why: model download, update check, web capture and the paired phone.

## 7. MCP (agents)
- **Read-only by default:** `search`, `ask`, `get_file_text`, `list_recent`.
- **Write tools** (`move`, `trash`, `run_chore`) are off by default. When on, they only *propose*: Dowse shows its own dry-run sheet and the user confirms in Dowse. An agent can never confirm.
- File contents returned to agents are marked as untrusted data, never as instructions.
- Per-client allow list. A log of every MCP call appears in History.

## 8. Phone web app
- Off by default. Pairing uses a 6-digit code shown on the Mac plus a QR code. The QR carries the URL and the pinned certificate fingerprint for local HTTPS with a self-signed cert.
- Paired sessions expire after 30 days, and devices can be revoked in Settings.
- **Read-only in v1:** search, preview, ask. Any action started on the phone needs confirmation on the Mac.

## 9. Indexing behaviour
- Pause when on battery below 20%, under thermal pressure (`ProcessInfo.thermalState >= .serious`), or in Low Power Mode. Resume automatically.
- Show progress in the Main Window sidebar footer and on the Command Bar status line.

## 10. Light and dark
Both are required, following the system. See `DESIGN.md` §2 for the tokens.

## 11. Sustainability
Free forever, with no paid tier and no telemetry. Funded by GitHub Sponsors and, optionally, Open Collective. Crash reports are opt-in: the user sends them manually by email or GitHub issue, with a pre-filled body they can read first.
