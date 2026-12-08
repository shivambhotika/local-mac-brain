# **Local Mac Brain (Working Title) — Complete Product, Design & Agent Build Specification (Surfaces 1 & 3\)**

Date: December 9, 2026 \| Author: Shivam Bhotika \| License: MIT or Apache-2.0 \| Target Platform: Native macOS (macOS 15.0+, optional Foundation Models APIs on macOS 26.0+) \+ Lightweight iOS/Phone Companion over LAN/Tailscale.  
\|---\|---\|

# **1\. Executive Summary & Core Philosophy**

## **1.1 What Local Mac Brain Is**

Local Mac Brain is a free, open-source, native macOS intelligence substrate and mobile companion. It delivers fast hybrid retrieval across files, captured screenshots, links, and audio; automates file maintenance behind deterministic dry-run verification; provides instant rollbacks through the Action Ledger, with APFS copy-on-write clones only for chores that change file contents; and exposes verified local desktop context to external tools, system launchers, and coding agents (Claude Code, Codex, OpenCode, Cursor).

It operates with zero external servers, zero API keys, and zero telemetry overhead.

## **1.2 Core Philosophy: Quiet Substrate, Not Another App**

Local Mac Brain runs as a quiet background service rather than a foreground destination app. It respects existing system patterns:

* File System Stability: It never modifies user directory layouts without explicit confirmation. It never touches active development repositories (`.git`, `node_modules`, `DerivedData`, `.build`).  
* Compatibility: Operates cleanly alongside Finder automation, Hazel rules, and launchers such as Raycast or Alfred.  
* Process Isolation: Heavy machine learning inferences run out-of-process via Apple XPC services, terminating automatically after inactivity to return system resources.

## **1.3 Three Audiences, One Progressive Interface**

| Target Audience | Primary Needs | Surface Touchpoints & Key Capabilities |
| :---- | :---- | :---- |
| **Everyday Mac User** | Zero-configuration onboarding, finding buried files across messy Downloads, removing duplicate files, instant safety. | Option-Space Command Bar, automatic 30-day initial scan, 1-click cleanup suggestions with instant Undo (Cmd+Z). |
| **Productivity Power User** | Intelligent organization, mobile-to-Mac capture, document and receipt OCR, workflow integration. | Main Window rules editor with interactive tokens, Continuity Camera capture, phone web app served by your Mac, Apple Shortcuts, and Raycast integration. |
| **Senior AI / Systems Engineer** | Context feeding for autonomous agents, zero data exfiltration guarantees, low resource consumption. | Local stdio Model Context Protocol (MCP) server, Matryoshka-truncated int8 embeddings (one dimension for all content), CI-enforced NetworkGate isolation. |

# **2\. Non-Negotiable Engineering Principles**

* **Local by Default:** File contents, metadata, and user queries remain strictly on physical local storage. Network egress is prevented by a dedicated `NetworkGate` abstraction layer, enforced via continuous integration static analysis. Network egress is limited to four named, user-visible cases: user-initiated web captures, model downloads (size shown before download), update checks (can be turned off), and paired-device access over authenticated Tailscale / Bonjour links. The network switch blocks all four.  
* **Zero Lost Files:** File deletions never invoke hard unlinks (`rm`). Destructive operations default to `FileManager.trashItem`. File movements, reorganizations, and transformations execute through an append-only SQLite Action Ledger. Moves and renames are reversed by moving back and need no copy. Chores that change file contents (compress, transcode, overwrite, merge) are preceded by an Apple File System (APFS) clone (clonefile) on the same volume; on non-APFS volumes (exFAT, network drives) the engine makes a full copy, or refuses the chore if free space is short. Cleanup never clones: the Trash is its undo, so emptying the Trash frees space immediately.  
* **Slim & Anti-Bloat:** Machine learning runtimes use Matryoshka dimension truncation and integer quantization. Disk usage is capped across volatile resources: preview WebP caches are limited to 500 MB LRU, temporary APFS snapshots auto-expire after 14–30 days, and database maintenance (`PRAGMA incremental_vacuum`, `wal_checkpoint(TRUNCATE)`) triggers automatically when the system is idle on AC power (incremental\_vacuum requires PRAGMA auto\_vacuum=INCREMENTAL set when the database is created).  
* **Native Apple Craftsmanship:** Built with pure Swift, SwiftUI, and AppKit integration. Employs system materials (`NSVisualEffectView`), hardware decoders (`ImageIO`, `AVFoundation`), hardware haptics (`NSHapticFeedbackManager`), Quick Look (`QLPreviewView`), and platform APIs (`Vision`, `Speech`, `AppIntents`).  
* **Open Source & Auditable:** Released under dual MIT/Apache-2.0 licensing, accompanied by automated regression suites and evaluation harnesses verifying retrieval precision and latency.

# **3\. Surface Architecture (Surfaces 1 & 3 Scope)**

