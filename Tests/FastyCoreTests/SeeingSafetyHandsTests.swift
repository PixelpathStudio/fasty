import CoreGraphics
import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// docs/SMART_DESIGN_PLAN.md step 2: seeing (5.3), safety (5.4), hands (5.6).

@Suite("Step 2 hands: path, hold and clicks in the command language")
struct StrokeParseTests {
    func parsed(_ line: String) -> ParsedLine { FCLLineParser.parse(line) }
    func verb(_ line: String) -> Verb? { if case .command(let v) = parsed(line) { v } else { nil } }
    func isError(_ line: String) -> Bool { if case .error = parsed(line) { true } else { false } }

    @Test func aPathIsTwoOrMorePoints() {
        #expect(verb("path 300,200 420,200 420,310") == .path([CGPoint(x: 300, y: 200), CGPoint(x: 420, y: 200), CGPoint(x: 420, y: 310)]))
        #expect(isError("path 300,200"))
        #expect(isError("path"))
        #expect(isError("path 300,200 e12"))
    }

    @Test func aHoldIsKeysThenPoints() {
        #expect(verb("hold shift 300,200 420,310") == .hold([.shift], [CGPoint(x: 300, y: 200), CGPoint(x: 420, y: 310)]))
        #expect(verb("hold cmd+shift 300,200") == .hold([.command, .shift], [CGPoint(x: 300, y: 200)]))
        // Modifier keys only: a letter held is typing, not a hold.
        #expect(isError("hold a 300,200 420,310"))
        #expect(isError("hold 300,200 420,310"))
        #expect(isError("hold shift"))
    }

    @Test func clicksAreTwoOrMorePoints() {
        #expect(verb("clicks 300,200 420,200") == .clicks([CGPoint(x: 300, y: 200), CGPoint(x: 420, y: 200)]))
        #expect(isError("clicks 300,200"))
    }

    @Test func aStrokeHasABoundOnItsPoints() {
        let many = (0...FCLLineParser.maxStrokePoints).map { "\($0 * 2),10" }.joined(separator: " ")
        #expect(isError("path " + many))
    }

    @Test func everyPointOfAPointerCommandIsNamed() {
        #expect(verb("path 1,2 3,4")?.pointerPoints == [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)])
        #expect(verb("clicks 1,2 3,4 5,6")?.pointerPoints.count == 3)
        #expect(verb("drag 1,2 -> 3,4")?.pointerPoints == [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)])
        #expect(verb("click 1,2")?.pointerPoints == [CGPoint(x: 1, y: 2)])
        #expect(verb("click e3")?.pointerPoints.isEmpty == true)
        #expect(verb("key cmd+s")?.pointerPoints.isEmpty == true)
        #expect(verb("path 1,2 3,4")?.isStroke == true)
        #expect(verb("hold shift 1,2 3,4")?.isStroke == true)
        #expect(verb("drag 1,2 -> 3,4")?.isStroke == true)
        #expect(verb("click 1,2")?.isStroke == false)
        #expect(verb("key cmd+s")?.isStroke == false)
    }
}

@Suite("Step 2 seeing: a drawing surface is found from what the window holds")
struct SurfaceFinderTests {
    let window = CGRect(x: 100, y: 100, width: 1200, height: 700)
    func element(_ role: String, _ frame: CGRect, label: String = "x", value: String? = nil) -> ElementSummary {
        ElementSummary(id: ElementID(1), pid: 1, role: role, label: label, value: value, frame: frame)
    }

    @Test func aToolbarOverAnEmptyAreaLeavesASurface() {
        let toolbar = (0..<12).map { element("AXButton", CGRect(x: 110 + CGFloat($0) * 60, y: 110, width: 50, height: 30)) }
        let s = SurfaceFinder.candidate(window: window, elements: toolbar)
        #expect(s != nil)
        if let s {
            #expect(window.contains(s))
            #expect(s.minY >= 140)
            #expect(s.width * s.height >= SurfaceFinder.minShare * window.width * window.height)
            #expect(toolbar.allSatisfy { !$0.frame.intersects(s.insetBy(dx: 1, dy: 1)) })
        }
    }

    @Test func aWindowFullOfControlsHasNone() {
        var rows: [ElementSummary] = []
        for r in 0..<14 { for c in 0..<8 { rows.append(element("AXStaticText", CGRect(x: 100 + CGFloat(c) * 150, y: 100 + CGFloat(r) * 50, width: 150, height: 50))) } }
        #expect(SurfaceFinder.candidate(window: window, elements: rows) == nil)
    }

    @Test func aContainerOverTheAreaDoesNotHideIt() {
        let group = element("AXGroup", window)
        let scroll = element("AXScrollArea", window.insetBy(dx: 10, dy: 10))
        #expect(SurfaceFinder.candidate(window: window, elements: [group, scroll]) != nil)
    }

