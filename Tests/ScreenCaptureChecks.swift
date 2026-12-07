import AppKit

private actor DeferredSelection: SelectedTextReading {
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<CapturedText, Error>] = [:]
    var count: Int { nextID }

    func read(pid: pid_t, fallbackAnchor: CGRect, primaryTop: CGFloat) async throws -> CapturedText {
        let id = nextID
        nextID += 1
        // Deliberately ignore cancellation to exercise the coordinator's stale-response guard.
        return try await withCheckedThrowingContinuation { pending[id] = $0 }
    }

    func complete(_ id: Int, text: String) {
        pending.removeValue(forKey: id)?.resume(returning: CapturedText(text: text, source: .selection,
            anchor: CGRect(x: 20, y: 20, width: 40, height: 20)))
    }
}

@MainActor
private final class FixtureRegion: ScreenRegionSelecting {
    var region: ScreenRegion?
    func select() async throws -> ScreenRegion? { region }
    func cancel() {}
}

private struct FixtureImage: ScreenImageCapturing {
    func capture(_ region: ScreenRegion) async throws -> CGImage {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }
}

private actor DeferredOCR: ScreenTextRecognizing {
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<String, Error>] = [:]
    var count: Int { nextID }
    func recognize(_ image: CGImage) async throws -> String {
        let id = nextID
        nextID += 1
        return try await withCheckedThrowingContinuation { pending[id] = $0 }
    }
    func complete(_ id: Int, text: String) { pending.removeValue(forKey: id)?.resume(returning: text) }
}

@main
private struct ScreenCaptureChecks {
    static func rejects(_ expected: CaptureError, _ operation: () throws -> String) {
        do { _ = try operation(); preconditionFailure("expected capture error") }
        catch { precondition(error.localizedDescription == expected.localizedDescription) }
    }

