import CoreGraphics
import FastyCore
import FastyPlatform
import Foundation
import Synchronization
import Testing

/// A screen whose changes a test writes down as the capturer would: regions where the picture
/// differed between two frames, each with its time.
final class ScriptedScreen: ScreenSource, @unchecked Sendable {
    private let log = Mutex<[ChangedRegion]>([])
    let running = Mutex(true)
    /// One frame in which these regions differed from the frame before.
    func frame(_ rects: [CGRect]) {
        let now = MonoInstant.now
        log.withLock { $0.append(contentsOf: rects.map { ChangedRegion(rect: $0, at: now) }) }
    }
    func start(displayID: UInt32?) async throws {}
    func stop() async {}
    var isRunning: Bool { get async { running.withLock { $0 } } }
    func latestInfo() async -> FrameInfo? { nil }
    func changes(since: MonoInstant) async -> [ChangedRegion] { log.withLock { $0.filter { $0.at > since } } }
    func encodeLatest(region: CGRect?, fit: CGSize, format: ImageFormat) async throws -> EncodedImage { throw CancellationError() }
    func setExclusions(bundleIDs: Set<String>) async throws {}
}

/// A picture of a 960x600 display at one pixel per point, as BGRA bytes: grey, with rectangles
/// painted on it.
struct Canvas {
    static let frame = CGRect(x: 0, y: 0, width: 960, height: 600)
    let w = 960, h = 600
    var bytes: [UInt8]
    init(grey: UInt8 = 200) { bytes = [UInt8](repeating: grey, count: 960 * 600 * 4) }
    mutating func paint(_ r: CGRect, _ value: UInt8) {
        for y in max(0, Int(r.minY))..<min(h, Int(r.maxY)) {
            for x in max(0, Int(r.minX))..<min(w, Int(r.maxX)) {
                let o = (y * w + x) * 4
                bytes[o] = value; bytes[o + 1] = value; bytes[o + 2] = value
            }
        }
    }
    var grid: ScreenGrid {
        bytes.withUnsafeBufferPointer { ScreenGrid.sample(bgra: $0.baseAddress!, width: w, height: h, bytesPerRow: w * 4, frame: Self.frame) }
    }
    func picture(of region: CGRect, pointer: CGPoint? = nil) -> PictureSnapshot? {
        bytes.withUnsafeBufferPointer {
            PictureSnapshot.sample(bgra: $0.baseAddress!, width: w, height: h, bytesPerRow: w * 4, displayFrame: Self.frame, region: region, pointer: pointer)
        }
    }
}

@Suite("One change signal, checked against the pictures (SECOND_RUN_PLAN A1)")
struct ScreenChangeRuleTests {
    @Test("Two frames with the same picture are no change, whatever anyone says changed")
    func theSamePictureIsNoChange() {
        // The comparison takes two pictures and nothing else: there is no way to tell it that
        // "the whole display changed" (what the system reported on every frame of the first
        // real session).
        let a = Canvas(), b = Canvas()
        #expect(ScreenChange.regions(from: a.grid, to: b.grid).isEmpty)
    }

    @Test("A part that changed is found where it is")
    func aChangedPartIsFoundWhereItIs() {
        let a = Canvas()
        var b = Canvas()
        let panel = CGRect(x: 300, y: 200, width: 200, height: 120)
        b.paint(panel, 40)
        let found = ScreenChange.regions(from: a.grid, to: b.grid)
        #expect(found.count == 1)
        // The box of the cells it touches: the panel, to within one cell (10 points here).
        if let r = found.first {
            #expect(r.insetBy(dx: -0.5, dy: -0.5).contains(panel))
            #expect(r.width <= panel.width + 20 && r.height <= panel.height + 20)
        }
    }

