# Dowse design

Dowse is a keyboard-first Mac utility for finding, understanding, and organizing local files. The companion puts search, evidence, and capture within reach on a phone. The Mac owns the index, the original files, and the decision to change them.

This guide describes the native UI at implementation commit `5c51e93`. [PRODUCT.md](PRODUCT.md) defines the broader product requirements. The current companion builds use a bundled sample library and a local Inbox queue. Live Mac-to-phone pairing, search, and sync are pending.

- [Mac UI captures](design/native-ui/Dowse-Mac-Preview.jpg)
- [iOS and Android UI captures](design/native-ui/Dowse-Mobile-Preview.jpg)
- [Original Mac concept boards and icon](design/)

## 1. What the interface should make easy

| Job | First action | What has to be visible before the user proceeds |
| --- | --- | --- |
| Find a file from a fragment of memory | Open the command bar and type the fragment. | Filename, document excerpt, location such as a PDF page or timestamp, and enough path context to distinguish similar results. |
| Check an answer in the source | Prefix the question with `?` on the Mac or choose **Ask** on the phone. | A short answer and a direct route back to the evidence. When the available evidence falls short, say so and offer the closest files. |
| Tidy a folder or run a chore | Open **Cleanup**, create a **Rule**, or prefix a command with `>`. | The affected paths, the destination or Trash outcome, and any warnings available to the preview. The next action commits the reviewed batch. |
| Collect something on the phone | Open **Inbox** or share an item from another app. | The queue state and whether the item has reached the Mac. The preview builds show **Queued until connected** for locally saved items. |
| Audit or reverse activity | Open **History** or the relevant Settings pane. | The batch or call, its status, and meaningful recovery options at the point where a decision is needed. |

The UI puts evidence next to the claim or action it supports. A file row carries a page badge, an answer carries a citation, and a file change carries an itemized preview. Use short verbs and report what actually happened. Status uses a label alongside an icon or color so it can be read in light mode, dark mode, and by assistive technology.

## 2. Shared visual language

### Brand, color, and typography

The existing Dowse icon uses a gold line ending at a point on a graphite field. Use the supplied mark on the Mac menu bar, app icons, and the mobile pairing entrance. The source artwork is [icon.svg](design/icon.svg).

| Role | Treatment |
| --- | --- |
| Ore | `#C99A2E` in light appearance and `#E5B84B` in dark appearance are the brand anchors. Use a darker light-mode ink for small text. The Mac's accessible Ore text is `#9A5B0B` in light mode. iOS and Android use their own foreground and container pairs for readable contrast. |
| Active evidence | Apply Ore to matches, citation and location chips, the active cleanup border, and mode or filter selection. Keep document surfaces and supporting chrome neutral. |
| Status | Green marks positive state such as a ready undo or an allowed request. Amber marks a pause, suggestion, or conflict. Red marks blocking and destructive actions. Each usage carries a text label. |
| Surfaces | Mac uses graphite `#0B0B0D`, light canvas `#F5F5F7`, system materials, and hairlines. iOS uses semantic grouped backgrounds. Android uses Material 3 surfaces with a fixed Dowse color scheme in system light and dark appearance. |
| Type | System SF on Apple platforms and Material typography on Android. Reserve monospace for paths, sizes, timestamps, keycaps, and fixed-format citation or fingerprint metadata. |
| Evidence preview | Give the real file or sample artifact the reading area. Keep the matched text available as a separate, selectable excerpt near the preview. |

Use the same interaction hierarchy across platforms. The Mac favors dense lists and shortcuts. iOS uses SwiftUI navigation and a system tab bar. Android uses a Material top app bar, navigation bar, chips, dialogs, and platform back navigation.

### Accessibility and motion

- The command bar has focusable result rows, keyboard shortcuts, label-bearing actions, and a fixed result-row height. Space previews a focused row, so space still works while entering a query.
- The floating panel uses a 120 ms fade in and 80 ms fade out. Its controller bypasses the fade when Reduce Motion is enabled. The SwiftUI surface switches to a solid panel when Reduce Transparency is enabled.
- iOS uses semantic text styles, Dynamic Type, accessibility labels, and light haptics for key interactions. Long text and filter chips have scroll paths. The file viewer receives the current text-size setting when it opens.
- Android uses native Compose semantics, system font scaling, content descriptions for icon actions, and Material touch controls. The Android back action returns from a file to the originating tab and retains the search or answer.
- Keyboard-only completion, VoiceOver, TalkBack, reduced motion, and extreme font-size checks are part of the release test matrix. The verification record below lists the checks already exercised.

## 3. Mac

### Command bar

The floating AppKit `NSPanel` has a 16 pt corner radius and a nominal size of **760 × 500 pt**. Opening a split preview expands it to **1,100 pt** wide. It is centered horizontally, with its top placed near the upper fifth of the usable display when space permits. The search layout has a 60 pt input region, 44 pt result rows, and a 40 pt footer.

