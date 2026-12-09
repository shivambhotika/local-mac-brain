# Paste this into Devin — Milestone 3: real index, models, Ask and Do

You are continuing **Dowse**, the native macOS app in this repo.

**Numbering note.** Our Milestone 2 replaced the spec's Milestone 2 (bug fixes + UI instead of the indexer). So this milestone covers **SPEC.md §8.2 "Milestone 2" (watcher, extractors, hybrid index) AND "Milestone 3" (inference service + Command Bar)**. The goal: Dowse searches, answers and does chores on real files.

## Read first
1. `Docs/PRODUCT_DECISIONS.md` (wins on conflicts)
2. `Docs/SPEC.md` §6 (schema, triggers) and §8.2 Milestones 2–3
3. `Docs/PRD.md` Milestones 2–3 and the Budgets table
4. `Docs/DESIGN.md` §4 (Command Bar, Ask, Do) and the images in `Docs/design/`
5. `Docs/DECISIONS.md`, including everything you added in Milestone 2

## Hard rules (unchanged)
- Tests and evals run only on generated fixtures in temporary folders. Never read, index, move or modify my real home folders.
- No telemetry, no API keys, no paid services. Every network call goes through NetworkGate. Model downloads only happen when the user clicks.
- Deletes go to the Trash. Every file change goes through ActionLedger with a dry run first.
- The main app never loads model weights; inference runs in the XPC service.
- `foreign_keys=ON`, the chunks triggers, and unmounted volumes are never treated as deleted.
- Branch `milestone-3-index-models` off `milestone-2-dowse`, or off `main` if that branch has been merged. Make small commits. Open a PR at the end; do not merge.

## Phase 0 — pre-merge fixes (skip any already done on `milestone-2-dowse`)
1. Fix plural strings everywhere (no "1 files").
2. Replace the ImageRenderer screenshots with real window captures from a UI test on the macOS CI runner, using fixture data, in light and dark. Re-commit `Docs/design/rendered/`.
3. Command Bar section headers: plain 11 pt tertiary labels, no background band. The fixture must show the gold match highlight.
4. Measure Command Bar warm-open time with signposts and report it.

## Phase A — Watcher and job queue (SPEC M2)
- FSEvents watcher on the folders the user picked (security-scoped bookmarks). Replay history on launch from the last stored event id, and set `needs_reindex` on anything changed while the app was closed.
- Default exclusions: `.git`, `node_modules`, `DerivedData`, `.build`, `target`, `Library`, caches, and bundle contents. The user can edit them in Settings.
- Durable job queue in SQLite. It indexes the last 30 days first, then the rest.
- Pause within 10 s under any of these:
  - on battery below 20%, or in Low Power Mode;
  - `thermalState >= .serious`;
  - lid closed;
  - a costly network for model work.

  Resume automatically. Show progress in the sidebar footer and the Command Bar status line.
- Killing the app mid-index loses nothing and resumes where it stopped.

## Phase B — Extractors
- Use Spotlight metadata first (`kMDItemTextContent`, `kMDItemWhereFroms`, etc.) when available. Then plain text and code; PDF with page numbers (PDFKit); image text via Vision OCR (screenshots first); audio and video transcripts with timestamps (Speech framework, on-device only).
- Chunk into ~512-token chunks with overlap. Every chunk stores its source location (page, line range or timestamp) for citations and Quick Look jumps.
- Hash files (SHA-256, lazily for large files) to feed exact-duplicate detection.
- Each extractor has a timeout and a size cap, plus a fixture test for corrupt and odd files (encrypted PDF, 0-byte file, 2 GB video, non-UTF8 text).

## Phase C — Hybrid index
- FTS5 over chunks (the spec triggers), plus file names (you already added this). The sqlite-vec `vec0` table is `INT8[512]`. Rank with Reciprocal Rank Fusion (k=60) over lexical and vector results, plus small boosts for recency and file-name match.
- Before the encoder exists, test the vector path with fixture vectors.
- **Gate:**
  - Exact-word search p50 < 10 ms on the eval corpus.
  - Deleting a file removes its chunks, FTS rows and vectors.
  - Ejecting a test DMG volume marks nothing deleted.
  - A crash mid-index recovers.