    @Test("Two parts that do not touch are two regions")
    func twoPartsTwoRegions() {
        let a = Canvas()
        var b = Canvas()
        b.paint(CGRect(x: 100, y: 100, width: 60, height: 60), 40)
        b.paint(CGRect(x: 700, y: 400, width: 60, height: 60), 40)
        #expect(ScreenChange.regions(from: a.grid, to: b.grid).count == 2)
    }

    @Test("The pointer and Fasty's own windows are left out by where they are")
    func thePointerAndFastysWindowsAreLeftOut() {
        let a = Canvas()
        var b = Canvas()
        // The pointer drawn at a new place, and Fasty's panel animating at the right edge.
        b.paint(CGRect(x: 500, y: 300, width: 14, height: 20), 0)
        let panel = CGRect(x: 760, y: 0, width: 200, height: 300)
        b.paint(panel.insetBy(dx: 20, dy: 20), 90)
        #expect(!ScreenChange.regions(from: a.grid, to: b.grid).isEmpty)
        let kept = ScreenChange.regions(from: a.grid, to: b.grid, ignoring: [ScreenChange.pointerBox(CGPoint(x: 500, y: 300)), panel])
        #expect(kept.isEmpty)
        // A real change beside them is still seen.
        b.paint(CGRect(x: 100, y: 400, width: 300, height: 100), 40)
        #expect(ScreenChange.regions(from: a.grid, to: b.grid, ignoring: [ScreenChange.pointerBox(CGPoint(x: 500, y: 300)), panel]).count == 1)
    }

    @Test("A frame in very many pieces stays a short list that still covers them")
    func manyPiecesStayAShortList() {
        let a = Canvas()
        var b = Canvas()
        for i in 0..<40 { b.paint(CGRect(x: 10 + (i % 10) * 90, y: 10 + (i / 10) * 140, width: 12, height: 12), 20) }
        let found = ScreenChange.regions(from: a.grid, to: b.grid)
        #expect(found.count <= ScreenChange.maxRegions + 1)
        #expect(found.contains { $0.contains(CGPoint(x: 826, y: 436)) })
    }

    @Test("A text cursor or a spinner is a change, but does not keep a window from being still")
    func smallChangesDoNotDisturbStillness() {
        let caret = CGRect(x: 400, y: 300, width: 10, height: 20)
        let page = CGRect(x: 100, y: 100, width: 800, height: 400)
        let window = CGRect(x: 0, y: 0, width: 960, height: 600)
        #expect(!ScreenChange.disturbs([caret], area: window))
        #expect(ScreenChange.disturbs([caret, page], area: window))
        // Outside the window it is not the window's change.
        #expect(!ScreenChange.disturbs([page], area: CGRect(x: 0, y: 520, width: 960, height: 80)))
        #expect(ScreenChange.disturbs([page], area: nil))
    }