```
+-----------------------------------------------------------------------------------------+
|                                SURFACE 1: THE COMMAND BAR                               |
|  [ Option + Space Global Hotkey | NSVisualEffectView Translucent HUD | Hairline Border ] |
+-----------------------------------------------------------------------------------------+
| [ Search / ? Q&A / > File Chore Input Bar                                   ] [ Esc ]   |
+--------------------------------------------+--------------------------------------------+
| LEFT RAIL: Results / Dry-Run Preview       | RIGHT PANE: Contextual Quick Look          |
| * Ranked Hybrid Retrieval (RRF)            | * Live QLPreviewView integration           |
| * Lexical + Embedding Match Chips          | * Auto-jump to PDF Page / Media Timestamp  |
| * Dry-run Actions (> compress, > rename)   | * Direct Vision OCR Text Extraction        |
+--------------------------------------------+--------------------------------------------+

+-----------------------------------------------------------------------------------------+
|                                 SURFACE 3: THE MAIN WINDOW                              |
|                [ NavigationSplitView | 5 Core System Views | Full Management ]          |
+----------------------+------------------------------------------------------------------+
| SIDEBAR              | PRIMARY WORKSPACE CANVAS                                         |
| 1. Inbox             | Capture queue (links, voice, snippets, web archives)            |
| 2. Screenshots       | Chronological OCR gallery, app origin filters, text extraction   |
| 3. Cleanup & Dups    | SHA-256 hash matches, near-duplicates, stale package removal     |
| 4. Rules & Chores    | Plain-English natural language rules compiled to visual chips    |
| 5. Activity/Storage  | Action Ledger rollback timeline, disk monitor, MCP toggles       |
+----------------------+------------------------------------------------------------------+
```

## **3.1 Surface 1: The Command Bar**

Activated globally via `Option-Space`, the Command Bar acts as the immediate execution layer. It appears as an AppKit-backed panel with a 14pt corner radius, 0.5pt hairline border, and system vibrancy.

### **Operational Input Modes**

* **Hybrid Search (Default \- No Prefix):** Executes parallel full-text search (SQLite FTS5) and semantic vector search (`sqlite-vec`). Fuses ranking via Reciprocal Rank Fusion (RRF). Filters by file format, modification date, source application, and origin URL (`kMDItemWhereFroms`).  
* **Grounded Retrieval-Augmented Q\&A (`?` Prefix or Tab Toggle):** Queries local indexed documents to answer questions. Returns verifiable source citations tied to exact chunk IDs. If evidence in the local index is insufficient, the engine explicitly abstains ("Not found in indexed files").  
* **Deterministic File Chores (`>` Prefix):** Translates plain-English operations (such as `> compress selected videos to 1080p` or `> merge these 3 PDFs`) into an explicit dry-run execution plan detailing affected files, estimated disk space deltas, and tool parameters before execution.

### **Split-Pane Visual Layout**

* **Left Rail (Results / Plan Stage):** Displays ordered hits with badges for file origin (e.g., source domain, capturing application, external drive label) and highlighted context snippets. For chore execution, it presents interactive checkboxes for file selection.  
* **Right Pane (Live Preview):** Hosts an active `QLPreviewView` or SwiftUI preview pane. It automatically jumps to target PDF page offsets, seeks to audio/video timestamps, or renders screenshots alongside extracted OCR text with a one-click copy button.

### **Keyboard Interaction Matrix**

* `Up` / `Down`: Move selection across search results or dry-run items.  
* `Return`: Open file or execute prepared dry-run plan.  
* `Cmd + Return`: Reveal target file in Finder.  
* `Cmd + C`: Copy path or matched OCR snippet to clipboard.  
* `Space` / `Cmd + Y`: Toggle full Quick Look preview window.  
* `Cmd + Z: Undo typing while the search field has text; when the field is empty or a result is focused, revert the most recent ledger batch, with a confirmation toast.`  
* `Esc`: Dismiss the Command Bar.

## **3.2 Surface 3: The Main Window**

Built using `NavigationSplitView`, the Main Window hosts administrative controls, long-form inspection, and maintenance workflows across five dedicated destinations.

### **1\. Inbox**

Aggregates unstructured inputs including web links, textual clipboard clippings, dropped images, and voice recordings originating from the macOS Share Sheet, the global capture shortcut, or the mobile companion. Web links automatically cache clean, reader-mode local text. Items are auto-tagged based on content analysis and indexed for instant retrieval.

### **2\. Screenshots**

Watches system screenshot destinations (including custom utilities like CleanShot X). Extracts text using Apple's Vision framework, generates semantic image embeddings, registers the foreground source application, and clusters items visually. Features include text extraction, automated preview-based file renaming suggestions, and direct clipboard copying.

### **3\. Cleanup & Duplicates**

Scans granted folders for maintenance opportunities categorized into distinct groups:

* Exact duplicates identified via SHA-256 byte hashing.  
* Near-duplicates identified via vector similarity or file naming patterns (`v1`, `v2`, `FINAL`), featuring an inline text/metadata diff viewer.  
* Stale files, unused archives, and disk images (`.dmg`, `.pkg`) untouched for more than 90 days.  
* Large files sorted by total allocation.  
  All operations move items to the system Trash via the Action Ledger, enabling one-click batch rollbacks.

### **4\. Rules & Chores**

Provides natural language file management. Users type organizational directives (e.g., "Sort paid invoices from Downloads into Documents/Invoices by year"), which compile via local language models into editable visual chips:

`[Source Folder]` `[Match Condition]` `[Target Folder]` `[Rename Template]` `[Auto-Apply Toggle]`

Moving misfiled items back to their previous locations in Finder automatically flags the action as feedback, refining subsequent match boundaries. Deterministic chores include image transcoding, PDF concatenation, table extraction to CSV, and pattern-based batch renaming. Every operation displays an interactive dry-run preview prior to disk commitment.

### **5\. Activity, Storage & Settings**