    @Test func anEditingAreaCountsOnlyWhileItsTextCanBeRead() {
        let page = window.insetBy(dx: 20, dy: 20)
        #expect(SurfaceFinder.candidate(window: window, elements: [element("AXTextArea", page, value: "")]) != nil)
        #expect(SurfaceFinder.candidate(window: window, elements: [element("AXTextArea", page, value: "Dear all,")]) == nil)
    }

    @Test func aSmallWindowOrASmallGapIsNoSurface() {
        #expect(SurfaceFinder.candidate(window: CGRect(x: 0, y: 0, width: 200, height: 200), elements: []) == nil)
        // All but a narrow strip is text (a container alone, such as a table with no rows
        // listed, covers nothing: `aContainerOverTheAreaDoesNotHideIt`).
        let table = element("AXStaticText", CGRect(x: 100, y: 100, width: 1200, height: 600))
        #expect(SurfaceFinder.candidate(window: window, elements: [table]) == nil)
    }

    @Test func whatIsFoundAtAProbeDecides() {
        #expect(SurfaceFinder.isOpen(nil))
        #expect(SurfaceFinder.isOpen(element("AXGroup", window, label: "")))
        #expect(!SurfaceFinder.isOpen(element("AXButton", window)))
        #expect(!SurfaceFinder.isOpen(element("AXTextArea", window, value: "words")))
        let probes = SurfaceFinder.probes(window)
        #expect(probes.count == 5)
        #expect(probes.allSatisfy(window.contains))
    }
}

