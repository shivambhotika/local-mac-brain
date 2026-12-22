# Decisions and open questions

Log each open question or decision here with a date, the question, the options, and what was decided.

| Date | Question | Decision |
| --- | --- | --- |
| 2026-12-09 | How can GRDB create the required sqlite-vec `vec0` table when Apple SQLite cannot load extensions? | Use the pinned `grdb-vector` integration at commit `69f32e30a48cadb6121d45de6fe33b8ae9903a5b`, which combines the already-specified GRDB and sqlite-vec dependencies in a custom SQLite build. Pin a commit because the upstream repository has no release tags. **Superseded by the vendoring decision below.** |
| 2026-12-09 | How can GRDB create the required sqlite-vec `vec0` table when Apple SQLite cannot load extensions? | Vendor `grdb-vector` at pinned commit `69f32e30a48cadb6121d45de6fe33b8ae9903a5b` into `Vendor/grdb-vector` and depend on it by local path, so the build never depends on network access or upstream availability. |
| 2026-12-09 | What exactly does the vendored copy contain? | Only the build-required payload: the package manifest, the root MIT LICENSE (grdb-vector, copyright Otocolobus Sp. z o. o.), `Sources/GRDBCustom/GRDB` (GRDB 7.10.0, MIT, copyright Gwendal Roue, license at `Sources/GRDBCustom/LICENSE`), and `Sources/GRDBCustom/Sources/SQLiteExtensions` (SQLite amalgamation, public domain; sqlite-vec v0.1.7, dual MIT/Apache-2.0, copyright Alex Garcia, licenses at `LICENSE-MIT.sqlite-vec` / `LICENSE-APACHE.sqlite-vec`). Trimmed from the upstream checkout: its `.git` (~253 MB), the unused duplicate `Sources/GRDB` tree (~132 MB, not referenced by the package manifest), and upstream tests/docs/Xcode projects. No upstream source file was modified. |
| 2026-12-09 | Vendored GRDB/sqlite emit compiler warnings (Swift 6.3 Sendable warnings in GRDB, MIN/MAX macro ambiguity and availability warnings in the sqlite amalgamation). How do we keep the required zero-warning build? | Suppress warnings at the target level in the vendored manifest only (`-w` for the C amalgamation target, `-suppress-warnings` for the GRDB Swift target). These are upstream third-party issues; patching the amalgamation would diverge from the pinned upstream and is worse. This is the only deviation from the pristine vendored sources, confined to `Vendor/grdb-vector/Package.swift`. |
| 2026-12-09 | Should automatic (non-user-initiated) update checks be able to pass NetworkGate? | Yes. Added `NetworkRequestContext.automaticUpdateChecksEnabled`, valid only for the `updateCheck` purpose and still blocked by the global kill switch. It represents the user-visible 'automatic update checks' setting being on. All other purposes still require explicit user initiation or an approved paired-device session. |
| 2026-12-09 | How can a half-finished batch always be undone if the throwing API never returns its batch ID? | Every failure after batch creation is wrapped in `LedgerError.batchOperationFailed(batchID:operation:underlying:)`, which carries the batch ID as a string. Validation errors before batch creation are unchanged because no batch exists yet. |
| 2026-12-09 | Can the static network audit distinguish local vs remote URLs for `String(contentsOf:)` / `Data(contentsOf:)`? | No, not reliably. Both initializers silently accept remote URLs, so the audit bans them outright in production sources outside `NetworkGate.swift` (tests are exempt). The audit also covers URLSession/NSURLConnection, Network.framework (import Network, NWConnection, NWListener, NWBrowser, NWEndpoint, NWPath, NWHostEndpoint), CFNetwork/CFStream/CFHTTPMessage/CFSocket, and BSD socket calls (socket/connect/sendto/recvfrom). |
| 2026-12-09 | Trash-crash recovery scans the Trash by inode. Can tests scan the real `~/.Trash`? | No: `~/.Trash` is protected by macOS privacy controls (TCC) and the scan is not testable in a plain test runner. `ActionLedger` therefore accepts a `trashScanRootOverride` (production default remains `~/.Trash`); crash-recovery tests use a simulated Trash inside the temporary workspace, which also keeps tests from touching anything outside temporary directories. The production app will need the appropriate file-access permission for real crash recovery, and multi-volume `.Trashes` lookup is deferred to a later milestone. |