* **Action Ledger Feed:** Chronological history of file operations showing timestamped file paths and one-click undo controls.  
* **Storage & Bloat Monitor:** Visual representation of system footprints across SQLite indices, WebP thumbnail caches, and active machine learning model weights. Includes controls for index compaction, cache purging, and granted directory scope adjustments.  
* **Privacy & Infrastructure:** NetworkGate software kill-switch status, thermal/battery management profiles, model tier preferences, one-click MCP configuration for IDEs, and device pairing token management.

# **4\. End-to-End User & Agent Flows**

```
[ FLOW A: INITIAL ONBOARDING ]
User Drag & Drop Folders -> Security-Scoped Bookmarks -> Priority Index (Last 30 Days) -> Interactive Audit Card
                                                      \-> Background Backfill (All Files)

[ FLOW B: HYBRID RETRIEVAL ]
User Types Query -> FTS5 (Lexical) + sqlite-vec (Semantic) -> Reciprocal Rank Fusion -> QLPreview View (Deep Jump)

[ FLOW C: DETERMINISTIC CHORE ]
User Request -> LLM Structured Plan -> Dry-Run Preview -> APFS Clone Snapshot -> Tool Execution -> Action Ledger

[ FLOW D: PHONE ACCESS VIA YOUR MAC ]
Phone opens web app -> Bonjour (home Wi-Fi) or Tailscale -> Mac serves search, preview, download -> Share sheet captures land in Inbox

[ FLOW E: MCP AGENT EXECUTION ]
AI Agent (Claude / Cursor) -> MCP JSON-RPC Request -> search_brain / get_active_context -> Safe Chore Plan -> Verified
```

## **Flow A: Zero-Config Onboarding (First 60 Seconds)**

1. Launch initializes a permission dialog prompting access to Desktop, Downloads, and Documents. Folders are persisted as Security-Scoped Bookmarks.  
2. The file discovery engine automatically excludes build paths (`.git`, `node_modules`, `DerivedData`, `.build`, `target`).  
3. The indexer prioritizes files modified within the past 30 days. Metadata and exact-word (FTS5) indexing of recent files finish within 10–15 seconds, presenting an immediate search interface (semantic embeddings fill in over the following minutes) and an initial "Messiest Files (Last 30 Days)" audit card.  
4. Historical archives backfill asynchronously in the background, throttled to keep CPU utilization under 15%.

## **Flow B: Search & Jump Retrieval**

1. The user presses `Option-Space` and enters a query (e.g., "Q3 tax receipt enterprise software").  
2. The engine executes a lexical search via SQLite FTS5 alongside a k-nearest-neighbour vector query over Matryoshka embeddings via sqlite-vec (brute-force int8 unless an ANN index is verified to meet the latency budget). Pressing ⌥Space pre-warms the XPC inference service, so the text query encoder is usually loaded by the time the user finishes typing; it stays warm while the Command Bar is open and for 120 seconds after. The main app never loads model weights.  
3. Exact-word (FTS5) results render in under 10 ms; semantic results merge in via Reciprocal Rank Fusion (RRF) once the query is embedded. With the encoder warm, the full hybrid result lands in 35–50 ms end to end. On a cold start, exact-word results show instantly and semantic hits append when the service is ready. Without Tier 1 embeddings installed, search is exact-word only.  
4. Selecting a search result renders an embedded Quick Look preview. If the match is inside a PDF or media file, the viewer jumps directly to the matching page number or playback timestamp.

## **Flow C: Safe File Maintenance & Rollback**

1. The user enters a natural language directive: `> move all downloaded invoices from last month to Finance/2026`.  
2. A local compact model parses the request into a JSON structure matching the file chore schema.  
3. The UI presents an interactive dry-run table showing matched source files, destination paths, and collision strategies.  
4. Upon confirmation, chores that change file contents create APFS copy-on-write clones (clonefile) of target files in a hidden snapshot directory on the same volume (\< 1 ms, no immediate disk use); plain moves and renames skip this step because the ledger reverses them by moving back.  
5. Files move to their destinations, and the transaction is recorded in the append-only `ledger_entries` database.  
6. The user can revert the transaction at any time by pressing `Cmd+Z` or clicking "Undo Batch" in the Activity feed.

## **Flow D: Phone Access via Your Mac (Serverless)**