@Suite("Step 2 seeing: a window picture maps to the observation's frame exactly")
struct PictureCropTests {
    @Test func aCropAtOnePixelPerUnit() {
        let space = ObservationSpace(displayID: 1, displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let crop = space.crop(of: CGRect(x: 100, y: 100, width: 800, height: 600), pixels: CGSize(width: 800, height: 600))
        #expect(crop.origin == CGPoint(x: 100, y: 100))
        #expect(abs(crop.scale - 1) < 0.0001)
        #expect(crop.point(ofPixel: CGPoint(x: 10, y: 20)) == CGPoint(x: 110, y: 120))
        #expect(crop.pixel(of: CGPoint(x: 110, y: 120)) == CGPoint(x: 10, y: 20))
        #expect(crop.frame == CGRect(x: 100, y: 100, width: 800, height: 600))
        #expect(crop.header == "picture=[100,100 800x600] scale=1")
    }

    @Test func aCropOnAScaledDisplayStillMapsBack() {
        // A 2880-wide display is shown to the model at half size.
        var space = ObservationSpace(displayID: 1, displayFrame: CGRect(x: 0, y: 0, width: 2880, height: 1800))
        #expect(abs(space.scale - 0.5) < 0.0001)
        let region = CGRect(x: 400, y: 200, width: 1600, height: 1200)
        let crop = space.crop(of: region, pixels: CGSize(width: 800, height: 600))
        #expect(crop.origin == CGPoint(x: 200, y: 100))
        #expect(abs(crop.scale - 1) < 0.0001)
        space.picture = crop
        // The picture's pixel → the frame's point → the place on the display.
        let g = space.global(ofPicturePixel: CGPoint(x: 400, y: 300))
        #expect(g == CGPoint(x: 1200, y: 800))
        #expect(space.toGlobal(crop.point(ofPixel: .zero)) == region.origin)
    }

    @Test func aPictureSmallerThanItsRegionStatesItsScale() {
        let space = ObservationSpace(displayID: 1, displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let crop = space.crop(of: CGRect(x: 0, y: 0, width: 1000, height: 500), pixels: CGSize(width: 500, height: 250))
        #expect(abs(crop.scale - 0.5) < 0.0001)
        #expect(crop.point(ofPixel: CGPoint(x: 250, y: 125)) == CGPoint(x: 500, y: 250))
        #expect(crop.header.hasSuffix("scale=0.500"))
    }

    @Test func noPictureNoMapping() {
        let space = ObservationSpace(displayID: 1, displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(space.global(ofPicturePixel: .zero) == nil)
    }
}

@Suite("A click is bound to the thing the look showed, not to stillness (SECOND_RUN_PLAN A3)")
struct PointDecisionTests {
    let gate = FreshnessGate()
    let p = CGPoint(x: 500, y: 400)
    func el(_ id: Int, _ role: String = "AXButton", _ label: String = "Save", _ frame: CGRect = CGRect(x: 460, y: 388, width: 80, height: 24),
            actions: [String] = []) -> ElementSummary {
        ElementSummary(id: ElementID(id), pid: 7, role: role, label: label, frame: frame, actions: actions)
    }
    func decide(looked: ElementSummary? = nil, lookedNow: ElementSummary? = nil, found: ElementSummary? = nil, foundAtLook: ElementSummary? = nil,
                picture: Bool? = nil, owned: Bool = false, strict: Bool = false, windowMoved: Bool = false) -> FreshnessGate.PointVerdict {
        gate.decide(.init(point: p, looked: looked, lookedNow: lookedNow, found: found, foundAtLook: foundAtLook, pictureDiffers: picture,
                          owned: owned, strict: strict, windowMoved: windowMoved))
    }
    func refusal(_ v: FreshnessGate.PointVerdict) -> FreshnessGate.PointRefusal? {
        if case .refuse(let r) = v { return r }
        return nil
    }

    @Test("The same element at the point is pressed, whatever changed around it, in any context")
    func theSameThingIsPressed() {
        let save = el(2)
        #expect(decide(looked: save, lookedNow: save, found: save, foundAtLook: save) == .press(save))
        // The picture around it is not asked: a caret, a spinner or a video beside it is not a reason.
        #expect(decide(looked: save, lookedNow: save, found: save, foundAtLook: save, picture: true) == .press(save))
        #expect(decide(looked: save, lookedNow: save, found: save, foundAtLook: save, picture: true, strict: true) == .press(save))
    }

    @Test("What the hit test gives may be a part of the listed element, or a container around it")
    func partsAndContainersAreTheSameThing() {
        let link = el(2, "AXLink", "Pricing")
        let text = el(90, "AXStaticText", "Pricing", CGRect(x: 470, y: 392, width: 60, height: 16))
        #expect(decide(looked: link, lookedNow: link, found: text) == .press(text))
        let group = el(91, "AXGroup", "", CGRect(x: 100, y: 100, width: 800, height: 600))
        #expect(decide(looked: link, lookedNow: link, found: group) == .press(group))
        // The hit test could not say: the listed element is still exactly there.
        #expect(decide(looked: link, lookedNow: link, found: nil) == .press(link))
        // A larger element the look also showed at this point (the link around the text it listed).
        let inner = el(3, "AXStaticText", "Pricing", CGRect(x: 470, y: 392, width: 60, height: 16))
        #expect(decide(looked: inner, lookedNow: inner, found: link, foundAtLook: link) == .press(link))
    }

    @Test("Another thing over the one the look showed refuses, and says what is there now")
    func anotherThingOverItRefuses() {
        let save = el(2)
        let delete = el(40, "AXMenuItem", "Delete", CGRect(x: 440, y: 380, width: 200, height: 40))
        let r = refusal(decide(looked: save, lookedNow: save, found: delete))
        #expect(r?.kind == .different && r?.now == delete && r?.looked == save)
        // A pressable container around it that the look did not show there is another thing too.
        let cover = el(41, "AXButton", "Accept all", CGRect(x: 0, y: 0, width: 1000, height: 800))
        #expect(refusal(decide(looked: save, lookedNow: save, found: cover))?.kind == .different)
    }

    @Test("A thing that moved is pressed where it is now; in a strict context it is not followed")
    func aMovedThingIsFollowed() {
        let save = el(2)
        var moved = save
        moved.frame = CGRect(x: 460, y: 500, width: 80, height: 24)
        let other = el(3, "AXButton", "Delete")
        #expect(decide(looked: save, lookedNow: moved, found: other, foundAtLook: nil) == .follow(moved))
        let r = refusal(decide(looked: save, lookedNow: moved, found: other, strict: true))
        #expect(r?.kind == .moved && r?.lookedNow == moved && r?.now == other)
    }

    @Test("A thing that is gone refuses")
    func aGoneThingRefuses() {
        let save = el(2)
        #expect(refusal(decide(looked: save, lookedNow: nil, found: nil))?.kind == .gone)
        let other = el(3, "AXButton", "Delete")
        #expect(refusal(decide(looked: save, lookedNow: nil, found: other))?.kind == .different)
        // The container behind it, which the look also showed at the point, is not the thing.
        let web = el(1, "AXWebArea", "", CGRect(x: 100, y: 100, width: 800, height: 600))
        #expect(refusal(decide(looked: save, lookedNow: nil, found: web, foundAtLook: web))?.kind == .different)
    }

    @Test("A bare place is compared by its picture")
    func aBarePlaceGoesByItsPicture() {
        #expect(decide(picture: false) == .press(nil))
        #expect(refusal(decide(picture: true))?.kind == .picture)
        // No screen capture: nothing says the place is another, and the structural checks passed.
        #expect(decide(picture: nil) == .press(nil))
        // An element the look did not list, on a place that looks as it did.
        let unlisted = el(77, "AXGroup", "")
        #expect(decide(found: unlisted, picture: false) == .press(unlisted))
    }

    @Test("Where Fasty itself drew or typed, a different picture is expected; never in a strict context")
    func fastysOwnStrokeIsExpected() {
        #expect(decide(picture: true, owned: true) == .press(nil))
        #expect(refusal(decide(picture: true, owned: true, strict: true))?.kind == .picture)
    }

    @Test("An element the look listed elsewhere is now under a bare point: another thing")
    func somethingMovedUnderABarePoint() {
        let banner = el(9, "AXButton", "Subscribe", CGRect(x: 400, y: 380, width: 300, height: 60))
        var was = banner
        was.frame = CGRect(x: 400, y: 900, width: 300, height: 60)
        let r = refusal(decide(found: banner, foundAtLook: was, picture: nil))
        #expect(r?.kind == .different && r?.now == banner)
    }

    @Test("A window that moved or scrolled: the element is followed, a bare point is refused")
    func aMovedWindow() {
        let save = el(2)
        var moved = save
        moved.frame = CGRect(x: 500, y: 300, width: 80, height: 24)
        #expect(decide(looked: save, lookedNow: moved, windowMoved: true) == .follow(moved))
        #expect(refusal(decide(looked: save, lookedNow: moved, strict: true, windowMoved: true))?.kind == .moved)
        #expect(refusal(decide(picture: false, windowMoved: true))?.kind == .windowMoved)
        #expect(refusal(decide(looked: save, lookedNow: nil, windowMoved: true))?.kind == .windowMoved)
    }

    @Test("What the look listed at a point is the smallest element there; text read from the picture is not an element")
    func whatTheLookListed() {
        let web = el(1, "AXWebArea", "", CGRect(x: 100, y: 100, width: 800, height: 600))
        let save = el(2)
        var seen = el(1_000_001, "AXStaticText", "Save", CGRect(x: 495, y: 395, width: 10, height: 10))
        seen.subrole = "FastySeenText"
        let all = Dictionary(uniqueKeysWithValues: [web, save, seen].map { ($0.id, $0) })
        #expect(FreshnessGate.listed(at: p, in: all) == save)
        #expect(FreshnessGate.listed(at: CGPoint(x: 150, y: 150), in: all) == web)
        #expect(FreshnessGate.listed(at: CGPoint(x: 5, y: 5), in: all) == nil)
    }

    @Test("One target is one key: the element the look showed, or the place")
    func oneTargetOneKey() {
        #expect(FreshnessGate.targetKey(point: p, looked: el(2)) == "e2")
        // A point a few points beside it is the same target.
        #expect(FreshnessGate.targetKey(point: p, looked: nil) == FreshnessGate.targetKey(point: CGPoint(x: 502, y: 398), looked: nil))
        #expect(FreshnessGate.targetKey(point: p, looked: nil) != FreshnessGate.targetKey(point: CGPoint(x: 700, y: 400), looked: nil))
    }

    @Test func theOwnedBoxCoversEveryPointWithAMargin() {
        let pts = [CGPoint(x: 100, y: 300), CGPoint(x: 400, y: 120), CGPoint(x: 250, y: 500)]
        let box = FreshnessGate.ownedBox(of: pts)!
        #expect(pts.allSatisfy(box.contains))
        #expect(box == CGRect(x: 100 - FreshnessGate.ownedMargin, y: 120 - FreshnessGate.ownedMargin,
                              width: 300 + 2 * FreshnessGate.ownedMargin, height: 380 + 2 * FreshnessGate.ownedMargin))
        #expect(FreshnessGate.ownedBox(of: []) == nil)
        // One click owns a small place around it.
        #expect(FreshnessGate.ownedBox(of: [CGPoint(x: 10, y: 10)])?.width == 2 * FreshnessGate.ownedMargin)
        #expect(FreshnessGate.isOwned(CGPoint(x: 250, y: 300), by: [box]))
        #expect(!FreshnessGate.isOwned(CGPoint(x: 900, y: 900), by: [box]))
    }

    @Test func mailMessagingAndPaymentAreOutward() {
        #expect(RiskClassifier.isOutwardContext(bundle: "com.apple.mail", host: nil))
        #expect(RiskClassifier.isOutwardContext(bundle: "com.apple.MobileSMS", host: nil))
        #expect(!RiskClassifier.isOutwardContext(bundle: "dev.fasty.Fixture", host: nil))
        #expect(!RiskClassifier.isOutwardContext(bundle: "com.apple.Safari", host: "example.org"))
        #expect(RiskClassifier.isOutwardContext(bundle: "com.apple.Safari", host: "example.org", blockedHosts: ["example.org"]))
    }
}

@Suite("A refusal carries a way forward (SECOND_RUN_PLAN A4)")
struct RefusalTests {
    let save = ElementSummary(id: ElementID(2), pid: 7, role: "AXButton", label: "Save", frame: CGRect(x: 460, y: 388, width: 80, height: 24))
    let menu = ElementSummary(id: ElementID(40), pid: 7, role: "AXMenuItem", label: "Delete", frame: CGRect(x: 440, y: 380, width: 200, height: 40))

