import CoreGraphics
import FastyPlatform
import Foundation

/// What the machine looks like right now, gathered just before a command runs.
public struct LiveState: Sendable {
    public var physicalInputCount: Int
    public var displayGeneration: Int
    public var spaceGeneration: Int
    public var frontmostPID: pid_t?
    public var targetWindowNumber: Int?
    /// The app in front is one of the task's windows (or the task's windows are not known). When
    /// it isn't, and it was already in front at the look, your input went to your own app: the
    /// task's windows beside it are as they were (VISIBLE_MULTITASK_PLAN 9).
    public var frontIsTasks: Bool
    /// The target window's frame now, how far its main scroll area is scrolled, and how many
    /// sheets and child windows the app has over it (nil: not known, so not compared).
    public var windowFrame: CGRect?
    public var scrollPosition: Double?
    public var childWindows: Int?
    public init(physicalInputCount: Int, displayGeneration: Int, spaceGeneration: Int, frontmostPID: pid_t?, targetWindowNumber: Int?,
                frontIsTasks: Bool = true, windowFrame: CGRect? = nil, scrollPosition: Double? = nil, childWindows: Int? = nil) {
        self.windowFrame = windowFrame
        self.scrollPosition = scrollPosition
        self.childWindows = childWindows
        self.physicalInputCount = physicalInputCount
        self.displayGeneration = displayGeneration
        self.spaceGeneration = spaceGeneration
        self.frontmostPID = frontmostPID
        self.targetWindowNumber = targetWindowNumber
        self.frontIsTasks = frontIsTasks
    }
}

/// Decides whether a command may still run against the observation it was planned on
/// (plan 5.5). Pure logic; the session gathers the inputs.
public struct FreshnessGate: Sendable {
    public init() {}

    /// Returns nil if the command may run, or the reason it is stale. `pointer`: the command
    /// presses at a point of the look's frame, which is only where the look showed it while the
    /// window has not moved, changed size or scrolled.
    public func check(baseline: FreshnessFingerprint, live: LiveState, pointer: Bool = false) -> String? {
        let frontChanged = (baseline.frontPID ?? baseline.targetPID).map { was in live.frontmostPID.map { $0 != was } ?? false } ?? false
        if live.physicalInputCount != baseline.physicalInputCount, live.frontIsTasks || frontChanged {
            return "the user used the mouse or keyboard after the observation"
        }
        if live.displayGeneration != baseline.displayGeneration {
            return "the display arrangement changed"
        }
        if live.spaceGeneration != baseline.spaceGeneration {
            return "the Space changed"
        }
        // The app the step acts in coming to the front is no change to it: an app that was just
        // opened shows its window first and is in front a moment later (28 Dec, on a slow Mac).
        // Your own click that brought it there is caught above, by the input count.
        if let was = baseline.frontPID ?? baseline.targetPID, let f = live.frontmostPID, f != was, f != baseline.targetPID {
            return "a different app became frontmost"
        }
        if let w = baseline.targetWindowNumber, let lw = live.targetWindowNumber, w != lw {
            return "the target window changed"
        }
        if let was = baseline.childWindows, let now = live.childWindows, was != now {
            return now > was ? "a sheet or another window of the app opened over the target window"
                             : "a sheet or another window of the app closed"
        }
        if pointer {
            if let was = baseline.windowFrame, let now = live.windowFrame, !Self.sameFrame(was, now) {
                return "the target window moved or changed size, so the points of the look are no longer where it showed them"
            }
            if let was = baseline.scrollPosition, let now = live.scrollPosition, abs(was - now) > Self.scrollTolerance {
                return "the target window scrolled, so the points of the look are no longer where it showed them"
            }
        }
        return nil
    }

    /// How far a scroll position (0…1) may differ and still be the same place.
    public static let scrollTolerance = 0.002

    static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    // MARK: - A point is bound to the thing the look showed there (SECOND_RUN_PLAN A3)

    /// Everything the decision on one point of a pointer command needs: what the look showed at
    /// the point, and what is there now.
    public struct PointEvidence: Sendable {
        /// The point, in global points.
        public var point: CGPoint
        /// The smallest element the look listed at the point (nil: none, a bare place).
        public var looked: ElementSummary?
        /// That element as it is now (nil: it no longer exists, or there was none).
        public var lookedNow: ElementSummary?
        /// The element at the point now.
        public var found: ElementSummary?
        /// `found` as the look listed it (nil: the look did not list it).
        public var foundAtLook: ElementSummary?
        /// Whether the picture around the point differs from the look's (nil: no picture to compare).
        public var pictureDiffers: Bool?
        /// The point lies in a box Fasty itself drew or typed in since the look.
        public var owned: Bool
        /// A mail, messaging or payment context, or a task that was not clearly the user's:
        /// nothing is followed or excused there.
        public var strict: Bool
        /// The window moved, changed size or scrolled since the look: the point is no longer
        /// where the look showed it, so only the thing itself can be pressed.
        public var windowMoved: Bool