1. The Mac app runs a small local web server that serves a mobile web app (PWA). No App Store iOS app is needed in v1.  
2. The phone reaches it on home Wi-Fi via Bonjour, or anywhere via the user's own Tailscale network. Pairing uses a QR code shown on the Mac; device tokens can be revoked in the Main Window under Activity, Storage & Settings.  
3. From the phone, the user searches the index, previews files, and downloads or shares them. The Mac must be awake; settings offer "keep awake while plugged in".  
4. Clipboard history and open browser tabs are never sent to the phone. A native iOS app with a Files provider and lid-close or Bluetooth-proximity triggers is deferred: a sleeping Mac cannot push, and the app needs App Store review and the Apple Developer account.  
5. Inbound captures (photos, links and files shared into the web app from the phone's share sheet) stream back to the Mac's Inbox (the inbox\_items table).

## **Flow E: AI Coding Agent Context Bridging (MCP Server)**

1. Local Mac Brain runs an internal Model Context Protocol (MCP) server accessible via stdio only in v1 (authenticated HTTP over Tailscale is deferred).  
2. Development tools (Claude Code, Cursor, Codex, OpenCode) register the server configuration.  
3. Agents query five core capabilities:  
   * `search_brain(query: String, filter: FilterOptions)`: Hybrid search across the local workspace index.  
   * `get_active_context(limit: Int)`: Returns recent workspace states, active terminal screenshots, OCR buffers, and recently touched code files for automated debugging. Off by default; when enabled, every returned item is marked as untrusted content so agents do not follow instructions found in screenshots or OCR text.  
   * `remember_note(title: String, content: String, tags: [String])`: Persists findings to the shared inbox.  
   * `propose_file_chore(chore_type: String, parameters: JSON)`: Stages a dry-run file modification plan requiring manual user approval.  
   * `get_file_diff(file_path_a: String, file_path_b: String)`: Compares versions of modified or near-duplicate documents.

# **5\. Model Stack, Sensors & Operating System Hooks**

```
+-----------------------------------------------------------------------------------------+
|                                    MODEL RUNTIME TIERS                                  |
+-----------------------------------------------------------------------------------------+
| TIER 0: ZERO DISK FOOTPRINT                                                             |
| * System Foundation Models (macOS 26+) & Apple Speech Recognition API                   |
| * Zero disk space allocation, native OS life-cycle management                           |
+-----------------------------------------------------------------------------------------+
| TIER 1: MULTIMODAL EMBEDDINGS (DEFAULT)                                                 |
| * EmbeddingGemma 2 (~740M multimodal; ~865 MB download; RAM: measure)         |
| * llama.cpp on Metal; Core ML/ANE only if verified; unload after 2 min  |
| * One Matryoshka size for ALL content: 512d INT8 (encoder pre-warmed on ⌥Space)   |
+-----------------------------------------------------------------------------------------+
| TIER 2: OPTIONAL COMPACT LLM (CHORES & EXTRACTION)                                      |
| * Qwen3.5-2B/4B or Gemma 4 E2B (~1.4 - 2.5 GB via 4-bit Quantization)                   |
| * Strict JSON Schema / CFG Grammar Decoding for Rules & Entity Extraction               |
+-----------------------------------------------------------------------------------------+
| TIER 3: BRING YOUR OWN MODEL (power users, optional)                                    |
| * No default download; user points to any local GGUF/MLX file                     |
+-----------------------------------------------------------------------------------------+
```

## **5.1 Model Specifications & Execution Architecture**

* **Execution Boundary:** All machine learning inference executes out-of-process via an isolated XPC service (`com.localmacbrain.InferenceService`). If no inference requests occur within 120 seconds, the service automatically unloads model weights and terminates, reclaiming all host memory.  
* **Embeddings & Quantization:** EmbeddingGemma 2 runs via llama.cpp on Metal (the path DigUp has proven); a Core ML / Apple Neural Engine build is used only if a conversion is verified. All content uses one Matryoshka truncation, so every vector is comparable in a single search:  
  * All content types (code, screenshots, spreadsheets, documents, prose, transcripts): truncated to 512 dimensions and stored as int8.  
  * Mixed dimensions are not allowed: 256d and 512d vectors cannot be compared, which would break search across file types. Benchmark 256d against 512d on the eval set and pick one size globally. The main app never loads model weights: the text query encoder lives in the XPC service, is pre-warmed when the Command Bar opens, and stays warm while it is open and for 120 seconds after. Default ? answers use Apple Foundation Models (Tier 0\) or the Tier 2 compact model, always with citations and abstention.  
* **Grammar-Constrained Inference:** Rule generation and dry-run planning use local context-free grammar constraints (CFG) to force output conformity directly into verified JSON structures:

```
{
  "type": "object",
  "properties": {
    "chore_type": { "type": "string", "enum": ["move", "rename", "compress", "transcode", "pdf_merge"] },
    "target_files": { "type": "array", "items": { "type": "string" } },
    "destination_directory": { "type": "string" },
    "estimated_space_saved_bytes": { "type": "integer" }
  },
  "required": ["chore_type", "target_files", "destination_directory"]
}
```

## **5.2 Hardware Environmental Sensors & Platform Integrations**

```
+-----------------------------------------------------------------------------------------+
|                                HARDWARE & SENSOR ADAPTERS                               |
+-------------------------+------------------------------+--------------------------------+
| Sensor / Subsystem      | Framework / API Source       | Adaptive Operational Behavior  |
+-------------------------+------------------------------+--------------------------------+
| Thermal State           | ProcessInfo.thermalState     | Throttle indexing on .serious; |
|                         |                              | suspend all models on .critical|
+-------------------------+------------------------------+--------------------------------+
| Power Source            | IOKit (IOPMGetRealPower...)  | AC: Batch embed, full OCR;     |
|                         |                              | Battery: Pause deep background |
+-------------------------+------------------------------+--------------------------------+
| Wi-Fi Context           | NWPathMonitor (no SSID read) | Normal Wi-Fi: full LAN sync;   |
|                         |                              | Hotspot (expensive): pause    |
+-------------------------+------------------------------+--------------------------------+
| Display & Lid State     | CGDisplay / IOKit clamshell  | External Display: Run jobs;    |
|                         |                              | Lid Closes: pause all jobs     |
+-------------------------+------------------------------+--------------------------------+
| (Deferred) Proximity    | Not in v1                    | See Flow D                     |
|                         |                              |                                |
+-------------------------+------------------------------+--------------------------------+
| Metadata Extraction     | MDItemCopyAttribute (xattr)  | Read kMDItemTextContent and    |
|                         |                              | kMDItemWhereFroms before OCR   |
+-------------------------+------------------------------+--------------------------------+
```

# **6\. SQLite Architecture, Data Model & Storage Budgets**

The database engine runs on GRDB in Write-Ahead Logging (`WAL`) mode with NORMAL synchronous flags, PRAGMA auto\_vacuum=INCREMENTAL set when the database is created, and PRAGMA foreign\_keys=ON on every connection (SQLite ignores ON DELETE CASCADE without it), ensuring zero-latency main thread interactions and multi-process concurrency safety.

## **6.1 Database Schema Definition**

```
-- Tracked directories with Security-Scoped Bookmarks
CREATE TABLE granted_folders (
    id TEXT PRIMARY KEY NOT NULL,
    url_path TEXT NOT NULL UNIQUE,
    bookmark_data BLOB NOT NULL,
    is_active INTEGER NOT NULL DEFAULT 1,
    created_at REAL NOT NULL
);

-- Mount state per volume: an ejected drive is not a deletion
CREATE TABLE volumes (
    volume_uuid TEXT PRIMARY KEY NOT NULL,
    label TEXT,
    is_mounted INTEGER NOT NULL DEFAULT 1,
    last_seen_at REAL NOT NULL
);

-- Master files registry mapping physical inodes
CREATE TABLE files (
    id TEXT PRIMARY KEY NOT NULL,
    file_inode INTEGER NOT NULL,
    volume_uuid TEXT NOT NULL,
    current_path TEXT NOT NULL,
    file_name TEXT NOT NULL,
    file_extension TEXT,
    byte_size INTEGER NOT NULL,
    created_at REAL NOT NULL,
    modified_at REAL NOT NULL,
    sha256 TEXT,
    source_url TEXT,
    source_app TEXT,
    is_deleted INTEGER NOT NULL DEFAULT 0,  -- never set while the file's volume is unmounted (see volumes)
    bookmark_data BLOB  -- file reference bookmark; inode is NOT unique (atomic saves change it, APFS reuses it)
);
CREATE INDEX idx_files_path ON files(current_path);
CREATE INDEX idx_files_sha ON files(sha256);
CREATE INDEX idx_files_inode ON files(volume_uuid, file_inode);

-- Extracted text chunks
CREATE TABLE chunks (
    pk INTEGER PRIMARY KEY,  -- stable rowid for FTS5 (survives VACUUM)
    id TEXT NOT NULL UNIQUE,
    file_id TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
    chunk_index INTEGER NOT NULL,
    text_content TEXT NOT NULL,
    token_count INTEGER NOT NULL,
    page_number INTEGER,
    media_timestamp_ms INTEGER,
    created_at REAL NOT NULL
);
CREATE INDEX idx_chunks_file ON chunks(file_id);

-- Full-Text Lexical Search (FTS5)
CREATE VIRTUAL TABLE chunks_fts USING fts5(
    text_content,
    content='chunks',
    content_rowid='pk',
    tokenize='porter unicode61'  -- kept in sync by the chunks_ai / chunks_ad / chunks_au triggers below
);

-- High-dimensional vector index using sqlite-vec
CREATE VIRTUAL TABLE vectors USING vec0(
    chunk_id TEXT PRIMARY KEY,
    embedding_dim INTEGER NOT NULL,
    modality TEXT NOT NULL,
    quantization TEXT NOT NULL,
    embedding INT8[512]  -- one dimension for every modality
);

-- Keep FTS5 and vectors in sync with chunks (vec0 is a virtual table: ON DELETE CASCADE does not reach it)
CREATE TRIGGER chunks_ai AFTER INSERT ON chunks BEGIN
    INSERT INTO chunks_fts(rowid, text_content) VALUES (new.pk, new.text_content);
END;
CREATE TRIGGER chunks_ad AFTER DELETE ON chunks BEGIN
    INSERT INTO chunks_fts(chunks_fts, rowid, text_content) VALUES ('delete', old.pk, old.text_content);
    DELETE FROM vectors WHERE chunk_id = old.id;
END;
CREATE TRIGGER chunks_au AFTER UPDATE OF text_content ON chunks BEGIN
    INSERT INTO chunks_fts(chunks_fts, rowid, text_content) VALUES ('delete', old.pk, old.text_content);
    INSERT INTO chunks_fts(rowid, text_content) VALUES (new.pk, new.text_content);
END;

-- Universal metadata categorization
CREATE TABLE labels (
    id TEXT PRIMARY KEY NOT NULL,
    chunk_id TEXT NOT NULL REFERENCES chunks(id) ON DELETE CASCADE,
    label_name TEXT NOT NULL,
    confidence REAL NOT NULL
);
CREATE INDEX idx_labels_name ON labels(label_name);

-- Central capture repository
CREATE TABLE inbox_items (
    id TEXT PRIMARY KEY NOT NULL,
    item_type TEXT NOT NULL,
    file_id TEXT REFERENCES files(id),  -- set for saved screenshots, PDFs, audio; NULL for links and text clips
    raw_payload BLOB,
    extracted_text TEXT,
    source_origin TEXT NOT NULL,
    captured_at REAL NOT NULL,
    is_archived INTEGER NOT NULL DEFAULT 0
);

-- User-defined automation rules
CREATE TABLE rules (
    id TEXT PRIMARY KEY NOT NULL,
    raw_prompt TEXT NOT NULL,
    compiled_rule_json TEXT NOT NULL,
    source_folder_id TEXT NOT NULL REFERENCES granted_folders(id),
    target_folder_path TEXT NOT NULL,
    is_auto_apply INTEGER NOT NULL DEFAULT 0,
    created_at REAL NOT NULL
);

-- Append-only Action Ledger batches for rollbacks
CREATE TABLE ledger_batches (
    id TEXT PRIMARY KEY NOT NULL,
    intent_description TEXT NOT NULL,
    initiated_by TEXT NOT NULL,
    applied_at REAL NOT NULL,
    is_reverted INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE ledger_entries (
    id TEXT PRIMARY KEY NOT NULL,
    batch_id TEXT NOT NULL REFERENCES ledger_batches(id) ON DELETE CASCADE,
    operation_type TEXT NOT NULL,
    source_path TEXT NOT NULL,
    destination_path TEXT,
    apfs_clone_path TEXT,
    file_id TEXT REFERENCES files(id),
    volume_uuid TEXT NOT NULL,
    inode_before INTEGER NOT NULL,
    created_at REAL NOT NULL
);
CREATE INDEX idx_ledger_batch ON ledger_entries(batch_id);

-- Background processing scheduler
CREATE TABLE jobs (
    id TEXT PRIMARY KEY NOT NULL,
    job_type TEXT NOT NULL,
    payload_json TEXT NOT NULL,
    priority INTEGER NOT NULL DEFAULT 10,
    state TEXT NOT NULL DEFAULT 'queued',
    retry_count INTEGER NOT NULL DEFAULT 0,
    scheduled_at REAL NOT NULL,
    updated_at REAL NOT NULL
);
CREATE INDEX idx_jobs_processing ON jobs(state, priority, scheduled_at);
```

## **6.2 Inode Relinking and File Relocation Tracking**

When files move or change names within Finder, traditional path tracking breaks. Local Mac Brain identifies files with a layered key: a file-reference bookmark first, then inode \+ volume UUID, then path, then content hash. Inodes alone are not enough: Word, Pages, Keynote and most editors save by writing a new file and swapping it in, which gives the file a new inode on every save, and APFS reuses freed inode numbers.

1. An `FSEvents` notification triggers on file rename or move events.  
2. The engine queries the file system via `stat()` or `getattrlist()` to fetch the item's inode.  
3. If the inode exists in `files`, the engine updates `current_path` and `file_name` without re-extracting text, recalculating hashes, or rebuilding vector embeddings.  
4. If an inode cannot be found (e.g., across separate physical disk volumes), the engine identifies matches via Security-Scoped Bookmarks or sha256 hashing, reattaching metadata records instantly. SHA-256 is computed lazily (during duplicate scans, or when cheaper keys fail), never for every large media file at index time. When a volume is unmounted, its files keep their index entries and show with the drive label; a file is marked deleted only after its volume is mounted again and the file is missing.

## **6.3 Performance & Resource Budgets**

| Metric | Target Budget | Enforcement Mechanism |
| :---- | :---- | :---- |
| **Search Latency (p50)** | `< 35 ms` | SQLite FTS5 index scans alongside pre-warmed vector memory maps; includes query embedding when the encoder is warm (cold start: exact-word results in \< 10 ms, semantic hits append). |
| **Search Latency (p95)** | `< 100 ms` | Strict 512d Matryoshka bounds, query time-budget cutoffs, and RRF union caps. |
| **Idle Process Memory** | `< 150 MB` | Main app hosts UI only; model inference isolates in dedicated XPC helper. |
| **Model Inactivity Unload** | `120 seconds` | Scheduled GCD timers terminate idle XPC inference services. |
| **Cold Launch to Hotkey** | `< 850 ms` | Lazy view instantiation, non-blocking DB init, background queue priming. |
| **Disk Overhead (50k files)** | `< 600 MB (measure: 512d int8 vectors alone are ~256 MB at 500k chunks)` | Matryoshka `int8` quantization, FTS5 prefix trims, WebP compression. |
| **Thumbnail LRU Footprint** | `< 500 MB` | Disk-backed cache clearing oldest WebP assets upon reaching threshold. |

## **6.4 Anti-Bloat Garbage Collector**

An internal maintenance daemon enforces zero storage waste:

* **APFS Clone Lifetimes:** Undo snapshots saved in `ledger_entries` auto-expire after 14 days (configurable up to 30 days). Expired clone files are purged via unlink(). Cleanup moves to Trash never create clones, so they never hold disk space.  
* **Thumbnail Eviction:** Previews are stored as WebP files (max 400px wide, 75% quality). When the cache directory exceeds 500 MB, the engine evicts items based on access time (LRU) until size reaches 400 MB.  
* **Database Maintenance:** When connected to AC power and idle for over 10 minutes, the engine executes `PRAGMA incremental_vacuum(1000)` and `PRAGMA wal_checkpoint(TRUNCATE)` to keep database file sizes compact. It runs only while the job queue is paused and the Command Bar is closed, with a busy timeout; if a search or indexing job holds the database, it skips this cycle rather than waiting, because wal\_checkpoint(TRUNCATE) blocks until readers finish.

# **7\. UI/UX Design System: Tactile Glass & Ledger Trust**

## **7.1 Visual & Materiality System**

The interface uses native Apple interface principles to reinforce safety, transparency, and tactile control without looking like a generic developer utility:

* **Materials & Surfaces:** Use `NSVisualEffectView` (`.hudWindow` / `.popover`) and SwiftUI `.ultraThinMaterial` for the Command Bar (`⌥Space`), bounded by a `0.5pt` hairline border (`Color.primary.opacity(0.14)`) and `14pt` corner radius that adapt cleanly between Light and Dark Mode.  
* **Typography & Hierarchy:** SF Pro Display for section headers, SF Pro Text for UI controls, and **SF Mono** strictly for file paths, content hashes, byte savings, and confidence scores. Apply `.monospacedDigit()` wherever byte counts, latencies, or percentages update.  
* **Semantic Color Restraint:** Keep the chrome neutral and calm; reserve color strictly for meaning—amber for paused/battery states, green for completed/reversible ledger actions, and red only for high-impact destructive confirmations.

## **7.2 Three-Stage UI Implementation Workflow**

5. **Stage 1 — Functional Keyboard-First Skeletons:** Build the Command Bar (`⌥Space`) and Main Window `NavigationSplitView` in native SwiftUI first, wiring full keyboard navigation (`↑`/`↓`, `Return`, `⌘Return`, `⌘C`, `Space`, `⌘Z`, `Esc`) before adding visual polish.  
6. **Stage 2 — Test Against Real Messy Data:** Stress-test every row, chip, and preview pane against 140-character filenames, portrait phone screenshots, corrupted/unreadable scanned receipts, and nested folder paths so truncation and layout edge cases are solved early.  
7. **Stage 3 — Four Signature Delight Moments:**  
   * Instant hybrid search paired with a live Quick Look pane that jumps directly to the matching PDF page or media timestamp.  
   * Plain-English rules morphing into interactive, editable Apple-style token chips (`[Source]`, `[Condition]`, `[Target]`, `[Rename]`) before auto-apply is enabled.  
   * Before-and-after diff tables for cleanup and file chores with clear byte savings and 1-click Undo.  
   * Subtle spatial motion and Force Touch trackpad haptics (`NSHapticFeedbackManager`) when executing or rewinding a batch in the Action Ledger.

# **8\. Autonomous Agent Build Guide (4 Sequential Milestones)**

Execute these milestones in strict order. Do not start the next milestone until all unit, integration, and safety tests for the current milestone pass.

## **8.1 Repository Layout**

```
LocalMacBrain/
├── Package.swift
├── App/                        # SwiftUI app entry, Surface 1 (CommandBar), Surface 3 (MainWindow)
│   ├── CommandBar/             # Floating Option-Space HUD, split Quick Look, ? Q&A, > Chores
│   ├── MainWindow/             # NavigationSplitView + 5 core sidebar views + dry-run diff sheets
│   └── SharedUI/               # Rule chips, origin badges, storage breakdown bar, haptic helpers
├── Engine/                     # Core Swift package: watcher, extractors, index, search, ledger, network
│   ├── NetworkGate/            # Single outbound network gate + static/runtime audit tests
│   ├── Ledger/                 # Append-only SQLite ledger + APFS clonefile + layered file relinking
│   ├── Watcher/                # FSEvents + 30-day recency scheduler + thermal/power/network/lid gates
│   ├── Extractors/             # Spotlight MDItem piggyback, PDFKit, Vision OCR, Speech, text/code
│   ├── Index/                  # GRDB (WAL + incremental auto_vacuum), FTS5, sqlite-vec (512d int8), RRF
│   └── GarbageCollector/       # WAL checkpoint/vacuum, 500 MB WebP LRU cache, 14-30d clone expiry
├── Models/                     # XPC inference service + ModelProvider adapters
│   ├── ModelProtocol/          # ModelProvider protocol, CFG/JSON schemas, memory budgets
│   ├── XPCInferenceService/    # Out-of-process model runner with 120-second idle unload
│   └── Embeddings/             # EmbeddingGemma 2 runner + text query encoder (pre-warmed) + int8
├── Actions/                    # Natural-language rule compiler, duplicate/stale scanner, deterministic chores
├── Evals/                      # Synthetic 500-file messy corpus + latency, recall, and safety benchmarks
└── Docs/                       # Architecture notes & decision records
```

## **8.2 Sequential Milestones & Verification Gates**

* **Milestone 1 — Repository, NetworkGate & Action Ledger Foundation:**  
  * Scaffold `Package.swift` and module targets (`App`, `Engine`, `Models`, `Actions`, `Evals`, `Docs`).  
  * Implement `NetworkGate` enforcing default-deny outbound traffic with explicit user-initiated allowances (web capture, model download, update check, authenticated LAN/Tailscale pairing) and an offline kill-switch. Add a CI test verifying unapproved outbound calls fail.  
  * Implement GRDB SQLite database (`WAL` mode, `PRAGMA auto_vacuum=INCREMENTAL` on creation), schema migrations, layered file identity tracking (bookmark \-\> inode \+ volume UUID \-\> path \-\> lazy SHA-256), same-volume APFS `clonefile` helper (with cross-volume copy/space-check fallback), and `ActionLedger` batch `undo(batchId:)`.  
  * **Gate:** `swift test` passes 100% of `NetworkGate`, file relinking, and batch undo tests.  
* **Milestone 2 — File Watcher, Extractors & Hybrid Search Index:**  
  * Build `FSEvents` watcher with folder-scoped bookmarks, default exclusions (`.git`, `node_modules`, `DerivedData`, `.build`, `target`), and a **30-day recency-first** job queue gated by `ProcessInfo.thermalState`, AC power, `NWPathMonitor`, and lid/clamshell state.  
  * Implement extractors: Spotlight metadata piggybacking (`kMDItemTextContent`, `kMDItemWhereFroms`), plain text/code, PDF (`PDFKit` with page offsets), images (`Vision` OCR), and audio/video (`AVFoundation` / `Apple Speech` with timestamps).  
  * Build the FTS5 lexical index (with the chunks\_ai / chunks\_ad / chunks\_au triggers from section 6.1), the sqlite-vec table (512d int8), and Reciprocal Rank Fusion (RRF), tested with fixture vectors until the real encoder arrives in Milestone 3\.  
  * **Gate: Eval harness indexes a messy test corpus; exact-word search p50 \< 10 ms; RRF and vector queries pass with fixture vectors; deleting a file removes its chunks, FTS rows and vectors; ejecting a test volume marks nothing as deleted.**  
* **Milestone 3 — XPC Inference Service & Surface 1 (Command Bar):**  
  * Implement `ModelProvider` and `com.localmacbrain.InferenceService` (XPC) with 120-second idle unload and pre-warm on ⌥Space, wiring Apple Foundation Models (`#available(macOS 26.0, *)`), `EmbeddingGemma 2`, and optional CFG-constrained local LLM adapters (`Qwen3.5-2B/4B` / `Gemma 4 E2B`).  
  * Build **Surface 1 (Command Bar)** with `⌥Space` global hotkey, split-pane layout, live `QLPreviewView` with deep PDF page / media timestamp jumps, `?` grounded Q\&A with chunk-resolved citations and abstention, `>` dry-run chore plans, and `⌘Z` ledger undo.  
  * **Gate: UI and integration tests confirm instant launch, keyboard navigation, Quick Look deep jumps, cited ? answers, and ⌘Z undo. Hybrid search with a warm encoder meets p50 \< 35 ms and p95 \< 100 ms end to end; a cold start shows exact-word results instantly; the main app stays under 150 MB idle.**  
* **Milestone 4 — Surface 3 (Main Window), Rules, Chores, PWA/MCP & Anti-Bloat GC:**  
  * Build **Surface 3 (Main Window)** `NavigationSplitView` with all 5 destinations (**Inbox**, **Screenshots**, **Cleanup & Duplicates**, **Rules & Chores**, **Activity, Storage & Settings**).  
  * Implement duplicate/near-duplicate/stale file detection (Trash-only), plain-English rules compiled to editable visual chips with Finder move-back feedback, and deterministic chores (`CoreImage`/`ImageIO`, `AVFoundation`/`ffmpeg`, `PDFKit`, batch rename, zip/unzip) behind dry-run plans.  
  * Wire the local `stdio` MCP server (`search_brain`, untrusted-tagged `get_active_context`, `remember_note`, approval-gated `propose_file_chore`, `get_file_diff`), the local Bonjour/Tailscale PWA \+ QR pairing, and the **Anti-Bloat Garbage Collector** (`500 MB` WebP LRU eviction, `14-30d` clone expiry, idle-on-power `incremental_vacuum` \+ `wal_checkpoint(TRUNCATE)`).  
  * **Gate:** End-to-end tests pass simulated crash recovery mid-index, 1,000-file batch undo, MCP scoping checks, and storage budget assertions.

# **9\. Copy-Paste Launch Prompt for an Autonomous Coding Agent**

```
Read Docs/PRD.md (product scope and acceptance criteria) and Docs/SPEC.md (this engineering spec, which wins on any technical detail), then build Local Mac Brain targeting macOS 15.0+ (with #available(macOS 26.0, *) gates for Apple Foundation Models) using Swift, SwiftUI, AppKit bridges, and GRDB (SQLite WAL with auto_vacuum=INCREMENTAL).
Scope is strictly Surface 1 (Command Bar, Option+Space, split Quick Look preview, ? grounded Q&A with deterministic citations, > dry-run file chores) and Surface 3 (Main Window NavigationSplitView with Inbox, Screenshots, Cleanup & Duplicates, Rules & Chores, and Activity/Storage/Settings). Do not build a standalone menu bar popover UI.

Enforce these invariants from commit 1:
1. All outbound network calls go through `NetworkGate` (default blocked; only user-initiated web captures, model downloads, update checks, and authenticated Bonjour/Tailscale phone access allowed when offline switch is off; CI test fails on unapproved outbound calls).
2. All file mutations go through `ActionLedger` (Trash-only deletes via FileManager.trashItem, layered bookmark -> inode+volumeUUID -> path -> lazy SHA-256 tracking, same-volume APFS clonefile snapshots only for content-modifying chores, and 1-click batch undo).
3. Exclude `.git`, `node_modules`, `DerivedData`, `.build`, and `target` by default; prioritize files from the last 30 days first; throttle or pause heavy work on battery, elevated thermal state, expensive network paths, or lid close.
4. Run heavy model inference in an isolated XPC service (`com.localmacbrain.InferenceService`) that unloads after 120 seconds idle (pre-warmed when ⌥Space opens; the main app never loads model weights), and include automated SQLite/WebP/clone garbage collection to prevent disk bloat.
5. Set PRAGMA foreign_keys=ON on every SQLite connection, create the chunks_ai / chunks_ad / chunks_au triggers exactly as written in Docs/SPEC.md section 6.1, and never mark files on an unmounted volume as deleted.

Work one milestone at a time (Milestones 1 through 4), write unit and integration tests for every module, and report exact test results and benchmark numbers before moving to the next milestone.
```

