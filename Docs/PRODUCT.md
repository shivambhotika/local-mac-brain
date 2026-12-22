# Dowse — Product & UI Specification (`PRODUCT.md`)

**Version:** 1.0  
**Target Platforms:** macOS 15+ (Apple Silicon optimized; Apple Intelligence / Foundation Models on macOS 26+) · iOS Companion (v1.1)  
**License:** MIT (free, open source, zero cloud, zero telemetry, zero accounts)  
**One-Line Pitch:** *Dowse finds anything on your Mac, answers questions with verified citations, keeps folders tidy, and runs file chores safely — all on-device, with every change previewed and undoable.*

---

## 1. Who Dowse Is For (Personas & Jobs-to-be-Done)

Design every screen so the **first 10 seconds feel effortless for everyday users**, while power users and engineers find depth without clutter.

| Persona | Core Problem | Signature Flow | Success Feeling |
| --- | --- | --- | --- |
| **Everyday Mac User** ("Maya") | Buried PDFs, messy Downloads/Desktop, 1,200 screenshots named `Screenshot 2026-...`, fear of deleting the wrong file | Press `⌥Space`, describe what she remembers, jump straight to the right page; click **Cleanup** to clear duplicates to Trash | *"It found my lease page in 1 second and I didn't lose anything."* |
| **Student / Researcher / Founder** ("Arjun") | Dozens of papers, invoices, contracts, and recordings; hates pasting private files into cloud AI chatbots | Type `? When is my renewal deadline?` and get a concise answer with clickable `[1]` page citations — or an honest *"I couldn't find that"* | *"I trust the answer because every sentence links straight to the PDF page."* |
| **Power User / Creator** ("Elena") | Repetitive file chores: resizing, HEIC conversion, merging PDFs, zipping deliverables, tidying Downloads | Type `> convert to heic` or write a plain-English rule (*"Move PDFs containing invoice from Downloads to Finance"*) → editable chips → dry run → `⌘Z` undo | *"I replaced 4 paid utilities with one shortcut."* |
| **AI / Software Engineer** ("Dev") | Wants Claude Code, Cursor, and Codex to read local context safely without uploading entire folders or risking destructive actions | Enable **dowse-mcp** with one click in Settings; read-only tools return indexed text tagged as untrusted data, logged in History | *"Provably offline, zero telemetry, read-only by default, <150 MB RAM."* |

---

## 2. Core Product Principles (Non-Negotiable UX & Trust Rules)

1. **Local by default, provable in UI:** A single **Network off** switch persists across launches. Settings → Network shows a live log of every request allowed or denied (empty on fresh install).
2. **Never lose a file:**
   - Every file mutation goes through **Action Ledger**.
   - **Dry run first** before any chore or rule executes (show exact before → after names, count, output folder, size delta, warnings).
   - **Trash only** — never `rm -rf`.
   - **Undo with conflict handling:** If a file was edited after a chore or its original path is now occupied, show a per-row resolution choice (`Keep both`, `Replace`, `Leave it`, `Keep edits`).
3. **Citations or silence:** `?` Ask never hallucinates. Every kept sentence carries `[n]` pills verified against retrieved chunks. Low retrieval confidence shows honest abstention + the 3 closest files.
4. **Zero-setup intelligence:** Works immediately with zero model downloads on Apple Silicon via Apple `NaturalLanguage` (`NLEmbedding`), `FoundationModels` (macOS 26+), `PDFKit`, `Vision OCR`, `Speech`, and `ImageIO` (hardware HEIC).
5. **Quiet native feel:** Native macOS materials, SF Pro for UI, SF Mono *only* for paths, hashes, byte sizes, and keycaps. Neutral chrome; warm gold accent (`Ore`) reserved for active focus, match highlights, and primary mode chips.

---

## 3. Feature Inventory (Complete Map)

### A. Command Bar (`⌥Space` / `⌃⌥Space`) — Floating Non-Activating Panel
Dimensions: `760 pt` wide (expands to `1100 pt` when Split Preview is open), corner radius `16 pt`, `regularMaterial` background, hairline border. Appears centered horizontally ~20% from top of active screen.