    @Test("It says what was found, which refusal of the target it is, and another way")
    func theMessage() {
        let r = FreshnessGate.PointRefusal(kind: .different, looked: save, lookedNow: save, now: menu)
        let first = Session.refusalMessage(r, at: CGPoint(x: 400, y: 300), count: 1, expected: nil)
        #expect(first.contains("the look showed button \"Save\" at 400,300"))
        #expect(first.contains("menuItem \"Delete\" (e40) is there now"))
        #expect(first.contains("refusal 1 of this target"))
        #expect(first.contains("`click e2`") && first.contains("`click e40`") && first.contains("keyboard"))
    }

    @Test("The second refusal of a target never reads like the first")
    func theSecondIsNotTheFirst() {
        let r = FreshnessGate.PointRefusal(kind: .picture)
        let first = Session.refusalMessage(r, at: CGPoint(x: 400, y: 300), count: 1, expected: nil)
        let second = Session.refusalMessage(r, at: CGPoint(x: 400, y: 300), count: 2, expected: nil)
        #expect(first != second)
        #expect(second.contains("refusal 2 of this target") && second.contains("do not repeat it"))
        #expect(first.contains("carries a picture") && second.contains("keyboard"))
    }

    @Test("A wrong label says what is there, with its id")
    func theLabel() {
        let m = Session.refusalMessage(.init(kind: .label, now: menu), at: CGPoint(x: 10, y: 20), count: 1, expected: "Save")
        #expect(m.contains("expected \"Save\" at 10,20") && m.contains("(e40)"))
    }