| Mode | Entry | Response and recovery |
| --- | --- | --- |
| **Search** | Type without a prefix. Filter with tokens such as `kind:pdf`, `in:Downloads`, or date phrases. | The first pass uses the local lexical index with filters applied. Chunk matches can then augment the results, with semantic ranking when enabled and available. Results use **Best match**, **Files**, and **Screenshots** groups as applicable. The same filter constraints apply to filter-only queries. A blank query explains the three modes. A miss suggests shortening the query or removing a filter. |
| **Ask** | Type `?` and a question, then submit. | Show retrieval progress, a cited answer, or an abstention. An answer sentence links to assembled source rows. Selecting a source opens the split preview using its known page or timestamp. An abstention offers the closest available files when the index has candidates. |
| **Do** | Type `>` and a chore, then choose **Preview**. The **Move to…** action can also start a move dry run. | Render the resolved rows, output path, file count, any size estimate, and available warnings. **Run Chore** executes the staged plan. **Cancel** discards the preview. An error offers a reason or supported examples. A completed action reports its status and offers undo through the ledger. |

The preview uses PDFKit for a known PDF page, AVKit for a known media timestamp, and Quick Look for other supported files. Opening the file in its default application and revealing it in Finder are separate actions. Exact line scrolling in externally opened documents is outside the verified behavior.

| Shortcut | Action |
| --- | --- |
| `⌥Space` or `⌃⌥Space` | Open the command bar. The selected preset persists. The menu-bar glyph remains available when both shortcuts are occupied. |
| `↑` / `↓` | Change the selected result. |
| `↵` / `⌘↵` | Open the selected result or reveal it in Finder. In Do, review the proposed plan before using Return to run it. |
| `→` or Space on a focused result | Open or toggle the preview. |
| `⌘K` | Open the action popover. Type to fuzzy-filter **Open**, **Show in Finder**, **Quick Look**, **Copy path**, **Ask about this file**, **Move to…**, and **Move to Trash**. |
| `⌘M` / `⌘⌫` | Choose a move destination and preview it, or show a Trash confirmation. |
| `⌘Z` | Open the undo review for an eligible recent batch. |
| `Esc` | Close the current action surface or command bar. |

### Main window

The main window uses `NavigationSplitView` with a 220 pt sidebar and a nominal minimum of **900 × 560 pt**. **Inbox** is the starting destination. **Watching** lists configured folders and marks unavailable drives as unplugged. The persistent footer carries indexed count and any indexing or pause state.

| Destination | Layout and interaction |
| --- | --- |
| **Inbox** | A drop target and native **Add Files…** and **Add Folder…** pickers. The copy explains that indexing reads the selected files in place. The watched folder list distinguishes **Watching** and **Unplugged**. |
| **Library** | Separate list and preview panes with **All**, **Screenshots**, **PDFs**, **Images**, **Code**, and **Docs** filters. Rows show filename, indexed snippet, and size. **Copy Extracted Text** reads the selected file's stored text chunks in order. |
| **Cleanup** | Four categories cover exact duplicates, near-duplicate suggestions, old installers, and old screenshots. The active category has an Ore border. Selection starts empty. Near-duplicates have individual selection and no bulk **Select All**. **Review Trash…** shows the paths and total size before **Move to Trash**. A successful batch shows an **Undo** strip that opens the same review used by History. |
| **Rules** | A natural-language draft resolves into editable **Source**, **Kind**, **Contains**, and **Destination** chips around a **Move files** action. The deterministic parser supplies quick edits and **Compile Rule** can use the available fallback. Saved rules can be edited or removed. **Dry Run** queries the local index, displays the affected files, and exposes **Apply with Undo**. The destination must be available when preparing the dry run. |
| **History** | **File Actions** shows batches by time, file count, and undo status. **MCP Agent Calls** shows a separate read-only audit of tool names, summaries, and timestamps while that tab is visible. |

### Undo and trust states

The app routes user-facing moves, chores, and Trash operations through `ActionLedger`. The undo sheet is a native attached review. It distinguishes the number of ready entries, conflict choices, and unavailable files. Its count reflects the actions the chosen resolutions will perform.

| State | UI and decision |
| --- | --- |
| **Ready** | Group entries by a ready count. Restore them through the ledger. |
| **Name taken** | Default to **Keep both**. The sheet also offers **Replace** and **Leave it**. The default gives the restored file a distinct name. Replacing is an explicit choice. |
| **Edited since** | Default to **Keep edits**. For a content change the alternate action is **Replace with snapshot**. For an edited output created by a chore, the alternate action is **Move edited copy to Trash**. |
| **Can't undo now** | Show the unavailable file and the ledger's reason. If part of the batch fails, report restored and failed counts and preserve the route back through History. |