        public init(point: CGPoint, looked: ElementSummary? = nil, lookedNow: ElementSummary? = nil, found: ElementSummary? = nil,
                    foundAtLook: ElementSummary? = nil, pictureDiffers: Bool? = nil, owned: Bool = false, strict: Bool = false,
                    windowMoved: Bool = false) {
            self.point = point
            self.looked = looked
            self.lookedNow = lookedNow
            self.found = found
            self.foundAtLook = foundAtLook
            self.pictureDiffers = pictureDiffers
            self.owned = owned
            self.strict = strict
            self.windowMoved = windowMoved
        }
    }

    /// Why a point was refused.
    public enum RefusalKind: String, Sendable, Equatable {
        /// Another thing is at the point than the look showed there.
        case different
        /// The thing the look showed is there no longer, and nothing the look knew took its place.
        case gone
        /// The thing is still there, elsewhere; it was not followed (a strict context, or a stroke).
        case moved
        /// A bare place whose picture is not what the look showed.
        case picture
        /// The window moved or scrolled, and the point had no element to follow.
        case windowMoved
        /// The label the command expected is not the label of what is there.
        case label
    }

    public struct PointRefusal: Sendable, Equatable {
        public var kind: RefusalKind
        /// What the look showed at the point, and where that thing is now if it still exists.
        public var looked: ElementSummary?
        public var lookedNow: ElementSummary?
        /// What is at the point now.
        public var now: ElementSummary?

        public init(kind: RefusalKind, looked: ElementSummary? = nil, lookedNow: ElementSummary? = nil, now: ElementSummary? = nil) {
            self.kind = kind
            self.looked = looked
            self.lookedNow = lookedNow
            self.now = now
        }
    }

    public enum PointVerdict: Sendable, Equatable {
        /// The same thing is at the point: press there. The element found, if any.
        case press(ElementSummary?)
        /// The thing the look showed there has moved: press it where it is now.
        case follow(ElementSummary)
        case refuse(PointRefusal)
    }

    /// The decision on one point (SECOND_RUN_PLAN A3). A click is bound to the thing, not to
    /// stillness: what changed around the point does not matter, only whether the thing the look
    /// showed there is the thing that would be pressed now.
    ///
    /// By the tree first: the element at the point is one the look showed at the point, or is
    /// part of it, or the one the look showed is still exactly there. Where the look listed no
    /// element at the point (a canvas, a page drawn without accessibility), by the picture: the
    /// place looks as it did. A place Fasty itself drew or typed on since the look is expected
    /// to look different.
    public func decide(_ e: PointEvidence) -> PointVerdict {
        if e.windowMoved {
            if e.looked != nil, let live = e.lookedNow, !e.strict, Self.pressable(at: live) { return .follow(live) }
            return .refuse(PointRefusal(kind: e.looked != nil && e.lookedNow != nil ? .moved : .windowMoved, looked: e.looked, lookedNow: e.lookedNow, now: e.found))
        }
        if let l = e.looked {
            // The element under the point is the one the look showed there.
            if let f = e.found, f.id == l.id { return .press(f) }
            guard let live = e.lookedNow else {
                return .refuse(PointRefusal(kind: e.found == nil ? .gone : .different, looked: l, now: e.found))
            }
            if Self.sameFrame(live.frame, l.frame, tolerance: Self.frameTolerance), live.frame.contains(e.point) {
                // Still exactly there. What the hit test gives must be a part of it, a container
                // around it, or something the look also showed at this point: anything else
                // lies over it now.
                guard let f = e.found else { return .press(live) }
                let wasHere = e.foundAtLook.map { $0.frame.contains(e.point) } ?? false
                return wasHere || Self.related(f, to: live) ? .press(f) : .refuse(PointRefusal(kind: .different, looked: l, lookedNow: live, now: f))
            }
            if !e.strict, Self.pressable(at: live) { return .follow(live) }
            return .refuse(PointRefusal(kind: .moved, looked: l, lookedNow: live, now: e.found))
        }
        // Nothing the look listed was at the point. An element the look listed elsewhere is
        // under it now: it moved here.
        if let f = e.found, e.foundAtLook != nil { return .refuse(PointRefusal(kind: .different, now: f)) }
        switch e.pictureDiffers {
        case .some(true):
            if e.owned, !e.strict { return .press(e.found) }
            return .refuse(PointRefusal(kind: .picture, now: e.found))
        default:
            // The same picture, or no picture to compare (no screen capture): the structural
            // checks have passed, and nothing says the place is another.
            return .press(e.found)
        }
    }