    @Test("The same target refused twice is stuck: the planner is asked, the reply is not given again")
    func refusedTwiceIsStuck() {
        var d = StuckDetector()
        let stale = [CommandResult(id: CommandID(batch: 1, index: 1), line: "click 400,300", outcome: .stale("refused"), startedAt: .now),
                     CommandResult(id: CommandID(batch: 1, index: 2), line: "type \"x\"", outcome: .skipped("not run"), startedAt: .now)]
        #expect(d.noteRefusal(of: "at 17,13", line: "click 400,300") == 1)
        #expect(d.record(results: stale, contentHash: 1) == .ok)
        // Another target does not count towards it.
        #expect(d.noteRefusal(of: "e9", line: "click 100,100") == 1)
        #expect(d.record(results: stale, contentHash: 1) == .ok)
        #expect(d.noteRefusal(of: "at 17,13", line: "click 402,298") == 2)
        guard case .stuck(let why) = d.record(results: stale, contentHash: 1) else { Issue.record("not stuck"); return }
        #expect(why.contains("click 402,298") && why.contains("refused before"))
        // The count goes on: a third refusal is the third, and is stuck again.
        #expect(d.noteRefusal(of: "at 17,13", line: "click 400,300") == 3)
        if case .stuck = d.record(results: stale, contentHash: 1) {} else { Issue.record("not stuck the third time") }
        // A new task starts the count again.
        d.reset()
        #expect(d.noteRefusal(of: "at 17,13", line: "click 400,300") == 1)
    }

