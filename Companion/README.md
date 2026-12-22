# Dowse companion

The iOS and Android apps share one bundled sample library. Use **Explore sample library** to try Search, Ask, Inbox, Settings, and the read-only file viewer. Pairing screens are present. A live Mac pairing service and sync transport are pending.

## Build

- iOS 18 or newer. Run `xcodegen generate --spec Companion/iOS/project.yml` from the repository root and open `Companion/iOS/DowseCompanion.xcodeproj`. Select the `DowseCompanion` scheme. Configure the app and extension for the same App Group before running on a device.
- Android 9 or newer. From `Companion/Android` run `./gradlew :app:assembleDebug` with an Android SDK containing API 36 and a JDK 17 installation. Install `app/build/outputs/apk/debug/app-debug.apk`.

## Try the sample

1. Search for **lease** or tap **Lease renewal**. The file opens at page 4.
2. Ask **When is my lease renewal deadline?** and open citation **[1]**. Try an unsupported question to see the closest files.
3. Add a note or share a file to Dowse. The local queue survives relaunch. Items display **Queued until connected**.
4. Open a file’s action menu to copy, export, or share it. **Move or Trash** shows **Confirm on your Mac**.
5. Use **Preview offline state** in Settings to inspect the offline indicator.

iOS uses VisionKit scanning, Photos Picker, PDFKit, and AVKit. The Share extension stages items in the App Group and the foreground app imports them into its queue. Android uses camera and photo picker contracts, PdfRenderer, the system document picker, and Android Share. Camera and recording availability depend on the device and its permissions.

## Design references

- Compact result rows and visible context for keyboard actions. [Raycast](https://refero.design/styles/41e57a6c-c054-4b57-814b-2eb963e4077a)
- System type and a single quiet brand accent around everyday utilities. [Things](https://refero.design/styles/6d2868f9-17f2-4011-87c6-fc3d60a7a307)
- Gold connects the match in the result to evidence in the document. [Readwise](https://refero.design/styles/9ac1d116-0743-490c-acae-0feb6c3d2785)
- Dense, scannable document results and visible active filtering. [Craft search](https://refero.design/screens/60b4b8a7-757f-43a1-b81e-215da4c9628d), [Dropbox search flow](https://refero.design/flows/2465)
- A dedicated QR capture state with a clear route back to pairing. [WhatsApp scanner flow](https://refero.design/flows/12607)