    static func waitForRequests(_ count: Int, in fixture: DeferredSelection) async {
        for _ in 0..<200 {
            if await fixture.count >= count { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        preconditionFailure("selection request did not start")
    }

    @MainActor
    static func settle() async {
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    @MainActor
    static func main() async throws {
        let whitespace = try CaptureText.normalize(" \n hello\t world \r\n", emptyError: .noSelection)
        let chinese = try CaptureText.normalize("中文\n短语", emptyError: .noText)
        let punctuation = try CaptureText.normalize("don't re-enter", emptyError: .noText)
        let boundary = try CaptureText.normalize(String(repeating: "a", count: 255), emptyError: .noText)
        precondition(whitespace == "hello world")
        precondition(chinese == "中文 短语")
        precondition(punctuation == "don't re-enter")
        precondition(boundary.count == 255)
        rejects(.tooLong) { try CaptureText.normalize(String(repeating: "a", count: 256), emptyError: .noText) }
        let sentence = try CaptureText.normalize(" first line \r\n second line ", emptyError: .noText, maximumCount: 4000, preserveLines: true)
        precondition(sentence == "first line\nsecond line")
        let aiBoundary = try CaptureText.normalize(String(repeating: "中", count: 4000), emptyError: .noText, maximumCount: 4000, preserveLines: true)
        precondition(aiBoundary.count == 4000)
        rejects(.tooLong) { try CaptureText.normalize(String(repeating: "a", count: 4001), emptyError: .noText, maximumCount: 4000, preserveLines: true) }
        rejects(.noText) { try CaptureText.normalize(" \t\n", emptyError: .noText) }
        rejects(.noSelection) { try CaptureText.normalize("", emptyError: .noSelection) }

        let rects = [CGRect(x: -1400, y: 30, width: 80, height: 30),
                     CGRect(x: 40, y: 1100, width: 80, height: 30),
                     CGRect(x: 40, y: -600, width: 80, height: 30)]
        for rect in rects {
            let quartz = CaptureGeometry.quartzRect(rect, primaryTop: 900)
            precondition(CaptureGeometry.quartzRect(quartz, primaryTop: 900) == rect)
            let visible = CGRect(x: rect.minX - 200, y: rect.minY - 100, width: 1000, height: 700)
            for size in [CGSize(width: 440, height: 440), CGSize(width: 640, height: 440)] {
                let origin = CaptureGeometry.panelOrigin(size: size, anchor: rect, visible: visible)
                precondition(visible.insetBy(dx: 8, dy: 8).contains(CGRect(origin: origin, size: size)))
            }
        }

        // 验证相对源单词方位的锁边生长：在下方时锁顶边向下延展，在上方时锁底边向上延展，始终不遮挡源单词
        let screenVisible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let upperWord = CGRect(x: 300, y: 680, width: 80, height: 24)
        let compactBelow = CaptureGeometry.placedOrigin(
            size: CGSize(width: 480, height: 100), anchor: upperWord, visible: screenVisible, hover: true)
        precondition(compactBelow.placement == .below)
        let compactBelowFrame = CGRect(origin: compactBelow.origin, size: CGSize(width: 480, height: 100))
        let grownBelow = CaptureGeometry.resizedFrame(
            current: compactBelowFrame, targetHeight: 340, anchor: upperWord,
            placement: compactBelow.placement, visible: screenVisible, hover: true)
        precondition(grownBelow.placement == .below && grownBelow.frame.maxY == compactBelowFrame.maxY
                     && !grownBelow.frame.intersects(upperWord),
                     "below-word resize must keep top edge fixed and grow downward")

        let lowerWord = CGRect(x: 300, y: 80, width: 80, height: 24)
        let compactAbove = CaptureGeometry.placedOrigin(
            size: CGSize(width: 480, height: 100), anchor: lowerWord, visible: screenVisible, hover: true)
        precondition(compactAbove.placement == .above)
        let compactAboveFrame = CGRect(origin: compactAbove.origin, size: CGSize(width: 480, height: 100))
        let grownAbove = CaptureGeometry.resizedFrame(
            current: compactAboveFrame, targetHeight: 340, anchor: lowerWord,
            placement: compactAbove.placement, visible: screenVisible, hover: true)
        precondition(grownAbove.placement == .above && grownAbove.frame.minY == compactAboveFrame.minY
                     && !grownAbove.frame.intersects(lowerWord),
                     "above-word resize must keep bottom edge fixed and grow upward without covering the word")

        let midLowWord = CGRect(x: 300, y: 200, width: 80, height: 24)
        let startBelow = CaptureGeometry.placedOrigin(
            size: CGSize(width: 480, height: 100), anchor: midLowWord, visible: screenVisible, hover: true)
        precondition(startBelow.placement == .below)
        let flippedAbove = CaptureGeometry.resizedFrame(
            current: CGRect(origin: startBelow.origin, size: CGSize(width: 480, height: 100)),
            targetHeight: 360, anchor: midLowWord, placement: startBelow.placement, visible: screenVisible, hover: true)
        precondition(flippedAbove.placement == .above && !flippedAbove.frame.intersects(midLowWord),
                     "overflowing below-word resize must flip above cleanly when room exists")

        let centerWord = CGRect(x: 700, y: 450, width: 80, height: 24)
        let tallSide = CaptureGeometry.resizedFrame(
            current: CGRect(x: 700, y: 342, width: 480, height: 100),
            targetHeight: 500, anchor: centerWord, placement: .below, visible: screenVisible, hover: true)
        precondition(screenVisible.insetBy(dx: 8, dy: 8).contains(tallSide.frame) && !tallSide.frame.intersects(centerWord),
                     "tall hover card near vertical center must step aside instead of covering the word")

        let suite = "com.touchany.odict.capture-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "KeyboardShortcuts_toggleDictionary")
        LegacyPreferencesMigration.copyMissing(from: [
            "apiURL": "https://legacy.example", "didWelcome": true,
            "recentWords": (0..<30).map { "word\($0)" },
            "KeyboardShortcuts_toggleDictionary": "legacy-shortcut", "apiKey": "dummy-must-not-copy"
        ], to: defaults)
        precondition(defaults.object(forKey: "apiURL") == nil)
        precondition(defaults.object(forKey: "KeyboardShortcuts_toggleDictionary") as? Bool == false)
        precondition(defaults.bool(forKey: "didWelcome"))
        precondition(defaults.stringArray(forKey: "recentWords")?.count == 20)
        precondition(defaults.object(forKey: "apiKey") == nil)
        defaults.removeObject(forKey: "KeyboardShortcuts_toggleDictionary")
        LegacyPreferencesMigration.copyMissing(from: ["KeyboardShortcuts_toggleDictionary": false], to: defaults)
        precondition(defaults.object(forKey: "KeyboardShortcuts_toggleDictionary") as? Bool == false)

        let fixture = DeferredSelection()
        var prompts = 0
        var failures = 0
        let denied = CaptureCoordinator(selectedText: fixture, accessibilityAllowed: { false }, screenAllowed: { false },
            requestAccessibility: { prompts += 1 }, requestScreen: { prompts += 1 })
        denied.onFailure = { _, _ in failures += 1 }
        let anchor = CGRect(x: 50, y: 50, width: 1, height: 1)
        let pid = ProcessInfo.processInfo.processIdentifier + 1
        denied.takeSelection(pid: pid, anchor: anchor, primaryTop: 900)
        precondition(prompts == 1 && failures == 1)
        denied.takeScreenshot(anchor: anchor)
        precondition(prompts == 2 && failures == 2)
        let deniedRequests = await fixture.count
        precondition(deniedRequests == 0, "permission failures must not read content")

        var results: [String] = []
        let coordinator = CaptureCoordinator(selectedText: fixture, accessibilityAllowed: { true }, screenAllowed: { false },
            requestAccessibility: { preconditionFailure("unexpected permission request") }, requestScreen: {})
        coordinator.onResult = { results.append($0.text) }
        coordinator.takeSelection(pid: pid, anchor: anchor, primaryTop: 900)
        await waitForRequests(1, in: fixture)
        coordinator.takeSelection(pid: pid, anchor: anchor, primaryTop: 900)
        await waitForRequests(2, in: fixture)
        await fixture.complete(1, text: "new")
        await settle()
        precondition(results == ["new"])
        await fixture.complete(0, text: "old")
        await settle()
        precondition(results == ["new"], "old response must not replace the latest result")
        coordinator.takeSelection(pid: pid, anchor: anchor, primaryTop: 900)
        await waitForRequests(3, in: fixture)
        coordinator.cancel()
        await fixture.complete(2, text: "cancelled")
        await settle()
        precondition(results == ["new"], "cancelled capture must not deliver a result")

        // Exercise the complete screenshot pipeline using a 1-pixel generated
        // image and deferred OCR; no display, Vision or permission API is called.
        let region = FixtureRegion()
        let ocr = DeferredOCR()
        var cancelled = 0
        var recognizing = 0
        let screenshot = CaptureCoordinator(selectedText: fixture, accessibilityAllowed: { true }, screenAllowed: { true },
            requestAccessibility: {}, requestScreen: {}, selection: region,
            screenImage: FixtureImage(), screenText: ocr)
        screenshot.onResult = { results.append($0.text) }
        screenshot.onCancelled = { cancelled += 1 }
        screenshot.onRecognizing = { _ in recognizing += 1 }
        screenshot.takeScreenshot(anchor: anchor)
        await settle()
        precondition(cancelled == 1 && results == ["new"] && !screenshot.isRunning,
                     "cancelled selection must not start OCR or lookup")
        region.region = ScreenRegion(rect: anchor, displayID: 0,
            screenFrame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 1, primaryTop: 100)
        for id in 0..<2 {
            screenshot.takeScreenshot(anchor: anchor)
            for _ in 0..<200 {
                if await ocr.count == id + 1 { break }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            let requests = await ocr.count
            precondition(requests == id + 1 && screenshot.phase == .recognizingText)
            if id == 0 { screenshot.cancel() }
            await ocr.complete(id, text: id == 0 ? "stale-ocr" : "image-word")
            await settle()
            precondition(results == (id == 0 ? ["new"] : ["new", "image-word"]))
        }
        precondition(recognizing == 2 && !screenshot.isRunning && screenshot.phase == .idle)
        print("Screen capture logic checks passed (no screen capture, OCR, permissions or network used).")
    }
}