    @Test("Lines dropped after a refusal did not run: a refusal and its skipped lines are a stale script")
    func skippedLinesAreNotRan() {
        var d = StuckDetector()
        let script = [CommandResult(id: CommandID(batch: 1, index: 1), line: "click 400,300", outcome: .stale("refused"), startedAt: .now),
                      CommandResult(id: CommandID(batch: 1, index: 2), line: "key return", outcome: .skipped("not run: the script had already ended"), startedAt: .now)]
        for _ in 0..<3 { #expect(d.record(results: script, contentHash: 1) == .ok) }
        if case .stuck = d.record(results: script, contentHash: 1) {} else { Issue.record("four refused scripts in a row were not seen as stuck") }
    }

    @Test("A refused point in a session: the result says what is there and counts, and the second one reaches the planner's path")
    func aRefusedPointInASession() async {
        // The look lists the Bold button at 240,272. Before the click, a sheet's button lies over it.
        let c = await Conversation(scripts: ["on o1\nclick 240,272\nkey return\nlook", "on o2\nclick 240,272\nlook", "on o3\ndone \"gave up\""],
                                   configure: { $0.confirmations = .never })
        let cover = ElementSummary(id: ElementID(70), pid: 4242, role: "AXButton", label: "Accept all", frame: CGRect(x: 150, y: 200, width: 500, height: 200))
        c.ax.cover = cover
        await c.session.submit("Make it bold", source: .typed)
        #expect(await c.until { answers($0) == ["gave up"] })
        let first = c.toolOutputs(request: 1), second = c.toolOutputs(request: 2)
        #expect(first.contains("button \"Accept all\" (e70) is there now") && first.contains("refusal 1 of this target"))
        #expect(first.contains("`click e2`"))
        #expect(second.contains("refusal 2 of this target") && second.contains("progress stopped"))
        // Nothing was pressed either time.
        let clicks = await c.input.actions.filter { if case .click = $0 { return true } else { return false } }
        #expect(clicks.isEmpty)
        await c.expectSettled()
    }

    @Test("A thing that moved is pressed where it is now, and the rest of the script runs")
    func aMovedThingIsPressedAndTheScriptGoesOn() async {
        let c = await Conversation(scripts: ["on o1\nclick 240,272\nclick e1\ndone \"both\""], configure: { $0.confirmations = .never })
        // The look lists the Bold button at 200,260; since then it has moved down the window
        // (the page reflowed).
        c.ax.liveFrames[ElementID(2)] = CGRect(x: 200, y: 400, width: 80, height: 24)
        await c.session.submit("Make it bold, then go to the name", source: .typed)
        #expect(await c.until { answers($0) == ["both"] })
        let clicks = await c.input.actions.compactMap { a -> ResolvedTarget? in if case .click(let t, _, _) = a { return t } else { return nil } }
        #expect(clicks.count == 2)
        if case .point(let g)? = clicks.first { #expect(abs(g.x - 240) < 2 && abs(g.y - 412) < 2) } else { Issue.record("the first click was not a point") }
        await c.expectSettled()
    }
}

@Suite("Step 2 safety: the label check and the window fingerprint")
struct LabelAndFingerprintTests {
    let gate = FreshnessGate()
    func element(_ role: String, label: String = "", value: String? = nil, actions: [String] = []) -> ElementSummary {
        ElementSummary(id: ElementID(1), pid: 1, role: role, label: label, value: value, frame: CGRect(x: 0, y: 0, width: 10, height: 10), actions: actions)
    }

    @Test func theLabelIsCheckedOnlyWhereALabelledElementIs() {
        // A bare place on a canvas: nothing to compare, so nothing refuses.
        #expect(!FreshnessGate.labelRefuses(expected: "Save", found: nil))
        #expect(!FreshnessGate.labelRefuses(expected: "Save", found: element("AXGroup")))
        // A labelled element: it must be the expected one.
        #expect(FreshnessGate.labelRefuses(expected: "Save", found: element("AXButton", label: "Delete")))
        #expect(!FreshnessGate.labelRefuses(expected: "Save", found: element("AXButton", label: "Save")))
        // No label expected: nothing to check.
        #expect(!FreshnessGate.labelRefuses(expected: nil, found: element("AXButton", label: "Delete")))
    }

    @Test func whatCanBePressed() {
        #expect(FreshnessGate.isPressable(element("AXButton", label: "Send")))
        #expect(FreshnessGate.isPressable(element("AXGroup", actions: ["AXPress"])))
        #expect(!FreshnessGate.isPressable(element("AXGroup")))
        #expect(!FreshnessGate.isPressable(nil))
    }

    func baseline(frame: CGRect? = CGRect(x: 100, y: 100, width: 800, height: 600), scroll: Double? = 0.25, children: Int? = 0) -> FreshnessFingerprint {
        FreshnessFingerprint(physicalInputCount: 0, displayGeneration: 0, spaceGeneration: 0, targetPID: 7, targetWindowNumber: 3, capturedAt: .now,
                             windowFrame: frame, scrollElement: ElementID(5), scrollPosition: scroll, childWindows: children)
    }
    func live(frame: CGRect? = CGRect(x: 100, y: 100, width: 800, height: 600), scroll: Double? = 0.25, children: Int? = 0) -> LiveState {
        LiveState(physicalInputCount: 0, displayGeneration: 0, spaceGeneration: 0, frontmostPID: 7, targetWindowNumber: 3,
                  windowFrame: frame, scrollPosition: scroll, childWindows: children)
    }

    @Test func nothingMovedNothingRefused() {
        #expect(gate.check(baseline: baseline(), live: live(), pointer: true) == nil)
        #expect(gate.check(baseline: baseline(), live: live()) == nil)
    }

    @Test func aWindowThatMovedOrChangedSizeRefusesPointerCommandsOnly() {
        let moved = live(frame: CGRect(x: 140, y: 100, width: 800, height: 600))
        #expect(gate.check(baseline: baseline(), live: moved, pointer: true) != nil)
        #expect(gate.check(baseline: baseline(), live: moved) == nil)
        let resized = live(frame: CGRect(x: 100, y: 100, width: 900, height: 600))
        #expect(gate.check(baseline: baseline(), live: resized, pointer: true) != nil)
        // Less than a point is the same place.
        #expect(gate.check(baseline: baseline(), live: live(frame: CGRect(x: 100.5, y: 100, width: 800, height: 600)), pointer: true) == nil)
    }

    @Test func aScrolledWindowRefusesPointerCommandsOnly() {
        #expect(gate.check(baseline: baseline(), live: live(scroll: 0.4), pointer: true) != nil)
        #expect(gate.check(baseline: baseline(), live: live(scroll: 0.4)) == nil)
        #expect(gate.check(baseline: baseline(), live: live(scroll: 0.2505), pointer: true) == nil)
    }

    @Test func aSheetOrChildWindowRefusesEveryCommand() {
        #expect(gate.check(baseline: baseline(), live: live(children: 1)) != nil)
        #expect(gate.check(baseline: baseline(), live: live(children: 1), pointer: true) != nil)
        #expect(gate.check(baseline: baseline(children: 1), live: live(children: 0)) != nil)
    }

    @Test func whatIsNotKnownIsNotCompared() {
        #expect(gate.check(baseline: baseline(frame: nil, scroll: nil, children: nil), live: live(frame: .zero, scroll: 0.9, children: 4), pointer: true) == nil)
        #expect(gate.check(baseline: baseline(), live: live(frame: nil, scroll: nil, children: nil), pointer: true) == nil)
    }
}

@Suite("Step 2 safety: what a stroke or a click sequence does is judged at every point")
struct StrokeRiskTests {
    func button(_ label: String) -> ElementSummary {
        ElementSummary(id: ElementID(1), pid: 1, role: "AXButton", label: label, frame: CGRect(x: 0, y: 0, width: 80, height: 24))
    }
    let a = CGPoint(x: 10, y: 10), b = CGPoint(x: 300, y: 10)

    @Test func aClickSequenceIsAsRiskyAsItsRiskiestClick() {
        var plain = RiskContext(appBundleID: "dev.fasty.Fixture", appName: "Fixture")
        plain.elementsAtPoints = [nil, nil]
        let bare = RiskClassifier.classify(.clicks([a, b]), context: plain)
        #expect(bare == RiskClassifier.classify(.click(.point(a, expectedLabel: nil)), context: RiskContext(appBundleID: "dev.fasty.Fixture", appName: "Fixture")))

        // The second click lands on Send: the sequence is judged as that click is.
        var mail = RiskContext(appBundleID: "com.apple.mail", appName: "Mail")
        mail.elementsAtPoints = [nil, button("Send")]
        var one = RiskContext(appBundleID: "com.apple.mail", appName: "Mail")
        one.elementAtPoint = button("Send")
        let single = RiskClassifier.classify(.click(.point(b, expectedLabel: nil)), context: one)
        let sequence = RiskClassifier.classify(.clicks([a, b]), context: mail)
        #expect(sequence.risk == single.risk)
        #expect(sequence.risk > bare.risk)
    }

    @Test func keysHeldOverOnePointIsAClickThere() {
        var c = RiskContext(appBundleID: "com.apple.mail", appName: "Mail")
        c.elementsAtPoints = [button("Send")]
        var one = RiskContext(appBundleID: "com.apple.mail", appName: "Mail")
        one.elementAtPoint = button("Send")
        #expect(RiskClassifier.classify(.hold([.command], [a]), context: c).risk
                == RiskClassifier.classify(.click(.point(a, expectedLabel: nil)), context: one).risk)
    }

    @Test func aPathIsJudgedAsADrag() {
        let c = RiskContext(appBundleID: "dev.fasty.Fixture", appName: "Fixture")
        let drag = RiskClassifier.classify(.drag(.point(a, expectedLabel: nil), .point(b, expectedLabel: nil)), context: c)
        #expect(RiskClassifier.classify(.path([a, b]), context: c).risk == drag.risk)
        #expect(RiskClassifier.classify(.hold([.shift], [a, b]), context: c).risk == drag.risk)
    }
}

@Suite("Step 2 hands: strokes through the session", .serialized)
struct StrokeSessionTests {
    /// The Fixture's window is 100,100 800x600 with its controls in the top half: the area
    /// below them has no elements, so it is a drawing surface.
    static let onSurface = "path 300,450 500,450 500,600"