## Milestone 2 decisions (Dec 2026)

### Rename
- Product renamed to Dowse throughout user-facing surfaces; package name, bundle ID
  `com.dowsemac.Dowse`, docs and README updated. Repo folder stays `local-mac-brain`
  per PRODUCT_DECISIONS §1.

### Phase A bug-fix notes (addenda)
- Completion flushing: mid-batch failures now flush buffered completion entries before
  rethrowing. Discovered because the same-file-twice trash test lost its first
  completion when `captureFileIdentity` threw outside the per-file do/catch.
- Registration performance: security-scoped bookmark creation was the dominant cost
  in bulk registration (~0.5 ms per file) and `upsertVolume` ran per file instead of
  per volume. Bookmarks are now created lazily (they remain a matching layer when
  present), volumes are upserted once per batch, matching is bulk in-memory with two
  indexed queries, and stat(2) replaces per-file resourceValues. 10k files register
  in well under 2 s. Creation-date comparisons use 1 ms tolerance because stat
  birthtimes and resourceValues round differently through SQLite REALs.
- DMG tests (APFS volumes via hdiutil) verify same-volume `.dowse-snapshots` and
  external-volume trash/undo; they silently skip if hdiutil is unavailable.

### Phase C packaging
- XcodeGen (2.46.0, already installed) generates `Dowse.xcodeproj` from `project.yml`.
  The app target compiles the same `App/` sources as the SPM executable and links the
  SPM package products, so `swift build`/`swift test` remain the CI source of truth
  and xcodebuild produces the shippable bundle. `xcodebuild` BUILD SUCCEEDED.
- Ad-hoc signing (`CODE_SIGN_IDENTITY: "-"")`) until the Developer ID account exists,
  per PRODUCT_DECISIONS §4. LSUIElement = true: Dowse is a menu bar agent.
- The icon is rasterised from `Docs/design/icon.svg` with qlmanage/sips into the full
  macOS asset catalog; the menu bar glyph is a monochrome template rendering of the
  gold line and dot at 18 pt.
- PRODUCT_DECISIONS §4 mentions XcodeGen under "Milestone 3" while DEVIN_PROMPT_M2 and
  BUGS.md bug 12 put it in Milestone 2; the M2 prompt is the direct instruction, so
  XcodeGen landed here.

### Phase D screens
- All views live in the SPM `AppUI` library target so CI compiles them and tests can
  exercise them; `DesignSystem` is a separate target with the §2/§3/§9 tokens.
- `Docs/design/rendered/` holds REAL window captures of every screen in light and
  dark, produced by the fixture capture pipeline: the app launches with
  `-fixtureMode YES -fixtureScreen all -fixtureOutputDir <path>`, builds fixture
  data in a temporary folder, presents each real window/panel/sheet (appearance
  forced per window, so ONE launch produces both light and dark) and captures it
  compositor-level through ScreenCaptureKit. Offscreen ImageRenderer rendering was
  abandoned because it cannot produce materials, split-view sidebars or attached
  sheets. The `DowseUITests` XCTest target drives the same pipeline on the macOS
  CI runner, launching the app through LaunchServices (`open`) so it is its own
  TCC responsible process — direct spawning inherits the parent's TCC context and
  XCUIApplication.launch() blocks indefinitely waiting for a capturing app to idle.
- Capture engines: the pipeline has two, and the choice is deliberate. The DEFAULT
  renders the real on-screen window's own view hierarchy (cacheDisplay) — it needs
  no permission of any kind, never prompts, cannot hang, and works identically on a
  developer machine and a CI runner; layout, sidebars, rows and sheet contents are
  genuine. Attached sheets are separate windows, so in this engine the undo sheet is
  captured as its own window rather than composited over the parent, and material
  blending (compositor work) renders flat. The OPT-IN engine (`-fixtureCaptureEngine
  sck`) captures compositor-level through ScreenCaptureKit — materials and vibrancy
  exactly as the user sees them — but requires Screen Capture permission for the
  responsible process, and because the build is ad-hoc signed the cdhash changes on
  every rebuild, so macOS re-prompts after each build. SCK is therefore used ONLY
  to produce the committed canonical renders in Docs/design/rendered/ on a machine
  where permission has been granted; automated runs (including the UI test locally
  and on CI) never touch it. When SCK is in use, every call is raced against a
  timeout because TCC denial is silent: the completion handlers never fire at all.
  TCC context explains earlier pipeline behaviour: a directly spawned process
  inherits its parent's TCC responsibility, and XCUIApplication.launch() blocks
  indefinitely waiting for a capturing app to idle — the UI test therefore spawns
  the binary directly and manages the process lifecycle itself.
