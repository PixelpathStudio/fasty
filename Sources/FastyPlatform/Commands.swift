import CoreGraphics
import Foundation

public enum Modifier: String, Sendable, Codable, CaseIterable, Comparable {
    case control, option, shift, command, function
    public static func < (a: Self, b: Self) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// A key with modifiers, e.g. `cmd+shift+s`. `key` is a lowercased name: a single character,
/// or a named key such as `tab`, `return`, `esc`, `left`, `f5`.
public struct KeyChord: Sendable, Equatable, Hashable, Codable, CustomStringConvertible {
    public var modifiers: Set<Modifier>
    public var key: String
    public init(modifiers: Set<Modifier>, key: String) {
        self.modifiers = modifiers
        self.key = key
    }
    public var description: String {
        let mods = modifiers.sorted().map { m -> String in
            switch m {
            case .command: "cmd"
            case .control: "ctrl"
            case .option: "opt"
            case .shift: "shift"
            case .function: "fn"
            }
        }
        return (mods + [key]).joined(separator: "+")
    }
}

/// Where a command acts. Coordinates are in the observation's frame space until the core maps them.
public enum Target: Sendable, Equatable, CustomStringConvertible {
    case element(ElementID)
    case point(CGPoint, expectedLabel: String?)

    public var description: String {
        switch self {
        case .element(let id): id.description
        case .point(let p, let label):
            "\(Int(p.x)),\(Int(p.y))" + (label.map { " \"\($0)\"" } ?? "")
        }
    }
}

public enum ScrollDirection: String, Sendable, Codable, CaseIterable {
    case up, down, left, right
}

public enum LookScope: Sendable, Equatable, CustomStringConvertible {
    case normal, full, pixels, menubar, all
    case app(String)

    public var description: String {
        switch self {
        case .normal: "look"
        case .full: "look full"
        case .pixels: "look pixels"
        case .menubar: "look menubar"
        case .all: "look all"
        case .app(let name): "look app \"\(name)\""
        }
    }
}

public enum OpenKind: String, Sendable, Codable, CaseIterable {
    case app, url, file
}

/// A change of how a window is arranged, declared as its own command (THIRD_RUN_PLAN L10).
public enum WindowAct: Sendable, Equatable {
    case fullScreen, exitFullScreen
    case minimise, restore
    case zoom
    /// The window's new frame: in the observation's frame as written, in global points as performed.
    case move(CGRect)

    /// The word it is written with.
    public var word: String {
        switch self {
        case .fullScreen: "fullscreen"
        case .exitFullScreen: "exitfullscreen"
        case .minimise: "minimise"
        case .restore: "restore"
        case .zoom: "zoom"
        case .move: "move"
        }
    }
}

/// What a mark on the stage is on: something of the look, words that show on the page, or a part
/// of the drawn idea by its name.
public enum StageTarget: Sendable, Equatable {
    case screen(Target)
    /// The very words, as they stand on the page.
    case words(String)
    case node(String)
}

/// One line for the stage (STAGE_PLAN 3.3): what Fasty shows over the screen while it explains.
/// It touches no app: it needs no pointer, no keyboard and no other task's leave.
public enum StageCommand: Sendable, Equatable {
    public enum Mark: String, Sendable, CaseIterable { case circle, box, underline, highlight, cross, write }

    /// The screen goes dark and these parts stay clear.
    case spot([StageTarget], String?)
    case mark(Mark, StageTarget, String?, StageTone? = nil)
    case arrow(StageTarget, StageTarget, String?, StageTone? = nil)
    /// A freehand stroke, in the observation's frame.
    case pen([CGPoint])
    /// A picture begins: its kind and its name.
    case picture(StageIdea.Kind, String?)
    case axis(StageIdea.Axis)
    /// A part of a drawn idea. Fasty places it.
    case node(StageIdea.Node)
    case link(StageIdea.Link)
    /// The amount of a chart's part, and the finding it is from.
    case value(String, Double, unit: String?, finding: Int?)
    /// The line told with the marks above it; the marks after it wait for it.
    case beat(String)
    /// What was drawn goes when what was told before is over.
    case clear

    public var name: String {
        switch self {
        case .spot: "spot"
        case .mark(let m, _, _, _): m.rawValue
        case .arrow: "arrow"
        case .pen: "pen"
        case .picture: "picture"
        case .axis: "axis"
        case .node: "node"
        case .link: "link"
        case .value: "value"
        case .beat: "beat"
        case .clear: "clear"
        }
    }

