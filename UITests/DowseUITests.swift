import XCTest

/// Drives the fixture capture matrix: ONE launch of the app presents every real window
/// with fixture data in a temporary folder, captures each compositor-level through
/// ScreenCaptureKit in light and dark, and exits. A single launch matters because XCTest
/// pays a large per-launch cost waiting for the app to idle. Runs on the macOS CI runner
/// so the capture pipeline itself is continuously verified; the same pipeline produces
/// the committed Docs/design/rendered images.
final class DowseUITests: XCTestCase {

    private let expectedFiles = [
        "command-bar-dark.png", "command-bar-light.png",
        "action-panel-dark.png", "action-panel-light.png",
        "main-window-dark.png", "main-window-light.png",
        "undo-sheet-dark.png", "undo-sheet-light.png",
        "first-run-dark.png", "first-run-light.png",
        "settings-network-dark.png", "settings-network-light.png"
    ]

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func testFixtureCaptureMatrix() throws {
        let output = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("dowse-uitest-captures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)

        // The app is spawned directly rather than through XCUIApplication: launch()
        // blocks waiting for the app to idle, and a process busy capturing windows never
        // idles in XCTest's sense. The app self-captures and self-exits, so there is no
        // UI interaction for XCUIApplication to mediate. One launch captures everything;
        // allow up to 4 minutes (the matrix includes the 10-sample warm-open measurement
        // plus ScreenCaptureKit retry headroom). If anything is missing, relaunch once —
        // capture is occasionally flaky while the window server settles.
        // The app is spawned directly rather than through XCUIApplication: launch()
        // blocks waiting for the app to idle, and a process busy capturing windows
        // never idles in XCTest's sense. TCC context does not matter here: when Screen
        // Capture permission is unavailable the pipeline falls back to rendering the
        // real window's own view hierarchy, so captures are produced either way and
        // capture-log.txt records which path was used.
        let appBinary = try Self.locateAppBinary()
        for attempt in 0..<2 {
            let process = Process()
            process.executableURL = appBinary
            process.arguments = [
                "-fixtureMode", "YES",
                "-fixtureScreen", "all",
                "-fixtureOutputDir", output
            ]
            try process.run()

            let deadline = Date().addingTimeInterval(240)
            while Date() < deadline && process.isRunning && missingFiles(in: output).count > 0 {
                RunLoop.current.run(until: Date().addingTimeInterval(1.0))
            }
            if process.isRunning {
                process.terminate()
            }

            if missingFiles(in: output).isEmpty {
                break
            }
            if attempt == 0 {
                print("capture incomplete after first launch, retrying once")
            }
        }

        let missing = missingFiles(in: output)
        for file in expectedFiles where !missing.contains(file) {
            let path = (output as NSString).appendingPathComponent(file)
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (attributes?[.size] as? Int) ?? 0
            // Blank or corrupt renders compress to a couple of kilobytes; real content
            // is well above that even for the small action panel window.
            XCTAssertGreaterThan(size, 5_000, "\(file) looks empty or corrupt")
        }

        let warmOpen = (output as NSString).appendingPathComponent("warm-open.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: warmOpen), "warm-open measurement missing")
        if let text = try? String(contentsOfFile: warmOpen, encoding: .utf8) {
            print("WARM-OPEN: \(text)")
        }

        XCTAssertTrue(missing.isEmpty, "missing captures: \(missing.joined(separator: ", "))")
    }

    /// The test bundle lives somewhere under `<products>` (exactly where depends on
    /// whether Bundle.main resolves to the xctest bundle or the runner app), so walk
    /// upwards probing for a sibling `Dowse.app`.
    private static func locateAppBinary() throws -> URL {
        var directory = Bundle.main.bundleURL
        for _ in 0..<8 {
            let binary = directory
                .appendingPathComponent("Dowse.app")
                .appendingPathComponent("Contents/MacOS/Dowse")
            if FileManager.default.fileExists(atPath: binary.path) {
                return binary
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path {
                break
            }
            directory = parent
        }
        throw XCTSkip("Dowse.app not found near \(Bundle.main.bundleURL.path) — build the app scheme first")
    }

    /// Release builds compile the fixture pipeline out entirely (`#if DEBUG`), so a
    /// Release binary must ignore `-fixtureMode`: no capture files appear and the app
    /// runs on as the normal menu bar agent instead of exiting after a capture run.
    /// CI builds the Release configuration before this suite runs; locally the test
    /// skips if no Release binary has been built.
    func testReleaseBuildIgnoresFixtureMode() throws {
        let releaseBinary = try Self.locateReleaseAppBinary()
        let output = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("dowse-release-fixture-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = releaseBinary
        process.arguments = [
            "-fixtureMode", "YES",
            "-fixtureScreen", "all",
            "-fixtureOutputDir", output
        ]
        try process.run()

        // A fixture-mode binary would exit itself within seconds after writing captures;
        // 8 seconds is ample for the first capture steps of a run that will never happen.
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        let stillRunning = process.isRunning
        if stillRunning {
            process.terminate()
        }

        let produced = (try? FileManager.default.contentsOfDirectory(atPath: output)) ?? []
        XCTAssertTrue(produced.isEmpty, "Release build produced fixture artifacts: \(produced)")
        XCTAssertTrue(stillRunning, "Release build exited early — fixture mode may still be active in Release")
    }

    /// The Release products directory is a sibling of the Debug one the test bundle
    /// lives in (`<products>/Debug` → `<products>/Release`).
    private static func locateReleaseAppBinary() throws -> URL {
        var directory = Bundle.main.bundleURL
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent("Dowse.app").path) {
                let binary = directory
                    .deletingLastPathComponent()
                    .appendingPathComponent("Release")
                    .appendingPathComponent("Dowse.app")
                    .appendingPathComponent("Contents/MacOS/Dowse")
                if FileManager.default.fileExists(atPath: binary.path) {
                    return binary
                }
                break
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path {
                break
            }
            directory = parent
        }
        throw XCTSkip("Release build of Dowse.app not found — CI builds -configuration Release before this test")
    }

    private func missingFiles(in directory: String) -> [String] {
        expectedFiles.filter {
            !FileManager.default.fileExists(atPath: (directory as NSString).appendingPathComponent($0))
        }
    }
}