    /// How far (points) an element's frame may differ and still be in the same place.
    public static let frameTolerance: CGFloat = 2

    static func sameFrame(_ a: CGRect, _ b: CGRect, tolerance t: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= t && abs(a.minY - b.minY) <= t && abs(a.width - b.width) <= t && abs(a.height - b.height) <= t
    }

    /// An element with a place on screen to press.
    static func pressable(at e: ElementSummary) -> Bool { e.frame.width >= 2 && e.frame.height >= 2 }

    /// Whether the element a hit test gives is the listed one, a part of it (the text inside a
    /// link), or a container around it that cannot itself be pressed.
    static func related(_ found: ElementSummary, to listed: ElementSummary) -> Bool {
        if found.id == listed.id { return true }
        if listed.frame.insetBy(dx: -frameTolerance, dy: -frameTolerance).contains(found.frame) { return true }
        return found.frame.insetBy(dx: -frameTolerance, dy: -frameTolerance).contains(listed.frame) && !isPressable(found)
    }

    /// What the look listed at a point: the smallest element whose frame holds it. Text read
    /// from the picture is not an element of the app and is left out.
    public static func listed(at point: CGPoint, in elements: [ElementID: ElementSummary]) -> ElementSummary? {
        elements.values.filter { $0.subrole != "FastySeenText" && $0.frame.contains(point) && $0.frame.width > 0 && $0.frame.height > 0 }
            .min { a, b in
                let x = a.frame.width * a.frame.height, y = b.frame.width * b.frame.height
                return x != y ? x < y : a.id.raw < b.id.raw
            }
    }

    /// Whether a point lies in one of the boxes Fasty drew or typed in.
    public static func isOwned(_ p: CGPoint, by owned: [CGRect]) -> Bool { owned.contains { $0.contains(p) } }

    /// The key one target goes by when its refusals are counted: the element the look showed
    /// there, else the place (to 24 points, so a point a little beside it is the same target).
    public static func targetKey(point: CGPoint, looked: ElementSummary?) -> String {
        if let looked { return "\(looked.id)" }
        return "at \(Int((point.x / 24).rounded())),\(Int((point.y / 24).rounded()))"
    }

    /// The box Fasty owns after pressing at these points (a stroke's bounding box, a click's
    /// place): what it drew shows there, a little wider than the points themselves.
    public static let ownedMargin: CGFloat = 32

    public static func ownedBox(of points: [CGPoint]) -> CGRect? {
        guard let first = points.first else { return nil }
        var box = CGRect(origin: first, size: .zero)
        for p in points.dropFirst() { box = box.union(CGRect(origin: p, size: .zero)) }
        return box.insetBy(dx: -ownedMargin, dy: -ownedMargin)
    }

    /// Roles a press acts on. With one of these at a point, nothing about the point is relaxed.
    static let pressableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBarItem", "AXPopUpButton", "AXMenuButton",
        "AXLink", "AXTab", "AXDisclosureTriangle", "AXDockItem", "AXSwitch", "AXToggle", "AXIncrementor", "AXStepper",
        "AXSegmentedControl", "AXColorWell", "AXSlider", "AXComboBox",
    ]

    /// Whether an element can be pressed: by its role, or because it offers a press action.
    public static func isPressable(_ e: ElementSummary?) -> Bool {
        guard let e else { return false }
        return pressableRoles.contains(e.role) || e.actions.contains("AXPress")
    }

    /// Whether an element says what it is: a label, a value or an identifier to match against.
    public static func isLabelled(_ e: ElementSummary?) -> Bool {
        guard let e else { return false }
        return ![e.label, e.value ?? "", e.identifier ?? ""].allSatisfy { normalize($0).isEmpty }
    }

    /// Whether the label check refuses a point: only where a labelled element exists at the
    /// point and its label is not the expected one. A bare place on a canvas has nothing to match.
    public static func labelRefuses(expected: String?, found: ElementSummary?) -> Bool {
        guard let expected, !normalize(expected).isEmpty, isLabelled(found) else { return false }
        return !labelMatches(expected: expected, found: found)
    }

    /// Whether the expected label (from `click x,y "Label"`) matches the element found there.
    public static func labelMatches(expected: String, found: ElementSummary?) -> Bool {
        guard let found else { return false }
        let e = normalize(expected)
        if e.isEmpty { return true }
        let candidates = [found.label, found.value ?? "", found.identifier ?? ""].map(normalize)
        return candidates.contains { !$0.isEmpty && ($0.contains(e) || e.contains($0)) }
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}