Folder disconnection, power and thermal throttling, missing model assets, index progress, and partial file-operation failures have separate UI states. The app falls back to keyword retrieval or cited extraction as appropriate. iCloud placeholder files are handled by the engine's exclusions. Show a preview or size estimate only for the data the system actually has.

### First run and Settings

1. **Choose folders to search.** Present Downloads, Desktop, and Documents, allow custom folders, and show the chosen paths. The final action persists the selected folders and starts indexing.
2. **Intelligence & privacy.** Show the local cited-answer runtime and the optional semantic ranking setting. Explain the no-download path when the system embedding is present. New Mac installs start with **Network off**.
3. **Open Dowse from anywhere.** Show the registered keyboard shortcut, offer the other preset, and explain the menu-bar fallback when registration is blocked. The user can search while indexing completes.

| Settings tab | Content |
| --- | --- |
| **Folders** | Watched paths, add and remove controls, rescan, default exclusions, and indexing status. |
| **AI & Models** | Available on-device runtimes, optional model manifest status, and the idle unload policy. |
| **Shortcuts** | Active preset and registration feedback. |
| **Agents** | Local server path and JSON, explicit Claude Code and Cursor install actions, tool inventory, and recent calls. |
| **Storage** | The sizes of index, snapshots, thumbnail cache, and models, with an explicit cache maintenance action. |
| **Network** | The persisted **Network off** control and the request audit, with time, purpose, host, outcome, and bytes. |
| **Phone** | Explains the companion and presents the unavailable pairing-service state in this build. |

## 4. Companion apps

Both phone apps use the same six bundled files in [Companion/Fixtures](../Companion/Fixtures/), covering multi-page PDFs, a screenshot with an extracted excerpt, a text document, and a narrated audio clip. The lease flow provides a quick cross-platform check. Searching **lease** opens page 4. Asking **When is my lease renewal deadline?** returns the bundled excerpt and a citation to that page.

| Surface | Common behavior | iOS | Android |
| --- | --- | --- | --- |
| **Pairing** | **Scan QR Code**, **Enter 6-digit code**, and **Explore sample library**. Explain camera unavailability and address-validation failures. Pairing attempts show their unavailable state in this build. | SwiftUI sheet with VisionKit QR capture on supported hardware. | Material dialog and the Android camera with local QR decoding. |
| **Search** | Status above query input, filter chips, useful starting searches, recent files, and explicit no-match state. Each populated row has a file-kind icon, title, snippet, locator, path, and modified date. The sample uses local token matching. | SwiftUI navigation, horizontal filter scroll, and tappable file rows. | Material filter and suggestion chips, IME Search action, saved state on return. |
| **Ask** | A question entry, loading state, source-backed sample answer and citation, or an abstention with up to three close files. Sample answers use predefined supported intents and excerpts. Follow-up input submits a new request against the sample corpus. | Citations open in-app through the SwiftUI answer. | A tappable citation chip opens the document and back navigation returns to the answer. |
| **Inbox** | Add via document capture, photo, link or note, voice recording, or a file picker. The local queue persists through relaunch. Capture and import failures have user feedback. | VisionKit document scanner, Photos Picker, AVAudioRecorder, Files picker, and the **Send to Dowse Inbox** Share extension. | System camera contract and PDF capture, Android Photo Picker, MediaRecorder, Storage Access Framework, and a Share intent with an explicit queue confirmation. |
| **Settings** | Connection identity, connection type, fingerprint availability, privacy status, cache preference preview, and leave-demo confirmation. **Preview offline state** displays the offline status using the on-device sample. | Grouped SwiftUI list. | Material settings sections and switches. |
| **File preview** | Header with file title and a menu for **Copy Snippet**, **Copy Extracted Text**, **Save Copy to Files**, and **Share**. A bottom evidence strip keeps the citation location in view. **Move or Trash** displays **Confirm on your Mac**. | Full-screen presentation with PDFKit, AVKit, and native file export and share controls. | `PdfRenderer` with page controls and pan/zoom, system document export and share controls, and native media playback. |

### Local intake, privacy, and navigation

- The sample indicator visibly identifies bundled data. The offline preview is a UI state and the sample remains accessible. Certificate fingerprint and real connection type require a paired Mac.
- iOS stores captures in the app's Documents queue. The Share extension receives one supported item, stages it in the App Group, and the foreground app imports completed entries. Entry IDs guard against duplicate imports. Its current size limit is 24 MB. A device build requires the host and extension to share a correctly provisioned App Group.
- Android stores copied payloads in app-private storage. The intake confirmation precedes copying. Queue metadata is written atomically, and the viewer uses read grants for shared copies.
- Returning from a file should leave the user in the context they came from. The evidence excerpt remains part of the viewer even if the user navigates to a different PDF page after opening it.
- Camera and recording flows depend on hardware and permissions. The companion does not currently implement a live Mac session, a pinned connection handshake, a transfer receipt, or a production offline preview cache. Those states belong to the companion service integration and device release checks.