    /// What it is on.
    public var targets: [StageTarget] {
        switch self {
        case .spot(let t, _): t
        case .mark(_, let t, _, _): [t]
        case .arrow(let a, let b, _, _): [a, b]
        case .pen, .picture, .axis, .node, .link, .value, .beat, .clear: []
        }
    }
}

/// One thing a `readpage` is asked to read besides the page in the window (SECOND_RUN_PLAN
/// 3.D): a link of the current look, by its element id, or an address.
public enum ReadTarget: Sendable, Equatable, CustomStringConvertible {
    case link(ElementID)
    case address(String)

    public var description: String {
        switch self {
        case .link(let id): id.description
        case .address(let a): "\"\(a)\""
        }
    }
}

/// One Fasty Command Language verb with its arguments (plan 6.2).
public enum Verb: Sendable, Equatable {
    case say(String)
    case click(Target)
    case doubleClick(Target)
    case rightClick(Target)
    case type(String)
    case key([KeyChord])
    case scroll(Target, ScrollDirection, Int)
    case reveal(ElementID)
    case drag(Target, Target)
    /// One stroke through several points of the observation's frame (SMART_DESIGN_PLAN 5.6):
    /// press at the first, move through the rest, release at the last.
    case path([CGPoint])
    /// The same stroke with modifier keys held from before the press until after the release.
    /// With one point it is a click with the keys held.
    case hold(Set<Modifier>, [CGPoint])
    /// A click at each point in turn, with no look between them.
    case clicks([CGPoint])
    case set(ElementID, String)
    case menu([String])
    /// The one command that changes how the task's window is arranged (THIRD_RUN_PLAN L10),
    /// for when the owner's words ask for it. With a target: the control of a page or an app
    /// that puts its own content into full screen, or takes it out, pressed as that.
    case window(WindowAct, Target?)
    case open(OpenKind, String)
    case read(ElementID)
    /// `read f7`: a finding of the task's own, whole, from its record. Nothing is opened for it.
    case readFound(Int)
    /// The one wait (SMART_DESIGN_PLAN 5.12): returns when the target window has changed and gone
    /// still, at once if it is already still, after 10 s at most. It never fails a script.
    case wait
    /// `wait change`: something the task waits for is not there yet (a button that will appear, an
    /// answer that will come). Returns as soon as the window has changed since the look the step
    /// was planned from, after 10 s at most.
    case waitForChange
    case look(LookScope)
    /// Fasty's own drawing over the screen, for explaining (STAGE_PLAN).
    case stage(StageCommand)
    /// Something seen on screen that the task will need later: kept as a finding of the task,
    /// with the window it was seen in (`TaskItem.found`).
    case note(key: String, value: String)
    /// A question, with the likely answers the user can pick.
    case ask(String, options: [String] = [])
    /// The task says it is over, and declares how (THIRD_RUN_PLAN H): the summary for the user,
    /// the state, and for a result with gaps what is missing or was left out.
    case done(String, state: DoneState = .met, gap: String? = nil)
    /// Row N is done. `evidence`: the numbers of the findings that show it (f3 is 3); `made`:
    /// what the row made, by name (a file, a page). The hands report a row's state and point
    /// at what shows it: they never write what was found into the row (SECOND_RUN_PLAN 3.C).
    case tick(Int, evidence: [Int] = [], made: String? = nil)
    /// The user's words that were added as addition N are separate work: they leave this task
    /// and become a task of their own, which starts at once beside this one when a place is free.
    case queue(Int)
    /// Row N can't be done, and why.
    case drop(Int, String)
    /// A fact the user told Fasty, kept across tasks: who or what, and what it means. Saved only
    /// when both are in the user's own words (memory plan, layer 4).
    case remember(key: String, value: String)
    /// The user asked Fasty to forget a fact.
    case forget(String)
    /// The user asked for something at a set time: `at` is that time as "YYYY-MM-DD HH:MM",
    /// local. `remind`: `text` is said to the user then; otherwise `text` is a request that
    /// runs then, as if the user said it.
    case later(at: String, text: String, remind: Bool)
    /// First line only: the words were not said to Fasty (final plan 5.7).
    case notForMe
    /// First line only: the request needs thought before it can be done well (SMART_DESIGN_PLAN
    /// 5.2). The thinker starts beside the hands; the script goes on.
    case think
    /// Reading in full, as one operation over a list (SMART_DESIGN_PLAN 5.5, SECOND_RUN_PLAN
    /// 3.D). No targets: the page in the task's window. With targets: each is opened as a tab
    /// of the task's window, on screen, read when it has loaded, and the window goes back to
    /// the tab it started from.
    case readPage([ReadTarget])
    /// Piece `piece` of page `page` of the reading done last (pages count from 1), as text.
    case readPiece(page: Int, piece: Int)
    /// Closes the tabs Fasty itself opened (SPEED_PLAN 3.2): all of them, or those of task
    /// `task`, without the ones named by address or title.
    case closeTabs(task: Int?, except: [String])
    /// The step in hand of row N is done (SMART_DESIGN_PLAN 5.9).
    case step(Int)
    /// The step in hand of row N can't be done, and why.
    case skipStep(Int, String)