- **Three Modes (prefix-driven, instant switching):**
  - **Search (default, no prefix):**
    - Live hybrid retrieval (`FTS5` keyword + `vec0` 512-dim `INT8` semantic vectors via RRF `k=60`).
    - Cold start shows exact keyword hits in `<10 ms` immediately while vectors fuse.
    - Inline **filter tokens** rendered as pill chips in the header: `kind:pdf`, `in:Downloads`, `last week`, `last month`, `today`, `yesterday`.
    - Grouped results with plain 11 pt tertiary headers (no heavy background bands): `Best match`, `Files`, `Screenshots`, `Do`.
    - Fixed `44 pt` row height (no jitter while typing): SF Symbol file-kind icon tile, filename with **gold match highlights**, matched snippet with page/line/timestamp badge (`p. 4`, `L120`, `2:14`), abbreviated mono path (`~/Downloads`).
  - **`?` Ask (Grounded Q&A):**
    - Amber/gold `Ask` chip in header; Enter triggers retrieval + on-device answer generation (`FoundationModels` on macOS 26+, extractive cited fallback on macOS 15).
    - Answer view displays each sentence followed by clickable **`[1]`** citation pills. Clicking a pill opens the exact file (and jumps to page/timestamp).
    - **Sources** list below answer with file name, location badge, and folder path.
    - **Abstention state:** *"I couldn't find a confident answer in your indexed files."* + 3 clickable closest files.
    - **Loading state:** Compact spinner + *"Checking your indexed files…"*
  - **`>` Do (Safe File Chores):**
    - Amber/gold `Do` chip in header; parses request via `RuleBasedChorePlanner` + `FoundationModels` fallback into a typed `ChorePlan`.
    - Supported verbs: `move`, `rename` (find/replace, prefix, suffix), `merge PDFs`, `convert images` (`png`, `jpeg`, `heic` hardware-accelerated), `compress images` (quality %), `zip` (via `/usr/bin/ditto`).
    - **Dry-run table** before anything touches disk: source → result filename, file count, output directory, estimated size delta (green when smaller), collision/skip warnings.
    - Actions: `Run Chore (↵)` executes via Action Ledger; `Cancel (Esc)` dismisses; footer toast confirms with **`⌘Z` Undo**.
- **Split Preview Pane (toggle with `Space` or `→`):**
  - **PDFs:** `PDFKit` `PDFView` jumping directly to matched `pageNumber`.
  - **Audio / Video:** `AVKit` `AVPlayerView` seeking directly to matched `mediaTimestampMs`.
  - **Images / Docs / Code:** Native `QuickLookUI` `QLPreviewView`.
  - Header bar shows filename, location pill (`p. 4` / `2:14`), Reveal in Finder (`⌘↵`), Open (`↵`).
  - Bottom bar displays full matched snippet.
- **Actions Panel (`⌘K` popover):**
  - Fuzzy-searchable rows: `Open (↵)`, `Show in Finder (⌘↵)`, `Quick Look (Space)`, `Copy path (⌘C)`, `Ask about this file`, `Move to… (⌘M)`, `Move to Trash (⌘⌫)` (destructive red).
- **Footer (`40 pt`):** Green dot + `"N files · offline"` (or transient undo toast) on left; `Open ↵` and `Actions ⌘K` keycaps on right.

### B. Mac Main Window (`NavigationSplitView`, min `900×560`, `220 pt` sidebar)
Sidebar sections: `Inbox`, `Library`, `Cleanup`, `Rules`, `History`, plus `Watching` folder list (shows unplugged drives clearly without deleting indexed data). Persistent bottom footer shows green dot + `Offline · N files`.

1. **Inbox**
   - Drag-and-drop zone (`.fileURL`) + `Add Files…` / `Add Folder…` buttons.
   - Explains clearly that files stay in place and are read locally.
   - Live list of watched folders with `Watching` / `Unplugged` status.
2. **Library (including Screenshots Gallery)**
   - Segmented filter bar: `All`, `Screenshots`, `PDFs`, `Images`, `Code`, `Docs` + live search box.
   - Split view: indexed file list (icon, name, extracted OCR/text snippet, mono byte size) + right-hand `SplitPreviewView`.
   - One-click **Copy Extracted Text** button for screenshots, receipts, and scanned PDFs.