- The fixture pipeline is compiled out of Release builds entirely: `FixtureCapture`
  and all launch-argument handling are wrapped in `#if DEBUG` (the Xcode project
  defines the DEBUG compilation condition for the Debug configuration only, and SPM
  does the same), so a Release binary ignores `-fixtureMode` and runs as the normal
  app. `DowseUITests.testReleaseBuildIgnoresFixtureMode` verifies this against a
  Release-configured build, which CI produces ahead of the UI test step.

- Command Bar warm-open is MEASURED, not structural: the fixture pipeline presents
  and dismisses the panel repeatedly, timing each warm open with OSLog signpost
  instrumentation, and writes the median to `warm-open.txt` in the capture output
  directory. Measured 118 ms median over 10 samples on the development machine
  (Apple Silicon), inside the 150 ms budget.
- Lexical search returns in <50 ms on a 50k-file index (test `lexicalSearchIsFastOnLargeIndex`).
- First run is presented as a sheet over the main window until `hasCompletedFirstRun`
  is set; hotkey conflict detection uses Carbon registration failure and falls back
  to ⌃⌥Space, with the full conflict UI in FirstRunView.
- Ask mode (`?`) and Do mode (`>`) currently render the mode chip and shell; retrieval
  and dry-run execution are Milestone 3 features (models/indexer), so those views are
  structural placeholders wired for mode switching only.

## Milestone 3 — eval harness findings (fusion, fixture embeddings, BM25)

**BM25 length normalization is a real retrieval hazard for chunked corpora.** Short chunks matching few terms can outrank long chunks matching all terms under OR semantics (probed directly in FTSProbeTests). Fix: AND-then-OR cascade in lexical search — AND leg ranks first, OR backfills. Note FTS5 treats space-separated quoted strings as a phrase, not AND — the explicit `AND` operator is required.

**Fixture embeddings must mimic real embedding invariants or they measure nothing.** The first deterministic embedder saturated Int8 lanes (distance ratio 1.0 between token-sharing and disjoint texts — zero discrimination); the second unnormalized version measured vector length rather than similarity (sharing texts scored FARTHER than disjoint, ratio 1.05). Final design: SHA-256-derived lane positions, magnitude accumulation, L2-normalize before int8 quantize — ratio 0.70, matching how real embedding models behave. Regression-protected by VectorDistanceProbeTests.

**The eval quality gates run lexical-only on purpose** (`includeVectorLeg: false` in EvalRunner). Even with a discriminating fixture embedder, hash-collision noise in 512 dimensions cannot emulate semantic proximity, and RRF noise from a meaningless leg only destroyed lexical precision (salted top-5 dropped 1.0 → 0.73 with the leg on). The leg's plumbing (vec0 KNN, RRF fusion, graceful degradation) is unit-tested separately; semantic quality measurement is deferred to the real-model integration, which is exactly when it becomes measurable. This is a measurement-honesty decision, not a fusion-design verdict: RRF(k=60) equal-weight remains the production design per SPEC 6.1.

**Corpus salt uniqueness matters.** Salts wrapping mod 997 made "unique" tokens repeat across ~6 documents — queries were genuinely ambiguous and the harness was measuring corpus ambiguity, not retrieval. Fixed so salt tokens are truly unique; the salted/unsalted split is reported separately in eval output.

**Evals/ is excluded from the production-source static audits** (file mutation, network) — it is a test harness that never ships; corpus generation inherently writes and deletes files inside its own temp root.

Gate numbers at eval scale (committing state): search top-5 0.935 (salted 1.0, unsalted 0.70), ask cite 1.0 / abstain 1.0 / zero uncited violations, do correct-plan 0.933 / zero out-of-scope. 115/115 tests.