    /// The verb name as written in the command language.
    public var name: String {
        switch self {
        case .say: "say"
        case .click: "click"
        case .doubleClick: "dclick"
        case .rightClick: "rclick"
        case .type: "type"
        case .key: "key"
        case .scroll: "scroll"
        case .reveal: "reveal"
        case .drag: "drag"
        case .path: "path"
        case .hold: "hold"
        case .clicks: "clicks"
        case .set: "set"
        case .menu: "menu"
        case .window: "window"
        case .open: "open"
        case .read, .readFound: "read"
        case .wait, .waitForChange: "wait"
        case .look: "look"
        case .stage(let s): s.name
        case .note: "note"
        case .ask: "ask"
        case .done: "done"
        case .tick: "tick"
        case .queue: "queue"
        case .drop: "drop"
        case .remember: "remember"
        case .forget: "forget"
        case .later(_, _, let remind): remind ? "remind" : "later"
        case .notForMe: "notforme"
        case .think: "think"
        case .readPage, .readPiece: "readpage"
        case .closeTabs: "closetabs"
        case .step: "step"
        case .skipStep: "skipstep"
        }
    }

    /// Verbs that end a batch: the model needs to see something or hand control back.
    public var endsBatch: Bool {
        switch self {
        case .look, .read, .readFound, .readPage, .readPiece, .ask, .done, .notForMe: true
        default: false
        }
    }

    /// Verbs that change nothing outside Fasty's own overlay and memory. A `readpage` over a
    /// list counts as one: the tabs it opens are opened by `open url` steps of its own, each of
    /// which passes every check an `open` of the hands' passes.
    public var isReadOnly: Bool {
        switch self {
        case .say, .look, .read, .wait, .waitForChange, .stage, .note, .ask, .done, .tick, .drop, .queue, .remember, .forget, .later, .notForMe,
             .think, .readFound, .readPage, .readPiece, .step, .skipStep: true
        default: false
        }
    }

    /// It may put something else on the screen than what shows: a page scrolls or opens. Reading
    /// pages opens them, though it does nothing to them.
    public var changesTheScreen: Bool {
        if case .readPage = self { return true }
        return !isReadOnly
    }

    /// It puts another page or app where one shows: what was there is gone from sight.
    public var opensAnother: Bool {
        switch self {
        case .open, .readPage: true
        default: false
        }
    }

    /// Element ids the verb refers to.
    public var elementTargets: [ElementID] {
        func ids(_ t: Target) -> [ElementID] {
            if case .element(let id) = t { return [id] }
            return []
        }
        switch self {
        case .click(let t), .doubleClick(let t), .rightClick(let t), .scroll(let t, _, _): return ids(t)
        case .drag(let a, let b): return ids(a) + ids(b)
        case .window(_, let t?): return ids(t)
        case .reveal(let id), .set(let id, _), .read(let id): return [id]
        case .readPage(let targets):
            return targets.compactMap { if case .link(let id) = $0 { id } else { nil } }
        case .stage(let s): return s.targets.flatMap { if case .screen(let t) = $0 { ids(t) } else { [ElementID]() } }
        default: return []
        }
    }

    /// The primary target, if the verb has one.
    /// The same verb aimed at another target; nil for verbs whose target must be an element.
    public func replacingPrimaryTarget(_ t: Target) -> Verb? {
        switch self {
        case .click: .click(t)
        case .doubleClick: .doubleClick(t)
        case .rightClick: .rightClick(t)
        case .scroll(_, let d, let n): .scroll(t, d, n)
        case .drag(_, let to): .drag(t, to)
        case .window(let act, .some): .window(act, t)
        default: nil
        }
    }