    func strokes(_ h: Harness) async -> [PlatformAction] {
        await h.input.actions.filter { a in
            switch a {
            case .stroke, .clicks, .drag: true
            default: false
            }
        }
    }

    @Test("The look names the drawing surface, found from the window's content")
    func theLookNamesTheSurface() async {
        let h = await Harness(scripts: ["on o1\n" + #"done "ok""#], configure: { $0.confirmations = .never })
        _ = await h.run("look at the canvas")
        #expect("\(h.model.allRequests.first ?? [])".contains("drawing surface ["))
    }

    @Test("A path is one stroke through its points, in the display's own points")
    func aPathIsOneStroke() async {
        let h = await Harness(scripts: ["on o1\n" + Self.onSurface + "\n" + #"done "drawn""#], configure: { $0.confirmations = .never })
        _ = await h.run("draw a corner")
        let s = await strokes(h)
        #expect(s.count == 1)
        if case .stroke(let points, let modifiers)? = s.first {
            #expect(points == [CGPoint(x: 300, y: 450), CGPoint(x: 500, y: 450), CGPoint(x: 500, y: 600)])
            #expect(modifiers.isEmpty)
        } else { Issue.record("\(s)") }
    }

    @Test("A hold carries its keys into the one action")
    func aHoldCarriesItsKeys() async {
        let h = await Harness(scripts: ["on o1\nhold shift 300,450 500,600\n" + #"done "drawn""#], configure: { $0.confirmations = .never })
        _ = await h.run("draw a straight line")
        if case .stroke(let points, let modifiers)? = await strokes(h).first {
            #expect(points.count == 2)
            #expect(modifiers == [.shift])
        } else { Issue.record("no stroke") }
    }

    @Test("A click sequence is one action with every point")
    func clicksAreOneAction() async {
        let h = await Harness(scripts: ["on o1\nclicks 300,450 400,450 500,450\n" + #"done "placed""#], configure: { $0.confirmations = .never })
        _ = await h.run("place three points")
        if case .clicks(let points)? = await strokes(h).first { #expect(points.count == 3) } else { Issue.record("no clicks") }
    }

    @Test("A point outside the frame refuses the whole stroke, wherever in the stroke it is")
    func everyPointIsChecked() async {
        let h = await Harness(scripts: ["on o1\npath 300,450 500,450 5000,450\n" + #"done "drawn""#, "on o2\n" + #"done "could not""#],
                              configure: { $0.confirmations = .never })
        _ = await h.run("draw a line")
        #expect(await strokes(h).isEmpty)
    }

    @Test("A script that draws may run past the ordinary limit, up to the drawing limit")
    func aDrawingScriptMayBeLonger() async {
        let config = SessionConfig()
        #expect(config.maxDrawingBatchCommands > config.maxBatchCommands)
        let count = config.maxBatchCommands + 4
        let lines = (0..<count).map { "path 300,\(420 + $0 * 8) 500,\(420 + $0 * 8)" }.joined(separator: "\n")
        let h = await Harness(scripts: ["on o1\n" + lines + "\n" + #"done "drawn""#], configure: { $0.confirmations = .never })
        _ = await h.run("draw the lines")
        #expect(await strokes(h).count == count)
    }

    @Test("A script that does not draw keeps the ordinary limit")
    func theOrdinaryLimitStays() async {
        let config = SessionConfig()
        let lines = (0..<(config.maxBatchCommands + 4)).map { _ in "click e2" }.joined(separator: "\n")
        let h = await Harness(scripts: ["on o1\n" + lines, "on o2\n" + #"done "ok""#], configure: { $0.confirmations = .never })
        _ = await h.run("press bold many times")
        let clicks = await h.input.actions.filter { if case .click = $0 { true } else { false } }
        #expect(clicks.count <= config.maxBatchCommands)
    }

    @Test("Only strokes may follow a failed stroke, and only on the same surface")
    func whatMayFollowAFailedStroke() {
        let space = ObservationSpace(displayID: 1, displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let surface = CGRect(x: 100, y: 400, width: 800, height: 300)
        let obs = Observation(id: ObservationID(1), capturedAt: .now, space: space, targetPID: 1, targetApp: "X", targetBundleID: nil,
                              windowTitle: nil, url: nil, text: "", image: nil, elements: [:], visiblePIDs: [1],
                              fingerprint: FreshnessFingerprint(physicalInputCount: 0, displayGeneration: 0, spaceGeneration: 0, targetPID: 1,
                                                                targetWindowNumber: 1, capturedAt: .now),
                              mode: .hybrid, isDiff: false, contentHash: 0, untrustedText: "", surfaces: [surface])
        let on = [CGPoint(x: 200, y: 450), CGPoint(x: 400, y: 600)]
        #expect(Session.strokeSurface(.path(on), in: obs) == surface)
        #expect(Session.strokeSurface(.hold([.shift], on), in: obs) == surface)
        #expect(Session.strokeSurface(.drag(.point(on[0], expectedLabel: nil), .point(on[1], expectedLabel: nil)), in: obs) == surface)
        // One point off the surface: not a stroke on it.
        #expect(Session.strokeSurface(.path([on[0], CGPoint(x: 200, y: 200)]), in: obs) == nil)
        // Anything that is not a stroke never continues.
        #expect(Session.strokeSurface(.clicks(on), in: obs) == nil)
        #expect(Session.strokeSurface(.click(.point(on[0], expectedLabel: nil)), in: obs) == nil)
        #expect(Session.strokeSurface(.type("x"), in: obs) == nil)
        #expect(Session.strokeSurface(.path(on), in: nil) == nil)
        // Which failures a later stroke may follow.
        #expect(Session.strokeMayBeFollowed(.failed("x")))
        #expect(Session.strokeMayBeFollowed(.noEffect))
        #expect(!Session.strokeMayBeFollowed(.cancelledByUser))
        #expect(!Session.strokeMayBeFollowed(.stale("x")))
        #expect(!Session.strokeMayBeFollowed(.occluded("x")))
        #expect(!Session.strokeMayBeFollowed(.blocked("x")))
    }

    @Test("The hands prompt names the new commands and no app")
    func thePrompt() {
        let p = Prompts.developer
        for line in ["path x,y x,y", "hold KEYS x,y", "clicks x,y x,y", "picture=[x,y wxh] scale=s", "drawing surface"] { #expect(p.contains(line)) }
        #expect(Prompts.version == "2026-12-29.6")
    }
}