    @Test func aBlinkingCaretDoesNotHoldAStillWait() async {
        let screen = ScriptedScreen()
        let area = CGRect(x: 100, y: 100, width: 800, height: 600)
        let blinking = Task {
            while !Task.isCancelled {
                screen.frame([CGRect(x: 400, y: 300, width: 16, height: 20)])
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        defer { blinking.cancel() }
        let (stream, _) = AsyncStream.makeStream(of: AXEvent.self)
        let d = SettleDetector(screen: screen, axEvents: stream)
        let start = MonoInstant.now
        let outcome = await d.waitUntilStill(pid: 4242, area: area, since: .now, limitMs: 4000) { false }
        #expect(outcome == .alreadyStill, "a blinking caret held the wait: \(outcome)")
        #expect(seconds(from: start, to: .now) < 2)
        #expect(await d.takeFaults().isEmpty)
    }
}

@Suite("The signals check themselves (SECOND_RUN_PLAN G3)")
struct SignalFaultTests {
    @Test("A wait that runs to its limit records a fault")
    func aWaitAtItsLimitIsAFault() async {
        let screen = ScriptedScreen()
        let area = CGRect(x: 0, y: 0, width: 960, height: 600)
        let changing = Task {
            while !Task.isCancelled {
                screen.frame([area])
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        defer { changing.cancel() }
        let (stream, _) = AsyncStream.makeStream(of: AXEvent.self)
        let d = SettleDetector(screen: screen, axEvents: stream)
        #expect(await d.waitUntilStill(pid: 42, area: area, since: .now, limitMs: 700) { false } == .stillChanging)
        let faults = await d.takeFaults()
        #expect(faults.count == 1 && faults[0].contains("limit"))
        // Taken once.
        #expect(await d.takeFaults().isEmpty)
    }

    @Test("Events that keep coming while the picture stays the same are not a change: the wait ends, and says so")
    func eventsThePictureDoesNotBearOut() async {
        let screen = ScriptedScreen()
        let (stream, cont) = AsyncStream.makeStream(of: AXEvent.self)
        let d = SettleDetector(screen: screen, axEvents: stream)
        let chatty = Task {
            while !Task.isCancelled {
                cont.yield(AXEvent(kind: .valueChanged, pid: 42, at: .now))
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        defer { chatty.cancel() }
        let start = MonoInstant.now
        let outcome = await d.waitUntilStill(pid: 42, area: nil, since: .now, limitMs: 6000) { false }
        #expect(outcome == .changedAndStill)
        #expect(seconds(from: start, to: .now) < 3.5, "the events held the wait to its limit")
        #expect(await d.takeFaults().contains { $0.contains("accessibility events") })
    }

    @Test("With no picture to check them against, the events are all there is: they count")
    func withoutAPictureEventsCount() async {
        let (stream, cont) = AsyncStream.makeStream(of: AXEvent.self)
        let d = SettleDetector(screen: nil, axEvents: stream)
        let chatty = Task {
            while !Task.isCancelled {
                cont.yield(AXEvent(kind: .valueChanged, pid: 42, at: .now))
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        defer { chatty.cancel() }
        #expect(await d.waitUntilStill(pid: 42, area: nil, since: .now, limitMs: 2200) { false } == .stillChanging)
    }
}

@Suite("What a place looked like at the look (SECOND_RUN_PLAN A3)")
struct PictureSnapshotTests {
    let window = CGRect(x: 100, y: 100, width: 600, height: 400)
    let p = CGPoint(x: 400, y: 300)

    @Test("The same place is the same; a place where something else is drawn differs")
    func sameAndDifferent() throws {
        var screen = Canvas()
        screen.paint(CGRect(x: 380, y: 280, width: 40, height: 40), 60)
        let look = try #require(screen.picture(of: window))
        let same = try #require(screen.picture(of: CGRect(x: 370, y: 270, width: 60, height: 60)))
        #expect(look.differs(from: same, around: p) == false)
        // Something else is there now.
        screen.paint(CGRect(x: 370, y: 270, width: 60, height: 60), 240)
        let other = try #require(screen.picture(of: CGRect(x: 370, y: 270, width: 60, height: 60)))
        #expect(look.differs(from: other, around: p) == true)
        // A change elsewhere in the window is nothing to this place.
        var elsewhere = Canvas()
        elsewhere.paint(CGRect(x: 380, y: 280, width: 40, height: 40), 60)
        elsewhere.paint(CGRect(x: 120, y: 120, width: 100, height: 100), 0)
        let far = try #require(elsewhere.picture(of: window))
        #expect(look.differs(from: far, around: p) == false)
    }

    @Test("A text cursor in the place is not another thing")
    func aCaretIsTolerated() throws {
        let before = Canvas()
        var after = Canvas()
        after.paint(CGRect(x: 398, y: 290, width: 2, height: 18), 0)
        let look = try #require(before.picture(of: window))
        let now = try #require(after.picture(of: window))
        #expect(look.differs(from: now, around: p) == false)
    }

    @Test("The pointer drawn in either picture is left out")
    func thePointerIsLeftOut() throws {
        let before = Canvas()
        let look = try #require(before.picture(of: window))
        // A pointer beside the place, drawn into its edge.
        var beside = Canvas()
        beside.paint(CGRect(x: 414, y: 290, width: 24, height: 24), 0)
        let seen = try #require(beside.picture(of: window, pointer: CGPoint(x: 426, y: 302)))
        #expect(look.differs(from: seen, around: p) == false)
        // The same picture with no word of where the pointer is: something else is there.
        let unknown = try #require(beside.picture(of: window))
        #expect(look.differs(from: unknown, around: p) == true)
        // A pointer resting on the place hides it: there is nothing to compare, and nothing
        // is claimed (the click is then decided by what is listed there, `FreshnessGate`).
        var over = Canvas()
        over.paint(CGRect(x: 400, y: 300, width: 14, height: 20), 0)
        let hidden = try #require(over.picture(of: window, pointer: CGPoint(x: 400, y: 300)))
        #expect(look.differs(from: hidden, around: p) == nil)
    }

    @Test("A place the look's picture does not show cannot be compared")
    func outsideThePicture() throws {
        let screen = Canvas()
        let look = try #require(screen.picture(of: window))
        let now = try #require(screen.picture(of: CGRect(x: 800, y: 500, width: 60, height: 60)))
        #expect(look.differs(from: now, around: CGPoint(x: 830, y: 530)) == nil)
        #expect(screen.picture(of: CGRect(x: 2000, y: 2000, width: 50, height: 50)) == nil)
    }
}

@Suite("Honest waits", .serialized)
struct HonestWaitTests {
    @Test func aWaitWithNothingToSeeReturnsAndTheScriptGoesOn() async {
        // No screen to watch and no event: the window counts as already still. The wait is not
        // a failure, so `done` after it stands and the model is not asked again.
        let c = await Conversation(scripts: ["on o1\nwait\ndone \"waited\""])
        let start = MonoInstant.now
        await c.session.submit("Wait for the window", source: .typed)
        #expect(await c.until(.seconds(6)) { answers($0) == ["waited"] })
        #expect(seconds(from: start, to: .now) < 3)
        #expect(c.model.allRequests.count == 1)
        await c.expectSettled()
    }

    @Test func oneWaitWithNoConditionsAndTenSecondsAtMost() {
        #expect(SettleDetector.waitLimitMs == 10_000)
        func verb(_ line: String) -> Verb? { if case .command(let v) = FCLLineParser.parse(line) { v } else { nil } }
        #expect(verb("wait") == .wait)
        #expect(verb("wait window_opened 2000") == nil)
        #expect(verb("wait 500") == nil)
        for gone in ["window_opened", "sheet_shown", "app_launched", "wait CONDITION", "two minutes"] {
            #expect(!Prompts.developer.contains(gone), "\(gone)")
        }
    }

    @Test("The hands are told that Fasty waits for pages itself, and what `wait` is for")
    func thePromptSaysWhoWaitsForPages() {
        #expect(Prompts.developer.contains("until the page has loaded"))
        #expect(Prompts.developer.contains("never `wait` for a page unless a result says it is still loading"))
        #expect(Prompts.developer.contains("`wait` is for things that take real time"))
        #expect(Prompts.developer.contains("A point means the thing the look showed there"))
    }

    @Test func aWaitSeesAnEventThePreviousStepCaused() async {
        let c = await Conversation(scripts: ["on o1\nclick e2\nlook", "on o2\nwait\ndone \"opened\""])
        let ax = c.ax
        await c.input.setOnPerform { action in
            if case .click = action { ax.broadcaster.yield(AXEvent(kind: .windowCreated, pid: 4242)) }
        }
        await c.session.submit("Open the settings window", source: .typed)
        let start = MonoInstant.now
        #expect(await c.until(.seconds(8)) { answers($0) == ["opened"] })
        #expect(seconds(from: start, to: .now) < 2.5)
        // The window the click opened counts: no third model call.
        #expect(c.model.allRequests.count == 2)
        await c.expectSettled()
    }
}