## 5. Source and build map

| Area | Owner |
| --- | --- |
| Mac app, app state, Rules, Cleanup, Library, History, and Settings wiring | [App](../App/) |
| Mac panel, reusable preview, undo sheet, first run, and window shell | [AppUI](../AppUI/) |
| Mac colors, timing, and shared buttons | [DesignSystem](../DesignSystem/) |
| Local indexing, retrieval, model routing, and action execution | [Engine](../Engine/) |
| iOS host and Share extension | [Companion/iOS](../Companion/iOS/) |
| Android host, Compose UI, and intake | [Companion/Android](../Companion/Android/) |
| Shared example data | [Companion/Fixtures](../Companion/Fixtures/) |

Local preview packages are kept under `outputs/dowse-native-ui/` in this checkout and are Git-ignored. The screenshot sheets are tracked with [the design assets](design/native-ui/).

| Platform | Local preview | Rebuild |
| --- | --- | --- |
| macOS 15+ on Apple Silicon | `Dowse-Mac-Preview.zip`, with an ad hoc signature and bundled `dowse-mcp`. | Run `xcodegen generate` and build the `Dowse` scheme in Xcode for the Mac. Build the MCP executable with `swift build --product dowse-mcp`. |
| iOS 18+ Simulator on Apple Silicon | `Dowse-iOS-Simulator.zip`. | Run `xcodegen generate --spec Companion/iOS/project.yml` and build the `DowseCompanion` scheme for an iOS simulator. After unpacking the preview, `xcrun simctl install booted Dowse.app` installs it in a booted simulator. |
| Android 9+ | `Dowse-Android-Debug.apk`. | With JDK 17 and Android SDK API 36, run `./gradlew :app:assembleDebug` from `Companion/Android`. Install the preview via `adb install -r Dowse-Android-Debug.apk`. |

See [the companion README](../Companion/README.md) for the sample flow and device setup. Apple device signing and distribution packaging are outside these preview archives.

## 6. Verification and open checks

| Area | Evidence from the native UI build |
| --- | --- |
| **Packages** | All three targets built. Archive integrity and expected contents checked. The signatures of the two Apple bundles were checked before packaging. |
| **Mac UI** | Rendered fixtures in light and dark, including command bar, actions, main view, undo, onboarding, and Network settings. The view-rendered captures approximate material translucency. Confirmed lexical results against the fixture index. |
| **Mac tests** | The selected lexical speed, highlight, filter, and network-boundary tests passed. The existing mutation audit flagged the unchanged configuration write in `MCPInstaller.swift` and cache removal in `StorageMaintenance.swift`. This was a five-check targeted run, with four passes and one failure. |
| **iOS** | Rendered pairing, Search, Ask, Inbox, Settings, and the file viewer on the iPhone simulator. Compiled and embedded the Share extension. Device entitlement behavior, camera and microphone capture, and fully exercised Share intake remain physical-device checks. |
| **Android** | Ran emulator interactions from pairing demo through filtering, page 4 preview, Mac-only mutation message, Ask citation jump, and tab state restoration. Confirmed shared text entered the local queue and remained after relaunch. Camera and microphone capture were outside that emulator check. |
| **Release checks pending** | Connect a real Mac session, verify local transport and session lifecycle, exercise capture and share on physical devices, and run a full keyboard and assistive-technology pass. |

## 7. Reference decisions

- **Raycast** informed the density of the floating panel, hairlines, and shortcut affordances. Dowse uses its own typography, palette, brand, and specialized evidence layout. [Refero style](https://refero.design/styles/41e57a6c-c054-4b57-814b-2eb963e4077a)
- **Things** informed native proportions and the restrained use of the existing app mark at pairing. [Refero style](https://refero.design/styles/6d2868f9-17f2-4011-87c6-fc3d60a7a307)
- **Readwise** informed the link between a gold search highlight and a highlight on the evidence itself. [Refero style](https://refero.design/styles/9ac1d116-0743-490c-acae-0feb6c3d2785)
- **Craft and Dropbox** informed readable file groups and visible type-filter state. Dowse applies the short list of filters directly to results. [Craft Search](https://refero.design/screens/60b4b8a7-757f-43a1-b81e-215da4c9628d), [Dropbox filter flow](https://refero.design/flows/2465)
- **WhatsApp** informed the dedicated QR scanner entry and a clear exit to pairing. [QR scanner flow](https://refero.design/flows/12607)
- **Shopify's file review** informed the itemized review before the final file action. Dowse keeps Trash and ledger recovery visible. [File review flow](https://refero.design/flows/5406)
