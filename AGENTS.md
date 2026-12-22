# Dowse — Agent & Engineering Context (`AGENTS.md`)

Complete, up-to-date reference for any coding agent or contributor working on **Dowse** (`github.com/shivambhotika/local-mac-brain`, branch `milestone-3-index-models`, HEAD after `537e116`).

> **Workspace Warning:** Always work in `/Users/shivambhotika/Developer/local-mac-brain` (clean local clone). **Do NOT edit** `/Users/shivambhotika/Desktop/local-mac-brain` — it is iCloud-synced and breaks `.git/index` and SwiftPM locks.

---

## 1. What Dowse Is

A free, open-source (MIT), local-first macOS app (plus companion server, iOS app, Android app, MCP server, and browser Quick Capture extension) that:
- Finds files on a messy Mac (including deep nested folders, CamelCase/underscore filenames, spelling variants, natural-language concept queries, and **iCloud Drive `dataless` files registered by metadata without downloading bytes**).
- Answers questions (`?` Ask) strictly with verified `[n]` citations — or abstains honestly.
- Runs safe, dry-run-first, undoable file chores (`>` Do) via `ActionLedger` (Trash only).
- Serves a read-only local API & Phone Web App (`dowse-server`, v1.3.0) over **Wi-Fi or Tailscale** (zero cloud).
- Exposes local indexed context to coding agents via stdio MCP (`dowse-mcp`) with `<untrusted_file_content>` framing.

---

## 2. Hard Invariants (Do Not Break)

1. **`NetworkGate` static audit (`Tests/EngineTests/NetworkGateTests.swift`):**
   - Production sources inside `App/`, `Engine/`, `Models/`, `Actions/` **MUST NOT** import `Network` or call `URLSession`, `NWListener`, `socket(`, `String(contentsOf:)`, or `Data(contentsOf:)` outside `NetworkGate.swift`.
   - That is why `dowse-server` lives in its own `DowseServer/` executable target.
2. **One search engine (`Engine/Search/UnifiedSearch.swift`):**
   - Mac Command Bar (`DowseAppState`), phone/mobile API (`DowseServer`), and agent MCP (`DowseMCP`) all route through `UnifiedSearch`. Never re-implement duplicate search/ranking logic inside a surface.
3. **FTS5 explicit `AND` (`Engine/Index/SearchEngine.swift`):**
   - SQLite FTS5 rejects implicit `AND` next to parenthesized `OR` groups (e.g. `("cancelled"* OR "canceled"*) ("cheque"* OR "check"*)`). Always join groups with explicit `" AND "`.
4. **Crash-safe embeddings (`Engine/Search/AppleNaturalLanguageEmbeddingProvider.swift`):**
   - **Never** switch back to `NLEmbedding.sentenceEmbedding` — it crashes inside CoreNLP/Montreal (`SIGABRT`) and spikes RAM past 2.5 GB. Keep cached static `NLEmbedding.wordEmbedding` (128-token cap, ~142 MB RAM) or a compiled Core ML `.mlmodelc` inside `~/Library/Application Support/Dowse/Models/`.
5. **Multi-process SQLite safety (`Engine/Index/BrainDatabase.swift`):**
   - Keep `configuration.busyMode = .timeout(10.0)` and guard `PRAGMA auto_vacuum = INCREMENTAL` (only execute if current value != 2) so `Dowse.app`, `dowse-server`, and `dowse-mcp` can start simultaneously without `SQLite error 5: database is locked`.
6. **Never expose personal secrets:**
   - Never print contents of `1Password Emergency Kit*.pdf`, `ShivamBhotika_Aadhar.pdf`, `GSTR3B_*.pdf`, or signing keys. Only inspect filenames, metadata, HTTP status, and byte counts.
7. **Always verify live:**
   - Verify search/API changes against the running `dowse-server` and real queries (never rely on synthetic unit tests alone).

---

## 3. Repository Map & Key Modules

### Targets (`Package.swift`, Swift 6.1, macOS 15+)
- **`App/`** — Native macOS SwiftUI app (`Dowse.app`, `LSUIElement = false` so Dock + Menu Bar + Window show)
  - `DowseAppState.swift` — owns engine lifecycle, `UnifiedSearch`, background `entityIndexer.backfillMissing` / `backfillFromChunks` / `refreshICloudCache`, `recordInteraction`.
  - `MainWindowViews.swift` — Inbox, Library (Grid/List masonry toggle), Cleanup, Rules, History.
  - `SettingsViews.swift` — Folders, AI & Models, Shortcuts, Agents (MCP installer + proposals), **Phone** (Tailscale URL + `CoreImage` QR Code pairing `dowse://pair?url=...&code=...`), Storage, Network.
  - `MCPInstaller.swift` — one-click safe JSON merge into Claude Code / Cursor configs.
