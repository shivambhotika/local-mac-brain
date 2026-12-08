# Local Mac Brain — PRD v2

Dec 9, 2026 · Shivam Bhotika

This PRD sets product scope and acceptance criteria; the engineering spec (`Docs/SPEC.md`, also kept as a [Google Doc](https://docs.google.com/document/d/1olkFxi-riaJS5WI3r9ALPl0UZitfY7DSHvqW1k44lmY/edit)) holds the technical detail and wins on any technical conflict.

## Summary

Local Mac Brain is a free, open-source, native Mac app that finds anything on your Mac, keeps it tidy and does file chores safely, all on-device, with no server and no running cost. It works as a quiet background service with two windows on top: a Command Bar (⌥Space) and a Main Window.

**Problem.** Mac users juggle 6–8 tools to manage files, and the AI ones either send data to the cloud or charge a subscription. Fenn bundles much of this but is closed source and costs $249 one-time or $9/month.

**What it replaces**

| Job | Tools used today | Local Mac Brain |
| --- | --- | --- |
| Find a file | Spotlight, Fenn, Fylo, Huduko | Hybrid search: exact words + meaning, inside documents, images, audio, video |
| Screenshots | Screenshot managers, TextSniper | Every screenshot read, labelled and searchable |
| Save things | mymind, bookmarks | One Inbox for links, clips, images and voice notes |
| Clean up | Gemini 2, disk cleaners | Duplicates, near-duplicates, stale and large files, to Trash |
| Keep folders tidy | Hazel, Sparkle | Plain-English rules shown as editable chips, with dry runs |
| File chores | HandBrake, ImageOptim, PDF tools | Convert, compress, merge, rename by typing, with a preview |
| Ask your documents | Pasting into ChatGPT | Answers with citations to the page or timestamp, or "not found" |
| Context for AI tools | Copy-paste | Local MCP server for Claude Code, Cursor, Codex, OpenCode |

**Targets at 6 months (set by us, not benchmarks):** 5,000 weekly active Macs, zero reports of lost files, 2,000+ GitHub stars, 40% 30-day retention among users who finish onboarding.

## Scope and non-goals

Version 1 ships two windows plus two headless connections, on macOS 15+ with Apple Foundation Models used on macOS 26+.

| In v1 | What it is |
| --- | --- |
| Surface 1: Command Bar | ⌥Space panel: search, `?` questions with citations, `>` file chores with dry runs |
| Surface 3: Main Window | Inbox, Screenshots, Cleanup & Duplicates, Rules & Chores, Activity / Storage / Settings |
| MCP server | Local stdio only; lets AI coding tools search and propose chores |
| Phone web app | Served by the Mac over home Wi-Fi or the user's Tailscale; search, preview, download, share back |

**Not in v1:** a menu bar popover, a native iOS app, lid-close or Bluetooth triggers, MCP over HTTP, live voice dictation, cloud sync, Windows, team features, and any default download of a large (20 GB-class) model.

## Principles

A feature that breaks one of these does not ship.

1. **Local by default.** Network use is limited to four named, visible cases: user-started web captures, model downloads, update checks and paired phone access. One switch blocks all four.
2. **Free to run.** No backend, no API keys. Users pay nothing; the only builder cost is the optional $99/year Apple Developer account.
3. **Never lose a file.** Every change is previewed, logged in the Action Ledger and undoable. Deletes go to Trash. Only granted folders are touched.
4. **Quiet substrate, not another app.** A background engine with two windows on top. It works alongside Hazel, Raycast and Alfred, and never touches code folders (`.git`, `node_modules`, `DerivedData`, `.build`, `target`).
5. **Native and light.** Swift, SwiftUI and AppKit. The main app holds no model weights and stays under 150 MB idle; models run in a separate service that unloads when idle.
6. **Open source.** Public code so anyone can verify the privacy claims.

## Users and core jobs

One interface serves three levels of user; each finds value without needing the next level's features.

| User | Needs | Where they live in the app |
| --- | --- | --- |
| Everyday Mac user | Find buried files, clear duplicates, feel safe | ⌥Space search, the first-run "messiest files" card, one-click cleanup with undo |
| Power user | Rules, receipt and document reading, phone capture | Rules & Chores, Inbox, phone web app, Shortcuts and Raycast |
| AI / systems engineer | Context for coding agents, provable privacy, low resource use | MCP server, network switch, storage and memory monitor |

**Top five jobs, in priority order:**

1. Find a file by describing it, not by its name.
2. Never lose a screenshot again.
3. Keep Downloads and Desktop clean without thinking about it.
4. Do a file chore (convert, compress, merge, rename) by typing what you want.
5. Ask a question across your files and get an answer that points to the source.

## How it works

One engine inside the app does the work, the models run in a separate process, and every file change passes through the Action Ledger.

```text
 v1 surfaces
 +--------------+  +--------------+  +--------------+  +---------------+
 | Command Bar  |  | Main Window  |  | MCP server   |  | Phone web app |
 | ⌥Space ? >   |  | 5 views      |  | local stdio  |  | served by Mac |
 +--------------+  +--------------+  +--------------+  +---------------+
                          |  queries and commands
                          v
 +---------------------------------------------------+      +-------------------+
 | Engine, inside the app (no model weights)         |      | Inference service |
 |  [Ingest] --------> [Memory] <-------- [Act]      | <--> | separate process  |
 |  file watcher       FTS5 + vectors     rules,     |      | warms on ⌥Space   |
 |  text, OCR, speech  Action Ledger      chores,    |      +-------------------+
 |                     (undo)             dry runs   |        embed, label, plan
 +---------------------------------------------------+
        ^ file changes                    | approved changes
        |                                 v
 +-------------------------------------------------------------+
 | Your granted folders and drives                              |
 | deletes go to Trash · an ejected drive is never "deleted"    |
 +-------------------------------------------------------------+
```

Files flow in from granted folders, are read and indexed into Memory, and Act changes them only through the ledger, so every change can be undone. The full schema, file-identity rules and sync triggers are in section 6 of `Docs/SPEC.md`.

## Model tiers and hardware

The app works with no downloads at all and gets better with each optional tier; nothing larger than about 2.5 GB is ever downloaded by default.

| Tier | Model | Download | What it adds |
| --- | --- | --- | --- |
| 0 | Apple Foundation Models + Apple Speech (macOS 26+) | None | Labels, rule parsing, short `?` answers, transcription |
| 1 (default) | [EmbeddingGemma 2](https://huggingface.co/google/embeddinggemma-2), 512-dim int8 | ~865 MB | Search by meaning across text, images, audio, video |
| 2 (optional) | Qwen3.5 2B/4B or Gemma 4 E2B, 4-bit | ~1.4–2.5 GB | Reliable chore plans and rule compiling in a fixed JSON format |
| 3 (power users) | Any local GGUF or MLX file the user points to | User's choice | Stronger `?` answers |

**How models run**

- All inference runs in one XPC service, separate from the app, which unloads after 120 seconds idle.
- Pressing ⌥Space pre-warms that service, so the query model is usually loaded by the time typing ends.
- Exact-word results never wait for a model: they show in under 10 ms. Without Tier 1, search is exact-word only.
- Every `?` answer cites its sources or says "not found in indexed files".

**Before bundling:** confirm each model's licence on its page (all listed are Apache-2.0 per launch coverage) and measure EmbeddingGemma 2's real memory use.

## Experience

The Command Bar is for doing things in seconds; the Main Window is for reviewing, organising and managing.

**Command Bar (⌥Space)**

- A translucent panel with results on the left and a live Quick Look preview on the right that jumps to the matching PDF page or audio/video timestamp.
- Three modes: no prefix = search; `?` = ask, with citations or "not found"; `>` = file chore, shown as a dry-run table before anything runs.
- Results carry a source badge (website, app, external drive) and the matched snippet.
- Keys: arrows move, Return opens or runs the plan, Cmd-Return reveals in Finder, Space opens Quick Look, Cmd-C copies the path or matched text, Esc closes. Cmd-Z undoes typing while there is text, otherwise reverts the last batch with a confirmation toast.

**Main Window (five views)**

| View | What the user does there |
| --- | --- |
| Inbox | Review saved links, clips, images and voice notes from the Share menu, the capture shortcut or the phone |
| Screenshots | Browse a gallery with searchable text, filter by the app they came from, copy text, accept rename suggestions |
| Cleanup & Duplicates | Review exact and near-duplicates (with a diff), stale installers, large files; send to Trash with one undo |
| Rules & Chores | Type a rule in plain English, see it turn into editable chips (source, condition, target, rename, auto-apply), run chores with dry runs |
| Activity, Storage & Settings | Undo history, storage use by index, cache and models, network switch, model tiers, MCP setup, phone pairing |

**Four signature moments** the product is judged on:

1. Search that jumps straight to the right page or timestamp in the preview.
2. A plain-English rule turning into editable chips.
3. A before-and-after table for cleanup and chores showing bytes saved, with one-click undo.
4. A subtle haptic tap when a batch runs or is undone.

**Design rules:** native materials, SF Pro for text and SF Mono only for paths, hashes and numbers, neutral chrome, and colour only for meaning (amber = paused, green = done and reversible, red = destructive confirmation).

## Milestones

Four milestones, built strictly in order; the next starts only when every check in the current one passes. These match section 8 of `Docs/SPEC.md`.

### Milestone 1 — Foundation: network gate, database, undo

The safety layer exists before anything touches a file.

- [ ] Swift package with App, Engine, Models, Actions, Evals and Docs targets; CI builds and runs tests.
- [ ] Every outbound connection goes through `NetworkGate`; a CI test fails on any other connection.
- [ ] Database created with WAL, `auto_vacuum=INCREMENTAL` and `foreign_keys=ON`; schema matches spec section 6.1, including the `volumes` table and the three `chunks` triggers.
- [ ] File identity: bookmark, then inode + volume, then path, then lazy SHA-256; an atomic save (new inode, same path) keeps the same file record.
- [ ] Action Ledger: moves undo by moving back; content-changing chores clone first (full copy off APFS); deletes go to Trash; a 1,000-file batch undoes in one call.

### Milestone 2 — Watcher, extractors, exact-word search

The Mac gets indexed quickly and quietly.

- [ ] Folder watcher skips code folders and indexes the last 30 days first.
- [ ] Work pauses on battery, high heat, expensive networks and lid close, within 10 seconds.
- [ ] Extractors: Spotlight metadata first, then text and code, PDF with page numbers, image text (Vision), audio and video with timestamps.
- [ ] Exact-word search p50 under 10 ms on the test corpus; vector table and rank fusion pass tests with fixture vectors.
- [ ] Deleting a file removes its chunks, search rows and vectors; ejecting a test drive marks nothing as deleted.
- [ ] Killing the app mid-index loses nothing and resumes.

### Milestone 3 — Inference service and Command Bar

The first surface people use every day.

- [ ] XPC inference service with 120-second unload and pre-warm on ⌥Space; Tier 0, 1 and 2 adapters behind one `ModelProvider` interface.
- [ ] Command Bar with search, `?` and `>` modes, live Quick Look with page and timestamp jumps, full keyboard control and Cmd-Z undo.
- [ ] Hybrid search with a warm model: p50 under 35 ms, p95 under 100 ms end to end; cold start shows exact-word results at once.
- [ ] Main app under 150 MB idle; cold launch to a working hotkey under 850 ms.
- [ ] On the 200-query test set, the right file is in the top 5 at least 85% of the time; `?` answers cite the right file and page 90% of the time and say "not found" instead of guessing.

### Milestone 4 — Main Window, rules, chores, MCP, phone, cleanup

Everything else in v1 scope.

- [ ] Main Window with all five views.
- [ ] Duplicate, near-duplicate and stale detection; Trash only; near-duplicates are always suggestions.
- [ ] Plain-English rules become editable chips; 90% of a 100-rule test set compiles correctly; moving a file back in Finder counts as a correction.
- [ ] Chores (images, video, audio, PDF, rename, zip) always show a plan with file count, output location and size before running.
- [ ] MCP server: one-click install for Claude Code and Cursor; clients can't read outside scoped folders; `get_active_context` is off by default and labels output as untrusted.
- [ ] Phone web app: QR pairing, search in under 1 s on home Wi-Fi and under 2 s over Tailscale, revocable tokens.
- [ ] Storage cleanup: thumbnails capped at 500 MB, clones expire after 14 days, database maintenance runs only when idle on power and skips if busy.

## Budgets and quality bar

Every budget is checked by an automated test or benchmark; a pull request that breaks one does not merge.

| Measure | Budget |
| --- | --- |
| Exact-word search | p50 < 10 ms |
| Hybrid search, model warm | p50 < 35 ms, p95 < 100 ms end to end |
| Main app memory, idle | < 150 MB (no model weights) |
| Cold launch to working hotkey | < 850 ms |
| Model unload after idle | 120 seconds |
| Index on disk, 50k files | < 600 MB (to be measured) |
| Thumbnail cache | < 500 MB |
| Background CPU while indexing history | < 15% |

**Quality bar**

- A fixed test corpus in the repo: 500 messy files (screenshots, receipts, PDFs, decks, audio, video, code), 200 search queries with expected results, 100 rules and 100 questions.
- Every pull request runs the evals; a drop of more than 2 points on any score blocks the merge.
- UI is stress-tested against 140-character filenames, portrait phone screenshots, unreadable scans and deeply nested paths.
- Full keyboard control, VoiceOver labels and Dynamic Type in every view.

## Zero-cost distribution

There is no backend; the only recurring cost is the optional Apple Developer account at $99/year.

| Need | Free option |
| --- | --- |
| Code, issues, CI | GitHub public repo and Actions |
| Downloads | GitHub Releases |
| Install | Homebrew cask |
| Auto-updates | Sparkle framework, appcast on GitHub Pages (counts as an allowed "update check") |
| Website and docs | GitHub Pages |
| Model files | Users download directly from Hugging Face |
| Phone access | The user's own Mac, plus Tailscale's free personal plan |
| Support | GitHub Discussions |

**The $99 decision.** Without it, macOS warns that the app is from an unverified developer. Run the beta through Homebrew without it; buy it before the public launch.

## Risks and open questions

The biggest risk is scope: each milestone must ship and be used before the next one starts.

| Risk | Mitigation |
| --- | --- |
| A bug moves or loses files | Ledger-only writes, Trash-only deletes, dry runs, undo tests in Milestone 1 |
| Indexing drains battery or heats the Mac | Power, heat and lid gates; CPU budget enforced in benchmarks |
| First semantic search after idle feels slow | Exact-word results show instantly; the model pre-warms on ⌥Space |
| EmbeddingGemma 2 uses more memory than expected | Measure in Milestone 3; fall back to a smaller embedding model behind `ModelProvider` |
| Apple ships similar search in macOS | Go deeper on cleanup, chores, undo, MCP and phone access |
| A coding agent drifts from the spec | Milestone gates, invariants in the launch prompt, review each pull request on real messy folders |

**Open questions**

- Final product name and domain.
- MIT or Apache-2.0 (or both) for the code.
- Whether clipboard history ships in v1 or stays an opt-in module.

**Watch list:** [Fenn](https://www.usefenn.com/) (closest full package, $249), [DigUp](https://github.com/ARahim3/DigUp) (free search by meaning), [Fylo](https://usefylo.com/), [Hob](https://www.hob.chat/), [Sparkle](https://makeitsparkle.co/), [Hazel](https://www.noodlesoft.com/).

## Building it with Devin

Run one Devin session per milestone on Devin's macOS machines, and review each pull request on your own Mac before starting the next. Devin's [macOS sessions](https://docs.devin.ai/onboard-devin/environment/macos-support) come with Xcode preinstalled and cost the same as Linux sessions. The launch prompt is in `DEVIN_PROMPT.md` at the repo root.

**Review rule.** Before merging anything that writes files, run the build on a copy of a real messy folder and try to break undo.