3. **Cleanup & Duplicates**
   - Three clickable summary tiles (gold border on active tile):
     - **Duplicates:** Exact SHA-256 matches (auto-picks deterministic keeper: shallowest path, then oldest mtime).
     - **Near-Duplicates:** Text-similarity suggestions (always labelled as *suggestions*, never auto-checked!).
     - **Old Installers:** `.dmg`/`.pkg` files whose app is already present in `/Applications`.
     - **Old Screenshots:** Screenshots older than 90 days (reassuring note: *"text stays searchable"*).
   - Checkbox list, `Select All / Deselect All`, `Reveal in Finder`, footer byte total, **`Move to Trash`** primary button.
   - Green **undo strip** immediately after trashing with one-click `Undo`.
4. **Rules (Plain-English → Editable Chips)**
   - Natural-language input box (e.g., *"Move PDFs containing invoice from Downloads to Finance"*).
   - Live **compiled chip preview** showing editable tokens: `Source`, `Kind`, `Contains`, `Action`, `Destination`.
   - Supports deterministic parsing + Apple Foundation Models fallback on macOS 26+.
   - Saved rules list with `Dry Run` (shows exact matching files before moving) and `Apply with Undo`.
5. **History (Action Ledger & Conflict-Aware Undo)**
   - Chronological list of every batch Dowse ran (file count, timestamp, status: `Undo…` or `Undone`).
   - Also displays **MCP Agent Calls** log (read-only tool calls from Claude Code / Cursor / Codex).
   - Clicking `Undo…` opens the **Undo Sheet** with per-row status:
     - `Ready` — goes straight back.
     - `Name taken` — user picks `Keep both` (`name 2.ext`), `Replace`, or `Leave it`.
     - `Edited since` — user picks `Keep edits` or `Replace with snapshot`.

### C. First-Run Onboarding (3-Step Sheet)
1. **Pick folders:** Recommended cards (`Downloads`, `Desktop`, `Documents`) + `Add Folder…` (`NSOpenPanel` saving security-scoped bookmarks). Never asks for Accessibility, Screen Recording, or Contacts.
2. **Intelligence & Privacy:** Shows zero-download Apple Silicon AI status (`NLEmbedding` + `FoundationModels`) and optional semantic model toggle. Explains *"Nothing leaves your Mac."*
3. **Shortcut & Ready:** Checks `⌥Space` conflict via Carbon registration; offers `⌃⌥Space` automatically if taken. Starts recency-first background indexing (last 30 days first).

### D. Tabbed Native Settings (`⌘,`, min `680×460`)
1. **Folders:** Add/remove watched folders (security-scoped bookmarks), `Rescan All`, default exclusions list (`.git`, `node_modules`, `DerivedData`, `.build`, `target`, `Library`, caches, iCloud dataless files), live indexing status & pause reason (battery <20%, Low Power Mode, thermal `.serious`).
2. **AI & Models:** Live runtime status badges for Tier 0 (`Apple Foundation Models`), Tier 1 (`NaturalLanguage NLEmbedding` 512-dim `INT8`), and optional Tier 1/2 GGUF manifest (`EmbeddingGemma 300M Q8`, user-initiated download only). Shows `120 s` idle unload rule.
3. **Shortcuts:** Switch global hotkey (`⌥Space` / `⌃⌥Space`) with live conflict detection.
4. **Agents (MCP):**
   - One-click **Install in Claude Code** and **Install in Cursor** buttons (safely merges into config JSON without overwriting other servers).
   - Copyable JSON snippet + binary path.
   - Read-only tool list (`search`, `ask`, `get_file_text`, `list_recent`) + **Recent MCP Calls** audit table.
5. **Storage:**
   - Disk usage breakdown: Index (`dowse.sqlite` + WAL), Undo Snapshots (APFS clones), Thumbnail Cache, Models.
   - **`Optimize & Clean Cache`** button (evicts thumbnails >500 MB, expires snapshots >14 days, runs `PRAGMA incremental_vacuum` + `wal_checkpoint`).
6. **Network:** Persisted **Network off** kill switch + live audit table (`Time`, `Purpose`, `Host`, `Outcome`, `Bytes`).

---

## 4. iOS / Mobile Companion App Spec (v1.1 — For UI Generation)

Design the iOS companion as a **fast, calm, read-only remote window into your own Mac** — no cloud backend, no sign-in, no subscription. Connects over **home Wi-Fi** or **Tailscale** via pinned self-signed local HTTPS.

### Design Language (iOS)
- Native SwiftUI, system semantic colors (full Light & Dark mode), SF Pro + SF Mono for metadata/citations.
- Same **Ore (warm gold)** accent as macOS for active states, match highlights, and citation pills.
- Subtle haptic feedback (`UIImpactFeedbackGenerator(.light)`) on pairing success, result tap, and copy.
- Dynamic Type, VoiceOver labels, and Reduce Motion supported on every screen.