- **`Engine/`** — Core local-first library
  - **Database (`Engine/Index/`):** `BrainDatabase.swift` (GRDB + WAL + `sqlite-vec` `vec0` + migrations `schema-v1`..`schema-v6-icloud-cache`), `SearchEngine.swift` (FTS5 + explicit `AND` + spelling variants + SQL `LIKE` fallback), `StorageMaintenance.swift` (thumbnail LRU, snapshot expiry, `incremental_vacuum`).
  - **Search & Intelligence (`Engine/Search/`):**
    - `UnifiedSearch.swift` — single source of truth: `QueryRewriter` → Stage 1a (FTS5/LIKE filename) + Stage 1b (`file_entities` concept lookup) + Stage 1c (gated lexical content search) → Stage 2 (`TwoStageReranker` + `SemanticVectorEngine` cosine gate + `PersonalMemoryStore` recency-decayed boost).
    - `SemanticConcepts.swift` — concept synonym graph (`kyc`, `tax`, `filing`, `bank`, `proof`, `password`, `recovery`, `salary`, `travel`, `contract`, etc.), `DocumentClassifier` (with `isDriversLicense` guard excluding software `LICENSE` files), `EntityExtractor` (`gstin`, `ifsc`, vendors, printed `YYYY-MM` dates), `EntityIndexer` (`backfillMissing`, `backfillFromChunks`, `refreshICloudCache`, batched `fetchEntities`).
    - `CoreMLEmbeddingProvider.swift` — auto-detects compiled `.mlmodelc` (`bge-small-en-v1.5.mlmodelc`, `nomic-embed-text-v1.5.mlmodelc`, `e5-small-v2.mlmodelc`) in `~/Library/Application Support/Dowse/Models/`, otherwise falls back to `AppleNaturalLanguageEmbeddingProvider`. Includes `SemanticVectorEngine` (`minCosineSimilarity = 0.58`).
    - `QueryRewriter.swift` — deterministic intent extraction (`kindFilter`, `monthFilter`, `yearFilter`, `categoryHint`, concept expansion) + optional macOS 26+ `FoundationModels` enrichment for 4+ word queries.
    - `PersonalMemoryStore.swift` — logs `open`/`preview`/`download`/`ask_cite` in `interaction_events` with 30-day half-life decay.
    - `TwoStageReranker.swift` — additive bounded score fusion.
    - `ProactiveEngine.swift` — `inboxTriageSuggestions` (Downloads moves), `documentRadar` (prioritizes `~/Documents/Essentials/` and excludes software `LICENSE` & asset files), `findVisualDuplicates` (`VNGenerateImageFeaturePrintRequest`).
    - `SmartSpaces.swift` — curated Library views.
    - `CleanupAnalyzer.swift` — exact SHA-256 duplicates, near-duplicate suggestions, old installers, old screenshots.
  - **Extraction & Multimodal (`Engine/Extract/`):**
    - `ImageOCRExtractor.swift` — **one-pass Vision handler** (`[VNRecognizeTextRequest, VNClassifyImageRequest, VNDetectBarcodesRequest]`) with row-band reading-order sort, `automaticallyDetectsLanguage = true`, `usesLanguageCorrection = true`, confidence `>= 0.25`, QR/barcode payloads, dominant color, orientation/dimensions/camera EXIF, plus `OCRHighlightBox` + `extractBoxes(from:matching:)`.
    - `PDFExtractor.swift` — per-page `PDFKit` extraction + automatic **scanned-PDF Vision OCR fallback** (when page text `< 20` chars, capped at 10 pages, max `1600 px` edge).
    - `VisualTagger.swift` — `VNClassifyImageRequest`, 8×8 dominant color bucket, plus `featurePrint(for:)` & `visualDistance(between:and:)` (`VNGenerateImageFeaturePrintRequest`).
    - `MediaTranscriber.swift` — on-device Apple `Speech` (`SFSpeechRecognizer`, `requiresOnDeviceRecognition = true`) emitting 15-second timestamped `TextSegment` chunks when Speech permission is granted.
  - **Ask & Inference:** `Engine/Ask/AskEngine.swift` (strict citation verification & honest abstention gate), `Engine/Inference/AppleFoundationModelProvider.swift` (Tier 0 macOS 26+ `FoundationModels` + extractive fallback).
  - **Watch & Indexing:** `Engine/Watch/IndexingCoordinator.swift` (shallow-first Pass-1 scan depth `0..3`, iCloud `dataless` metadata-only registration), `Engine/Watch/Exclusions.swift` (`IndexingPriority` tiers + dev build exclusions).
  - **Ledger & MCP:** `Engine/Actions/ActionLedger.swift`, `Engine/MCP/MCPAuditLog.swift`, `Engine/MCP/MCPProposals.swift`.