    /// Every point of the observation's frame the pointer is pressed at or moved through, in
    /// order: each one passes the checks a single click's point does (SMART_DESIGN_PLAN 5.4).
    /// Empty for a verb that acts on elements only, and for scrolling (which presses nothing).
    public var pointerPoints: [CGPoint] {
        func point(_ t: Target) -> [CGPoint] {
            if case .point(let p, _) = t { return [p] }
            return []
        }
        switch self {
        case .click(let t), .doubleClick(let t), .rightClick(let t): return point(t)
        case .window(_, let t?): return point(t)
        case .drag(let a, let b): return point(a) + point(b)
        case .path(let points), .hold(_, let points), .clicks(let points): return points
        default: return []
        }
    }

    /// A stroke or a click sequence: one action that presses at several places.
    public var isStroke: Bool {
        switch self {
        case .path, .hold, .clicks: true
        case .drag(.point, .point): true
        default: false
        }
    }

    public var primaryTarget: Target? {
        switch self {
        case .click(let t), .doubleClick(let t), .rightClick(let t), .scroll(let t, _, _), .drag(let t, _): t
        case .window(_, let t): t
        case .path(let points), .hold(_, let points), .clicks(let points): points.first.map { .point($0, expectedLabel: nil) }
        case .reveal(let id), .set(let id, _), .read(let id): .element(id)
        default: nil
        }
    }
}

/// How a task said it ended (THIRD_RUN_PLAN H): what `done` declares.
public enum DoneState: String, Sendable, Codable, Equatable {
    /// What was asked is there.
    case met
    /// It is there, with a part missing or left out, which is named.
    case gaps
    /// It is not there: nothing was done, or what was done is not what was asked.
    case notMet
}

/// Risk classes from plan 9.1.
public enum RiskClass: Int, Sendable, Codable, Comparable, CaseIterable, CustomStringConvertible {
    case r0 = 0, r1, r2, r3, r4
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    public var description: String { "R\(rawValue)" }
    public func raised(by n: Int = 1) -> RiskClass { RiskClass(rawValue: min(rawValue + n, 4)) ?? .r4 }
}

public struct Command: Sendable, Identifiable, Equatable {
    public let id: CommandID
    public let observation: ObservationID
    public let verb: Verb
    /// The source line, for traces and confirmation cards.
    public let line: String
    public let receivedAt: MonoInstant
    public var risk: RiskClass
    public var riskReasons: [String]

    public init(id: CommandID, observation: ObservationID, verb: Verb, line: String,
                receivedAt: MonoInstant = .now, risk: RiskClass = .r1, riskReasons: [String] = []) {
        self.id = id
        self.observation = observation
        self.verb = verb
        self.line = line
        self.receivedAt = receivedAt
        self.risk = risk
        self.riskReasons = riskReasons
    }
}

public enum Outcome: Sendable, Equatable, CustomStringConvertible {
    case ok
    case stale(String)
    case occluded(String)
    case blocked(String)
    /// Something Fasty can route around stood in the way of the step for a few seconds
    /// (another task has the pointer and keyboard or the app, a full-screen window that is
    /// not the task's is in front). Nothing was refused: the goal stays, by another route.
    /// `blocked` is a refusal, after which the goal is left.
    case busy(String)
    case declined
    case noEffect
    case failed(String)
    case cancelledByUser
    case unsupported(String)
    case skipped(String)

    public var isOK: Bool { self == .ok }

    public var description: String {
        switch self {
        case .ok: "ok"
        case .stale(let r): "stale: \(r)"
        case .occluded(let r): "occluded: \(r)"
        case .blocked(let r): "blocked: \(r)"
        case .busy(let r): "busy: \(r)"
        case .declined: "declined by user"
        case .noEffect: "no effect"
        case .failed(let r): "failed: \(r)"
        case .cancelledByUser: "cancelled: user took over"
        case .unsupported(let r): "unsupported: \(r)"
        case .skipped(let r): "skipped: \(r)"
        }
    }
}

public struct CommandResult: Sendable, Equatable {
    public let id: CommandID
    public let line: String
    public var outcome: Outcome
    /// Extra text for the model: a value read, an accessibility diff, a remediation hint.
    public var detail: String?
    public let startedAt: MonoInstant
    public var finishedAt: MonoInstant
    public var heldModifiers: Set<Modifier>
    /// The risk class the safety gate gave the command, when it reached the gate (plan 6.3).
    public var risk: RiskClass?
    public var riskReasons: [String] = []

    public init(id: CommandID, line: String, outcome: Outcome, detail: String? = nil,
                startedAt: MonoInstant, finishedAt: MonoInstant = .now, heldModifiers: Set<Modifier> = []) {
        self.id = id
        self.line = line
        self.outcome = outcome
        self.detail = detail
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.heldModifiers = heldModifiers
    }
}