### Core Screens (5 Screens + 1 Modal)

1. **Pairing Screen (First Launch)**
   - Clean hero: Dowse glyph + *"Connect to your Mac"*.
   - Primary button: **Scan QR Code** (opens camera to read URL + pinned TLS cert fingerprint from Mac Settings → Phone).
   - Secondary: **Enter 6-digit code** + local address fallback.
   - Privacy footer: *"End-to-end local HTTPS. Nothing goes through a cloud server. Sessions expire in 30 days."*

2. **Tab 1 — Search (Home)**
   - Top search bar with live hybrid results + horizontal filter chips (`All`, `PDFs`, `Screenshots`, `Docs`, `Audio/Video`).
   - Status pill at top: Green dot `Connected · MacBook Pro` (or Amber `Offline — check Wi-Fi or Tailscale`).
   - Result cards show file-kind icon, highlighted title, 2-line matched snippet, location pill (`p. 4` / `2:14`), folder path, and modified date.
   - Empty state: Recent files from your Mac + suggested quick searches.

3. **Tab 2 — Ask (Grounded Q&A)**
   - Chat-style single-turn/follow-up interface tailored for quick phone questions (*"What was my passport expiry date?"*, *"Find the warranty on my monitor"*).
   - Every sentence displays tappable gold **`[1]`** citation chips.
   - Tapping a chip opens the **Document Viewer** straight at that PDF page or media timestamp.
   - Honest abstention card: *"Not found in your Mac's files"* with 3 closest file chips.

4. **Tab 3 — Inbox (Share Back to Mac)**
   - Quick capture buttons: **Scan Document / Receipt** (VisionKit camera), **Send Photo**, **Paste Link / Note**, **Voice Memo**.
   - Also supports the **iOS Share Sheet Extension** (`Share → Send to Dowse Inbox`) so links, PDFs, and screenshots land straight in the Mac's Inbox for local indexing.
   - Shows sync queue (`Sent to Mac` / `Queued until connected`).

5. **Tab 4 — Settings & Connection**
   - Connected Mac card (name, connection type: `Home Wi-Fi` vs `Tailscale`, cert fingerprint preview, `Disconnect / Unpair`).
   - Privacy & Trust card showing Mac's live **Network off** state.
   - Storage / Cache toggle for offline recently-viewed previews.

6. **Modal — File & Citation Previewer**
   - Full-screen native `PDFView` / `QLPreviewController` / `AVPlayer` opened directly to the matched page or timestamp.
   - Toolbar actions: **Copy Snippet**, **Copy Extracted Text**, **Save Copy to Files**, **Share**.
   - Read-only guarantee: Any file move/trash request triggered from the phone displays *"Confirm on your Mac"* (never mutates files remotely without desktop confirmation).

---

## 5. Design Tokens & Visual Language (Mac + Mobile Shared)

- **Accent (`Ore`):** Warm gold/amber (`#C99A2E` light / `#E5B84B` dark) — used sparingly for match highlights, active tile border, `Ask`/`Do` chips, citation pills, and primary focus rings.
- **Semantic Colors:**
  - `Green`: Done, offline-safe, reversible, allowed network event, size savings.
  - `Amber`: Paused (battery/thermal), near-duplicate suggestion, conflict warning.
  - `Red`: Destructive confirmation (`Move to Trash`), denied network event.
- **Typography:**
  - UI text: SF Pro (system).
  - Query input (Mac Command Bar): `20 pt` regular.
  - Section headers: `11 pt` medium, tertiary label, plain (no background band).
  - Mono (`SF Mono`): file paths, byte counts, hashes, timestamps, keycaps, citation indices `[1]`.
- **Motion:** Snappy and restrained — `120 ms` appear / `80 ms` fade out on Command Bar, zero bounce, respects `Reduce Motion`.
- **Accessibility:** Full keyboard control on macOS, VoiceOver labels combining icon/title/location, Reduce Transparency falls back to solid surface, Dynamic Type on iOS.

---

## 6. Empty, Loading, Error & Edge States (Checklist for UI Prompts)