## Phase D — XPC inference service and models
- XPC service `com.dowsemac.Dowse.InferenceService`. It unloads after 120 s idle and pre-warms when ⌥Space opens. Define the `ModelProvider` protocol with three adapters:
  - **Tier 0:** Apple Foundation Models, behind `#available(macOS 26.0, *)` and checked at runtime for Apple Intelligence availability. Used for `?` answers and `>` plan parsing when present.
  - **Tier 1:** EmbeddingGemma via llama.cpp (Metal). Matryoshka-truncate to 512 dimensions and quantise to int8. Used for embeddings. Record the exact model file, quantisation and SHA-256 in DECISIONS.md.
  - **Tier 2:** an optional small GGUF LLM (Qwen3.5 2B/4B or Gemma 4 E2B) as the fallback when Tier 0 is unavailable. Use grammar-constrained output for `>` plans.
- **Model download manager** (NetworkGate purpose `modelDownload`):
  - only starts from the user's click (first-run toggle or Settings);
  - resumable, with SHA-256 verified against a pinned manifest in the repo;
  - shows size and progress, and can be cancelled or deleted in Settings → Models;
  - stores weights in `~/Library/Application Support/Dowse/Models`.
- If no model is installed, everything still works lexically. Ask shows: "Install the search model to ask questions" with a button.
- Embed in the background through the job queue, under the same throttling rules.
- **Gate:**
  - Warm hybrid search p50 < 35 ms and p95 < 100 ms end to end; a cold start shows exact-word results at once.
  - The main app stays under 150 MB idle; the service unloads after 120 s (test with a shortened timeout).

## Phase E — Command Bar, fully working
- **Search:** live hybrid results, grouped (Best match, Files, Screenshots, Do), with the match highlighted in gold. Filter tokens (`kind:`, `in:`, date phrases like "last week") parse into SQL filters.
- **Split preview:** `→` or Space toggles a right-hand `QLPreviewView`. Selecting a result opens it at the matching PDF page or media timestamp.
- **`?` Ask (grounded):**
  - retrieve top chunks, then answer using only those chunks;
  - every sentence carries a citation `[n]` that maps to a chunk; the app checks that each cited chunk exists, and drops uncited sentences;
  - abstain with "I couldn't find that" plus the closest 3 files when retrieval confidence is low;
  - layout follows DESIGN.md §4 and `02-command-bar-ask.png`.
- **`>` Do (dry run first):**
  - the model only turns the request into a typed `ChorePlan` (a Swift enum: move, rename (pattern), merge PDFs, convert images, compress images, zip). Execution is deterministic code through ActionLedger, never model-generated code;
  - show the preview (files, results, output location, size change); ↵ runs it, Esc cancels;
  - plans the model can't map to a known chore say so plainly.
- **⌘Z** in the Command Bar undoes the last batch through the undo sheet flow.
- **Cleanup** (Main Window) now runs on real index data: exact duplicates (by hash), installers whose app is already in /Applications, and screenshots older than 90 days. The text of trashed screenshots stays searchable.

## Phase F — Eval harness and quality gates
- Build a deterministic fixture corpus generator in `Evals/`: about 3,000 files of mixed types (PDFs with known phrases on known pages, screenshots with rendered text, notes, code, spreadsheets, audio with known spoken phrases, duplicates, renamed near-copies).
- Write a 200-query test set with expected files and pages. Also 50 `?` questions with expected sources, 15 of them unanswerable, and 30 `>` requests with expected plans.
- **Gate (report the exact numbers):**
  - **Search:** the right file in the top 5 for ≥ 85% of queries.
  - **Ask:** cites the right file and page ≥ 90%; abstains on ≥ 90% of the unanswerable questions; never cites a chunk that wasn't retrieved.
  - **Do:** the correct plan ≥ 90%; zero plans that touch files outside the request.
  - Run it in CI. Use Tier 1 embeddings where the runner allows it; otherwise fixture vectors, and say so.

## When done
Open the PR with:
- each phase's gate and its exact numbers;
- eval scores;
- memory and latency benchmarks;
- real window screenshots of Search, Ask, Do preview and split preview, in light and dark;
- the model manifest (name, size, hash, licence);
- anything not done, and why.

Stop after opening the PR. Milestone 4 (MCP, phone web app, rules, all chores, storage cleanup) comes next. Don't start it.
