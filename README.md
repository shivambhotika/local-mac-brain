# Dowse

A free, open-source, local-first macOS app built for **Apple Silicon** that finds anything on your Mac, answers questions with verified citations, keeps folders tidy, and runs file chores safely — all on-device with zero cloud and zero telemetry.

## Native UI for Mac, iOS, and Android

See the [design guide](Docs/DESIGN.md) for screen layouts, interaction states, accessibility, build instructions, and verification, and [AGENTS.md](AGENTS.md) for the complete up-to-date engineering & API context. The mobile apps live in [Companion](Companion/README.md) and connect live to `dowse-server` (`v1.3.0`) over Wi-Fi or Tailscale (with an offline Face ID **Vault** on iOS).

## What's built (v1.0 — Apple Silicon Mac app)

- **Native Apple Silicon AI & Media**
  - **Tier 0 (`FoundationModels` on macOS 26+):** On-device Apple Intelligence for grounded `?` Ask and `>` Do natural-language chore parsing, with automatic fallback to grounded extractive cited answers (`AskEngine`) when unavailable or on macOS 15.
  - **Tier 1 (`NaturalLanguage`):** Zero-download on-device `NLEmbedding` sentence vectors projected and L2-normalized to 512-dim `INT8` in `sqlite-vec` (`vec0`).
  - **Hardware-accelerated HEIC (`ImageIO`):** Native `CGImageDestination` encoding for `.heic`, `.jpeg`, and `.png`.
  - **On-device OCR & Speech:** PDFKit (per-page extraction), Vision OCR (screenshots and images), and Apple Speech framework.
- **Command Bar (`⌥Space` / `⌃⌥Space`)**
  - Live hybrid search (`FTS5` + `vec0` with RRF fusion), filter chips (`kind:`, `in:`, `last week`, `today`, `yesterday`), gold match highlights, and file-type SF Symbols.
  - **Split Preview (`Space`):** Native `PDFView` (jumps directly to the matched page) and `QLPreviewView` for images, docs, code, and media.
  - **`?` Ask mode:** Every sentence carries verified `[n]` citation pills pointing to retrieved chunks; honest abstention when confidence is low.
  - **`>` Do mode:** Deterministic dry-run preview table (`move`, `rename`, `merge PDFs`, `convert images`, `compress images`, `zip`), executed through `ActionLedger` with `⌘Z` undo.
- **Main Window (all 5 views)**
  - **Inbox:** Drag-and-drop or pick files/folders to watch and index immediately.
  - **Library:** Searchable browser with `All / Screenshots / PDFs / Images / Code / Docs` filters, native preview pane, and Copy Extracted Text.
  - **Cleanup:** Real `CleanupAnalyzer` for exact duplicates (SHA-256), redundant installers in `/Applications`, and screenshots older than 90 days — Trash only, undoable.
  - **Rules:** Create deterministic local move rules with dry-run previews and undo.
  - **History:** Complete `ActionLedger` batch history with conflict-aware undo sheet.
- **Tabbed Native Settings**
  - **Folders:** Manage watched folders with persistent security-scoped bookmarks (`FolderBookmarkStore`) and live indexing progress.
  - **AI & Models:** Live status of Apple Foundation Models (Tier 0), `NLEmbedding` (Tier 1), and optional `EmbeddingGemma` manifest.
  - **Shortcuts:** Switch between `⌥Space` and `⌃⌥Space` with live Carbon conflict detection.
  - **Network:** Default-deny `NetworkGate` kill switch (persisted) and live audit log.
- **Local Read-Only MCP Server (`dowse-mcp`)**
  - Stdio JSON-RPC 2.0 MCP server strictly scoped to Dowse's local SQLite index with zero network access and untrusted-data framing.
  - Tools: `search`, `ask`, `get_file_text`, `list_recent`.

## Build, test, and run

> **Tip:** Keep the repo outside iCloud-synced `Desktop`/`Documents` (e.g., `~/Developer/local-mac-brain`) so SwiftPM and `git` aren't slowed down by iCloud Drive locks.

```sh
# Build & test (recommended: local scratch path outside iCloud)
swift test --scratch-path ~/.cache/dowse-build

# Build optimized Release arm64 binaries (App + dowse-mcp)
swift build -c release --scratch-path ~/.cache/dowse-build

# Run the packaged app
open ~/Developer/Dowse-Release/Dowse.app
```

### Connecting `dowse-mcp` to Claude Code / Cursor / Codex

```json
{
  "command": "/Users/shivambhotika/Developer/Dowse-Release/Dowse.app/Contents/MacOS/dowse-mcp"
}
```

## Verification snapshot

See the [native UI verification record](Docs/DESIGN.md#6-verification-and-open-checks) for the targeted run and outstanding audits. The figures below come from the earlier Mac v1.0 baseline.

- **120 / 120** Swift Testing tests pass on Apple M4 (`arm64`, macOS 26.5.2, Swift 6.3.3).
- **Hybrid search latency gate (isolated):** `p50 = 33.98 ms`, `p95 = 36.30 ms` (budgets: `< 35 ms` / `< 100 ms`).
- **Eval gates:** Search top-5 `93.5%` (salted `100%`), PDF pages `27/27`, Ask citations `100%` (`0` uncited violations), Ask abstention `100%`, Do correct plans `93.3%` (`0` out-of-scope).
- **Static audits:** Zero direct networking APIs outside `NetworkGate.swift`; zero banned file mutations outside `ActionLedger`.

## What this app can ever contact

Dowse is local-first and default-deny: all networking goes through `NetworkGate`, the kill switch persists across launches, and `file://` reads are never gated. The only remote hosts Dowse can ever contact (only on explicit user action, all logged in Settings → Network):

- **huggingface.co** — optional one-time download of semantic search model weights.
- **github.com** — optional update checks.

No analytics, no telemetry, no account, no cloud AI.

## License

MIT — see [LICENSE](LICENSE). Vendored dependencies keep their own licenses in `Vendor/grdb-vector/`.