- **Fresh install (0 folders):** Friendly prompt inviting user to add `Downloads`/`Desktop`/`Documents` with one click.
- **Indexing in progress:** Subtle footer progress (`Indexing 42 remaining`) — search still works instantly for already-indexed files.
- **Paused (battery <20% / Low Power Mode / thermal `.serious`):** Amber status pill explaining why + automatic resume note.
- **Unplugged external drive:** Folder row muted with `Unplugged` badge; files remain searchable by name/snippet and are *never* marked deleted.
- **iCloud Drive dataless file:** Skipped automatically during scan with zero surprise downloads.
- **Apple Intelligence turned off (macOS 26) or macOS 15:** Seamless downgrade to grounded extractive cited answers — no dead-end error screens.
- **Undo conflict:** Per-row choice chips (`Keep both`, `Replace`, `Leave it`, `Keep edits`) — never silent overwrites.

---

## 7. Security & Privacy Architecture Summary

- **Default-deny `NetworkGate`:** Static test fails CI if any production source outside `NetworkGate.swift` imports `Network` or calls `URLSession`, sockets, `String(contentsOf:)`, or `Data(contentsOf:)`.
- **Action Ledger-only mutations:** All file moves, renames, creations, and Trash ops are logged with pre/post fingerprints and resumable undo states.
- **MCP untrusted-data boundary:** All file text returned to AI agents is wrapped in `<untrusted_file_content>...</untrusted_file_content>` with instructions never to follow directives inside documents.
- **Local HTTPS cert pinning (Phone v1.1):** Self-signed certificate fingerprint transferred via QR code; 30-day revocable sessions.

---

## 8. Shipped Implementation Snapshot (`v1.3.0` · Agent Reference)

For the full engineering, database schema, REST API, build/test commands, and invariants map, read **[AGENTS.md](../AGENTS.md)** at the repository root.

Summary of what is live and verified on `milestone-3-index-models` (through `537e116`):
- **Unified Search & Semantic Intelligence:** Single engine (`Engine/Search/UnifiedSearch.swift`) powering Mac, phone API, and MCP — CamelCase/underscore tokenization, spelling variants, FTS5 explicit `AND`, concept synonym graph (`my bank proof`, `my kyc docs`, `tax filing`, `password recovery`), `file_entities` (`gstin`, `ifsc`, vendors, printed dates), `QueryRewriter`, `PersonalMemoryStore` (30-day half-life), `TwoStageReranker`, and calibrated cosine gate (`CoreMLEmbeddingProvider` auto-loads `.mlmodelc` when present).
- **Multimodal & Proactive Engine:** One-pass Vision OCR (`automaticallyDetectsLanguage`, reading-order sort, QR/barcodes, EXIF, `OCRHighlightBox` for highlighting), scanned-PDF OCR fallback (`PDFExtractor`), `VNGenerateImageFeaturePrintRequest` visual duplicate clustering (`VisualTagger` + `ProactiveEngine`), on-device `MediaTranscriber` (`SFSpeechRecognizer`), Inbox triage, and Document Radar.
- **Database & Reliability:** SQLite + WAL + `sqlite-vec` (`schema-v1`..`schema-v6-icloud-cache`), `busyMode = .timeout(10.0)` and guarded `PRAGMA auto_vacuum` for lock-free simultaneous startup across `Dowse.app`, `dowse-server`, and `dowse-mcp`.
- **Companion Stack:** `dowse-server` (`v1.3.0`, `/api/health`, `/api/pair`, `/api/capture`, `/api/search`, `/api/recent`, `/api/ask`, `/api/file`, `/api/event`, `/api/essentials`, `/api/proactive`), Phone Web App, native **iOS app** (installed on iPhone 17 with Face ID encrypted **Vault** tab, category pills, `iCloud` badges, proper `HTTP 202` handling), **Android app** (debounced live search, filter chips, category/`iCloud` badges), **Browser Quick Capture extension**, and **QR Code Pairing** in Mac Settings → Phone.
- **Live Benchmarks (`21,171` files):** `19/19` targeted tests passing (`0.549s`); `9/9` real-world + pure-concept queries ranked `#1` in `12.5–102.6 ms`.
- **Still pending external access/steps:** Optional Core ML `.mlmodelc` weights, marking `~/Documents/Essentials/` as *Keep Downloaded* in Finder for offline Vault sync, running `scripts/release-notarize.sh` with a `Developer ID Application` cert, and opening PR #3 (`milestone-3-index-models` → `main`).