- **`DowseServer/` (`dowse-server`, v1.3.0)** — Standalone `Network.framework` HTTP companion server (default port `7842`, sessions in `~/Library/Application Support/Dowse/sessions.json` with `NSLock`, Tailscale IPv4 detection `100.64.0.0/10`).
- **`DowseMCP/` (`dowse-mcp`)** — Read-only stdio JSON-RPC 2.0 MCP server (`search`, `ask`, `get_file_text`, `list_recent`, `get_project_context`, `propose_move`, `propose_trash`).
- **`Companion/iOS/DowseMobile/`** — Native SwiftUI iOS app (`com.dowsemac.mobile`, installed on Shivam's iPhone 17): Search (debounced, category pills, `iCloud` badge, memory feedback, proper `HTTP 202` handling), **Vault** (`EssentialsVault.swift`, Face ID / Touch ID / passcode via `LocalAuthentication`, `FileProtectionType.completeUnlessOpen` offline cache), Ask, Connection.
- **`Companion/Android/`** — Jetpack Compose Material 3 app: live debounced search (`160 ms`), filter chips, category/`iCloud` badges, `&q=` memory tracking, Ask, Connection.
- **`Companion/BrowserExtension/`** — Quick Capture extension posting to `POST /api/capture` (localhost/token gated).
- **`scripts/release-notarize.sh`** — Production Hardened Runtime signing + `notarytool` + `stapler` + DMG script (awaiting `Developer ID Application` cert).

---

## 4. Database Schema (`~/Library/Application Support/Dowse/dowse.sqlite`)

| Migration | Tables / Columns | Purpose |
| --- | --- | --- |
| `schema-v1` | `granted_folders`, `volumes`, `files`, `chunks`, `chunks_fts`, `vectors` (`vec0`), `settings`, `network_events`, action ledger | Core index, FTS5 content search, 512-dim `INT8` KNN vectors, audit log |
| `schema-v2` | Action ledger extensions | Conflict-aware undo & snapshots |
| `schema-v3` | `files_fts` + AI/AD/AU triggers | Indexed filename/path FTS5 (`unicode61`) |
| `schema-v4` | `chunks.line_start`, `chunks.line_end` | Line-range citations for text/code |
| `schema-v5-semantic-intelligence` | `file_entities` (`file_id`, `category`, `entity_type`, `entity_value`), `interaction_events` (`id`, `query_norm`, `query_tokens`, `file_id`, `action`, `created_at`) | Precomputed doc categories/entities + local personal memory (cleans orphan `chunks` with `foreignKeyChecks: .deferred`) |
| `schema-v6-icloud-cache` | `files.is_icloud_offloaded` | Cached ubiquity status to avoid per-hit APFS `stat` calls |

---

## 5. `dowse-server` REST API (`v1.3.0`, Port `7842`)

| Method & Path | Auth | Description |
| --- | --- | --- |
| `GET /` | None | Responsive Phone Web App (debounced live search, filter chips, inline preview) |
| `GET /api/health` | None | `{ ok, version, host, files, semanticBackend, tailscaleIP }` |
| `POST /api/pair` | Pairing code | Exchanges 6-digit code for 30-day Bearer token stored in `sessions.json` |
| `POST /api/capture` | Localhost or Bearer | Saves browser quick capture note to `~/Documents/Dowse Inbox/` and indexes immediately |
| `GET /api/search?q=&kind=&limit=` | Bearer | Routes through `UnifiedSearch`; returns `fileID`, `fileName`, `path`, `ext`, `byteSize`, `snippet`, `matchKind`, `isICloudOffloaded`, `category`, `matchedConcepts`, `latencyMs` |
| `GET /api/recent?kind=&limit=` | Bearer | Priority-tiered recent files |
| `POST /api/ask` | Bearer | Grounded citation-backed Q&A via `AskEngine` + `UnifiedSearch` |
| `GET /api/file?id=&inline=&q=` | Bearer | Streams file (`HTTP 200`), or triggers `startDownloadingUbiquitousItem` & returns `HTTP 202` JSON for iCloud-offloaded files; logs `preview`/`download` to `PersonalMemoryStore` when `q` is set |
| `POST /api/event` | Bearer | Logs `{ query, fileID, action }` to `PersonalMemoryStore` |
| `GET /api/essentials` | Bearer | Returns `id_proof`, `credentials`, `bank_doc`, `travel` files for the iOS offline Vault |
| `GET /api/proactive` | Bearer | Returns Inbox `triage` suggestions and `radar` items |

---

## 6. Build, Test, Package & Run Commands

```sh
# Repo & scratch cache (keep outside iCloud)
REPO=/Users/shivambhotika/Developer/local-mac-brain
SCRATCH=$HOME/.cache/dowse-build
APP_DIR=$HOME/Developer/Dowse-Release/Dowse.app

# 1. Run focused regression + extractor + network audit suite (19 tests)
cd "$REPO" && swift test --scratch-path "$SCRATCH" --filter "RealWorldSearchTests|noDirectNetworking|ExtractionTests"

# 2. Build Release arm64 + package + ad-hoc sign + rebuild DMG
swift build -c release --scratch-path "$SCRATCH" && \
cp "$SCRATCH/release/App" "$APP_DIR/Contents/MacOS/Dowse" && \
cp "$SCRATCH/release/dowse-mcp" "$APP_DIR/Contents/MacOS/dowse-mcp" && \
cp "$SCRATCH/release/dowse-server" "$APP_DIR/Contents/MacOS/dowse-server" && \
codesign --force --deep --sign - "$APP_DIR" && \
codesign --verify --deep --strict "$APP_DIR" && \
hdiutil create -volname "Dowse" -srcfolder "$APP_DIR" -ov -format UDZO "$HOME/Developer/Dowse-Release/Dowse-1.0.0-arm64.dmg"

# 3. Launch Mac app + companion server simultaneously (lock-safe)
open -a "$APP_DIR" && "$APP_DIR/Contents/MacOS/dowse-server" --port 7842 --code 482917

# 4. Build & install iOS Companion on paired iPhone 17
cd "$REPO/Companion/iOS" && /opt/homebrew/bin/xcodegen generate && \
xcodebuild -project DowseMobile.xcodeproj -scheme DowseMobile -destination 'id=4335A79D-7FA3-55E9-B942-4BDD6B107449' -allowProvisioningUpdates -derivedDataPath "$HOME/.cache/dowse-ios-build" build
```

---

## 7. Verified Live Benchmarks (`21,171` Real Files, `v1.3.0`)

- **Tests:** `19/19` passed in `0.549s` (`RealWorldSearchTests`, `Extractors`, `Extraction pipeline`, `Vector store`, `End-to-end indexing chain`, `noDirectNetworking`).
- **Live query latency & accuracy (9/9 at `#1`):**
  - `'1password'` → `12.5 ms` (`credentials/name`, streams `HTTP 200`, `46,236 B`, `%PDF-1.3`)
  - `'resume'` → `46.3 ms` (`resume/name`)
  - `'password recovery'` → `50.2 ms` (`credentials/concept`)
  - `'cancelled cheque'` → `57.3 ms` (`bank_doc/name`)
  - `'tax filing'` → `59.5 ms` (`tax_return/concept`)
  - `'drivers license'` → `61.8 ms` (`id_proof/name`)
  - `'my kyc docs'` → `64.5 ms` (`id_proof/concept`)
  - `'aadhar card'` → `91.7 ms` (`id_proof/name`)
  - `'my bank proof'` → `102.6 ms` (`bank_doc/concept`)
- **Live `/api/essentials` top 5:** Namecheap Security PDF, `ShivamBhotika_DriversLicense.pdf`, `ShivamBhotika_Aadhar.pdf`, `ShivamBhotika_HDFC_CancelledCheque.jpeg`, `recovery-codes-vercel.txt`.

---

## 8. Honest Current Gaps / Pending Work

- **Neural Core ML weights (`bge-small-en-v1.5.mlmodelc` / CLIP):** `coremltools` is not installed on this Mac and `~/Library/Application Support/Dowse/Models` does not yet exist. `/api/health` reports `"Apple NaturalLanguage (Word Vectors · Safe Mode)"` until a compiled `.mlmodelc` is placed there.
- **iCloud offloaded files:** Many files under `~/Documents/Essentials/` are `dataless` in iCloud Drive — mark that folder **Keep Downloaded** in Finder so the iPhone Vault can sync them offline.
- **Stale `file_entities` rows:** A few pre-fix docs (e.g. `license_compatibility_matrix.md`) were tagged before the `isDriversLicense` guard was added and can be cleared on the next entity reindex.
- **Public release & PR #3:** Run `scripts/release-notarize.sh` once a `Developer ID Application` certificate is available, and open PR #3 (`milestone-3-index-models` → `main`) on GitHub (`gh` CLI is not installed on this Mac).
