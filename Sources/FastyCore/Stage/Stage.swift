import CoreGraphics
import FastyPlatform
import Foundation

/// What one end of a mark is on.
public enum StageEnd: Sendable, Equatable {
    /// A place on the screen, by its number among the part's pins.
    case pin(Int)
    /// A part of the drawn idea.
    case node(String)
}

/// One thing of a beat.
public enum StageItem: Sendable, Equatable {
    case spot([StageEnd], String?)
    case mark(StageCommand.Mark, StageEnd, String?, StageTone? = nil)
    case arrow(StageEnd, StageEnd, String?, StageTone? = nil)
    /// A stroke on a pin, its points from the pin's upper left.
    case pen(Int, [CGPoint])
    case node(StageIdea.Node)
    case link(StageIdea.Link)
    case picture(StageIdea.Kind, String?)
    case axis(StageIdea.Axis)
    case value(StageIdea.Value)

    var words: String {
        switch self {
        case .spot(_, let s), .mark(_, _, let s, _), .arrow(_, _, let s, _), .picture(_, let s): s ?? ""
        case .pen: ""
        case .axis(let a): [a.low, a.high, a.name ?? ""].joined(separator: " ")
        case .value(let v): v.written
        case .node(let n): n.text
        case .link(let l): l.text ?? ""
        }
    }

    /// A mark on the screen or on a part, and no part of the drawn idea itself.
    var isOnScreen: Bool {
        switch self {
        case .spot, .mark, .arrow, .pen: true
        case .node, .link, .picture, .axis, .value: false
        }
    }

    var ends: [StageEnd] {
        switch self {
        case .spot(let e, _): e
        case .mark(_, let e, _, _): [e]
        case .arrow(let a, let b, _, _): [a, b]
        case .pen(let p, _): [.pin(p)]
        case .node, .link, .picture, .axis, .value: []
        }
    }
}

/// Marks and the line said with them.
public struct StageBeat: Sendable, Equatable {
    public var items: [StageItem] = []
    public var line: String?
    /// Its line was written: nothing more is added to it.
    public var closed = false
    /// What was drawn before it goes when it begins.
    public var clears = false
    var isEmpty: Bool { items.isEmpty && line == nil }

    /// What it drew, in words: the record of the task says it with the line.
    public var drew: String {
        var out: [String] = []
        func add(_ what: String, _ of: [String]) { if !of.isEmpty { out.append(what + " " + of.joined(separator: ", ")) } }
        add("a picture:", items.compactMap { if case .picture(let k, let t) = $0 { k.rawValue + (t.map { " \"\($0)\"" } ?? "") } else { nil } })
        add("parts", items.compactMap { if case .node(let n) = $0 { "\"\(n.text)\"" } else { nil } })
        add("connections", items.compactMap { if case .link(let l) = $0 { "\(l.from) to \(l.to)" } else { nil } })
        add("amounts", items.compactMap { if case .value(let v) = $0 { "\(v.name) \(v.written)" } else { nil } })
        let marks = items.count(where: \.isOnScreen)
        if marks > 0 { out.append("\(marks) mark\(marks == 1 ? "" : "s") on the screen") }
        return out.joined(separator: "; ")
    }
}

/// A place on the screen that marks are on (STAGE_PLAN 8.7): an element, whose frame is read
/// again and again, or a place in a window, which moves with it and is over when the picture
/// beneath it changes.
public struct StagePin: Sendable, Equatable {
    public var element: ElementID?
    /// Where it is now (global points).
    public var frame: CGRect
    /// The window it is in, that window's frame, and the part of it that shows it (a scroll
    /// area): out of that part it is not seen.
    public var window: Int?
    public var windowFrame: CGRect?
    public var clip: CGRect?
    /// What a place looked like when it was marked.
    public var picture: PictureSnapshot?
    /// The lines of the words it is on, from the frame's upper left. Empty: the whole of it.
    public var lines: [CGRect] = []
    /// The words of the page it is on.
    public var words: String?
    /// The text of the element it is on, to know it again when the page makes itself anew.
    public var text: String?
    /// The app it is in.
    public var pid: pid_t?
    /// Nobody said yet where in the element they stand: they are looked for in the picture once
    /// they show.
    public var unread = false
    /// The site of the page it is on.
    public var site: String?
    /// Seen now: in its window, with nothing over it.
    public var visible = true
    /// Something on its own page lies over it: a pop-up, a banner.
    public var covered = false
    /// It is not there any more, and does not come back.
    public var gone = false
    public init(element: ElementID? = nil, frame: CGRect, window: Int? = nil, windowFrame: CGRect? = nil, clip: CGRect? = nil, picture: PictureSnapshot? = nil) {
        self.element = element
        self.frame = frame
        self.window = window
        self.windowFrame = windowFrame
        self.clip = clip
        self.picture = picture
    }
    var shows: Bool { visible && !covered && !gone }
    /// The lines of its words on the screen, or the whole of it.
    var places: [CGRect] { lines.isEmpty ? [frame] : lines.map { $0.offsetBy(dx: frame.minX, dy: frame.minY) } }
    /// What marks are drawn on.
    var place: CGRect { places.dropFirst().reduce(places[0]) { $0.union($1) } }
}

/// One task's explanation: its beats, and how far they were told.
public struct StagePart: Sendable, Equatable {
    public let task: UUID
    public var beats: [StageBeat] = []
    public var pins: [Int: StagePin] = [:]
    /// The display its idea is drawn on.
    public var display: CGRect
    public var usable: CGRect
    /// Where the page that is explained is empty.
    public internal(set) var room: StageRoom?
    /// The beat being told.
    public internal(set) var now = 0
    enum Line: Equatable { case waiting, reading, said }
    var line = Line.waiting
    /// Seconds this beat has been told, and seconds since it was over.
    var passed = 0.0
    var rested = 0.0
    /// The owner used the Mac under the shade: it is not dark until a later beat.
    var lifted = false
    /// It was told and has left the screen; another beat brings it back.
    public internal(set) var asleep = false
    /// The owner ended it: nothing of it shows until they ask for more.
    public internal(set) var dismissed = false

    /// The lines said so far, the one being said counted.
    public var told: [String] { beats.prefix(now + 1).compactMap(\.line) }

    /// It says something, and does not only point.
    public var explains: Bool { beats.contains { $0.line != nil } }
    /// Every beat was told.
    var over: Bool { now >= beats.count || (line == .said && !beats.dropFirst(now + 1).contains { !$0.isEmpty }) }

    /// Something of an idea was drawn since its last `clear`.
    var hasDrawing: Bool {
        let from = beats.lastIndex(where: \.clears) ?? 0
        return beats[min(from, beats.count)...].contains { $0.items.contains { !$0.isOnScreen } }
    }

    /// Something shows since its last `clear` that a new picture would lie over: an idea, or
    /// what earlier lines pointed at. What comes with the picture in one beat stays with it.
    var hasEarlier: Bool {
        let from = beats.lastIndex(where: \.clears) ?? 0
        return hasDrawing || beats[min(from, beats.count)...].contains { $0.closed && !$0.items.isEmpty }
    }

    /// The beats of each picture that was drawn, one after the other: a `clear` ends one.
    var drawings: [Range<Int>] {
        let starts = beats.indices.filter { $0 == 0 || beats[$0].clears }
        return zip(starts, starts.dropFirst() + [beats.count]).map { $0..<$1 }.filter { r in beats[r].contains { $0.items.contains { !$0.isOnScreen } } }
    }

    /// The beats of a picture that are about the drawing: a line about the page shown between them
    /// is not the drawing's. A line with no marks goes with the one before it.
    func aboutDrawing(_ r: Range<Int>) -> [Int] {
        var drawn = false
        return r.filter { b in
            let items = beats[b].items
            if !items.isEmpty { drawn = items.contains { i in !i.isOnScreen || i.ends.contains { if case .node = $0 { true } else { false } } } }
            return drawn
        }
    }

    /// One of its pictures as it is when all of it was told, and nothing else.
    func whole(_ r: Range<Int>) -> StagePart {
        var p = StagePart(task: task, display: display, usable: usable)
        p.beats = [StageBeat(items: beats[r].flatMap(\.items).filter { !$0.isOnScreen })]
        return p
    }

    /// The idea as far as it is written, from its last `clear` on.
    var board: StageIdea {
        let from = beats.lastIndex(where: \.clears) ?? 0
        return StageComposer.idea(of: beats[min(from, beats.count)...].flatMap(\.items))
    }

    /// The names of the idea's parts that are on it, from its last `clear` on.
    public var names: [String] {
        let from = beats.lastIndex(where: \.clears) ?? 0
        return beats[min(from, beats.count)...].flatMap(\.items).compactMap { if case .node(let n) = $0 { n.name } else { nil } }
    }
}

/// The one stage of the screen (STAGE_PLAN 3.1, 8.7): the parts of the tasks that explain
/// something, of which one shows and the others wait for it. Pure: it is told how much time
/// went by, and says what is to be said; the session gives it time and reads the screen.
public struct Stage: Sendable, Equatable {
    /// In the order they show; the first is on the screen.
    public private(set) var parts: [StagePart] = []
    /// The owner said "wait".
    public var held = false
    private var pinCount = 0
    /// Goes up with every change of what is shown (`StageView.step`).
    public private(set) var step = 0

    public init() {}

    /// How long what was drawn stays after the last line, and how long marks without a line stay.
    static let restSeconds = 6.0
    static let marksSeconds = 5.0
    /// How long the stage waits for a task that goes on writing.
    static let writingSeconds = 45.0

    /// The time it takes to read `words`, and to look at what they stand by.
    public static func readingSeconds(_ words: String) -> Double {
        min(12, 1.5 + 0.25 * Double(words.split(whereSeparator: \.isWhitespace).count))
    }

    /// How long a beat shows (VISUAL_PLAN 3.1): its line and the words drawn with it are read.
    /// Nothing else holds it.
    static func seconds(_ beat: StageBeat) -> Double {
        guard !beat.isEmpty else { return 0 }
        let words = ([beat.line].compactMap { $0 } + beat.items.map(\.words)).joined(separator: " ")
        return max(readingSeconds(words), beat.line == nil ? marksSeconds : 0)
    }

    /// The part on the screen.
    public var shown: StagePart? { parts.first.flatMap { $0.asleep || $0.dismissed ? nil : $0 } }
    public func part(_ task: UUID) -> StagePart? { parts.first { $0.task == task } }
    private func index(_ task: UUID) -> Int? { parts.firstIndex { $0.task == task } }

    // MARK: What a task writes

    /// Its part, begun when it has none: at the end of the row of those that wait.
    private mutating func open(_ task: UUID, display: CGRect, usable: CGRect) -> Int {
        if let i = index(task) {
            guard parts[i].asleep else { return i }
            // Back again: after those that show or wait.
            var p = parts.remove(at: i)
            p.asleep = false
            p.rested = 0
            let at = parts.firstIndex { $0.asleep || $0.dismissed } ?? parts.count
            parts.insert(p, at: at)
            return at
        }
        let at = parts.firstIndex { $0.asleep || $0.dismissed } ?? parts.count
        parts.insert(StagePart(task: task, display: display, usable: usable), at: at)
        return at
    }

    public mutating func add(_ item: StageItem, pins: [Int: StagePin] = [:], task: UUID, display: CGRect, usable: CGRect) {
        let i = open(task, display: display, usable: usable)
        if parts[i].beats.last?.closed != false { parts[i].beats.append(StageBeat()) }
        parts[i].beats[parts[i].beats.count - 1].items.append(item)
        parts[i].pins.merge(pins) { _, new in new }
        parts[i].rested = 0
        step += 1
    }

    /// The line of the marks written since the last one.
    public mutating func close(_ line: String, task: UUID, display: CGRect, usable: CGRect) {
        let i = open(task, display: display, usable: usable)
        if parts[i].beats.last?.closed != false { parts[i].beats.append(StageBeat()) }
        parts[i].beats[parts[i].beats.count - 1].line = line
        parts[i].beats[parts[i].beats.count - 1].closed = true
        parts[i].rested = 0
        step += 1
    }

    /// The marks written last get no line: they show by themselves.
    public mutating func seal(_ task: UUID) {
        guard let i = index(task), let last = parts[i].beats.last, !last.closed, !last.isEmpty else { return }
        parts[i].beats[parts[i].beats.count - 1].closed = true
        step += 1
    }

    /// What was told leaves the screen: its task moves on. The next beat brings it back.
    public mutating func putAway(_ task: UUID) {
        guard shown?.task == task else { return }
        var p = parts.removeFirst()
        p.asleep = true
        parts.append(p)
        step += 1
    }

    /// What comes next begins on an empty stage.
    public mutating func clear(_ task: UUID) {
        guard let i = index(task), !parts[i].beats.isEmpty else { return }
        parts[i].beats[parts[i].beats.count - 1].closed = true
        var next = StageBeat()
        next.clears = true
        parts[i].beats.append(next)
        step += 1
    }

    public mutating func newPin() -> Int {
        pinCount += 1
        return pinCount
    }

    public mutating func setPins(_ pins: [Int: StagePin], task: UUID) {
        guard let i = index(task) else { return }
        for (k, p) in pins where parts[i].pins[k] != nil { parts[i].pins[k] = p }
    }

    /// Where the page the task explains is empty now.
    public mutating func setRoom(_ room: StageRoom?, task: UUID) {
        if let i = index(task) { parts[i].room = room }
    }

    // MARK: What the owner does

    /// The shade lifts: the owner, or the task itself, uses what is under it.
    public mutating func lift() -> Bool {
        guard shown != nil, !parts[0].lifted else { return false }
        parts[0].lifted = true
        step += 1
        return true
    }

    /// The owner ends what shows. What its task goes on writing for it is not shown
    /// (`welcome`). Another task's explanation that waits for it was not seen: it comes now.
    public mutating func dismiss() {
        guard shown != nil else { return }
        var p = parts.removeFirst()
        p.dismissed = true
        parts.append(p)
        held = false
        step += 1
    }

    /// The task of the one on the screen is paused: one of `others` that waits comes before it.
    /// Returns whether one did.
    public mutating func giveWay(to others: (UUID) -> Bool) -> Bool {
        guard !held, shown != nil, let i = parts.indices.dropFirst().first(where: { !parts[$0].asleep && !parts[$0].dismissed && others(parts[$0].task) }) else { return false }
        parts.insert(parts.remove(at: i), at: 0)
        // Its line was cut: it is said again when it is back.
        if parts[1].line != .said { parts[1].line = .waiting }
        step += 1
        return true
    }

    /// The owner spoke to the task again: what it writes from here on shows.
    public mutating func welcome(_ task: UUID) {
        if shown?.task == task { held = false }
        guard let i = index(task), parts[i].dismissed else { return }
        parts.remove(at: i)
        step += 1
    }

    /// What was not told yet, from beat `from` on, is taken back. Returns its lines.
    public mutating func cut(_ task: UUID, from: Int = 0) -> [String] {
        guard let i = index(task) else { return [] }
        // One that waits its turn has told nothing, its first beat neither.
        let begun = i == 0 || parts[i].asleep || parts[i].line != .waiting || parts[i].now > 0
        let first = max(from, begun ? parts[i].now + 1 : 0)
        guard first < parts[i].beats.count else { return [] }
        let untold = parts[i].beats[first...].compactMap(\.line)
        parts[i].beats.removeSubrange(first...)
        step += 1
        return untold
    }

    /// The task's part leaves with it.
    public mutating func remove(_ task: UUID) {
        guard let i = index(task) else { return }
        parts.remove(at: i)
        // A "wait" was about what showed: it does not hold the next explanation.
        if i == 0 { held = false }
        step += 1
    }

    /// The beat before is told again.
    public mutating func back() {
        guard shown != nil else { return }
        let p = parts[0]
        tell(max(0, (p.beats.indices.contains(p.now) ? p.now : p.beats.count) - 1))
    }

    /// What shows was read: the next one comes, without the rest of its time.
    public mutating func next() {
        guard shown != nil else { return }
        held = false
        parts[0].line = .said
    }

    /// This beat is told again.
    public mutating func again() {
        guard shown != nil else { return }
        tell(min(parts[0].now, max(0, parts[0].beats.count - 1)))
    }

    private mutating func tell(_ n: Int) {
        held = false
        parts[0].now = n
        parts[0].line = .waiting
        parts[0].passed = 0
        parts[0].rested = 0
        step += 1
    }

    // MARK: Time

    /// `seconds` went by, not counting those it was held. `writing`: whether a task goes on with
    /// its explanation. `quiet`: how long the owner has used neither mouse nor keyboard. Returns
    /// the line of a beat that begins.
    public mutating func advance(_ seconds: Double, writing: (UUID) -> Bool, quiet: Double = .infinity) -> String? {
        func overBefore(_ p: StagePart) -> Bool { p.asleep || p.dismissed }
        guard shown != nil else { return nil }
        parts[0].passed += seconds
        let more = writing(parts[0].task)
        let waits = parts.dropFirst().contains { !overBefore($0) }
        /// Nothing of it goes on. How long it stays then: a task that goes on writing is waited
        /// for, and holds back nobody else's explanation for longer than its own rest.
        func rests(_ s: inout Stage, atMost most: Double) {
            s.parts[0].rested += seconds
            guard s.parts[0].rested >= most else { return }
            // It leaves the screen, and is kept as long as its task may add to it.
            var p = s.parts.removeFirst()
            p.asleep = true
            s.parts.append(p)
            s.step += 1
        }
        let forMore = waits ? Self.restSeconds : Self.writingSeconds
        if parts[0].now < parts[0].beats.count {
            let beat = parts[0].beats[parts[0].now]
            guard beat.closed || !more else {
                rests(&self, atMost: forMore)
                return nil
            }
            switch parts[0].line {
            case .waiting:
                parts[0].line = .reading
                parts[0].passed = 0
                step += 1
                return beat.line
            case .reading:
                guard parts[0].passed >= Self.seconds(beat) else { return nil }
                parts[0].line = .said
            case .said: break
            }
            if let next = parts[0].beats.indices.dropFirst(parts[0].now + 1).first(where: { !parts[0].beats[$0].isEmpty }) {
                // The empty beats between hold only a `clear`: it counts for the one shown.
                if parts[0].beats[(parts[0].now + 1)...next].contains(where: \.clears) { parts[0].beats[next].clears = true }
                parts[0].now = next
                parts[0].line = .waiting
                parts[0].passed = 0
                if parts[0].lifted, quiet >= 3 { parts[0].lifted = false }
                step += 1
                return nil
            }
        }
        // Everything written was told.
        let emptied = parts[0].beats.last?.clears == true && parts[0].beats.last?.isEmpty == true
        rests(&self, atMost: more ? forMore : waits || emptied ? 0 : Self.restSeconds)
        return nil
    }

    /// Everything the task wrote was told, and it has left the screen (or never came on it).
    public func finished(_ task: UUID) -> Bool {
        guard let p = part(task) else { return true }
        return p.asleep || p.dismissed || !p.explains
    }

    // MARK: What is shown

    /// What the beat that is told now points at on the screen: brought into view when it begins.
    var pinsOfBeat: [Int: StagePin] {
        guard let p = shown, p.beats.indices.contains(p.now) else { return [:] }
        let ends = p.beats[p.now].items.flatMap(\.ends).compactMap { if case .pin(let n) = $0 { n } else { nil } }
        return p.pins.filter { ends.contains($0.key) && !$0.value.gone }
    }

    /// Which beat of whose explanation is told, and whether its time runs already.
    var telling: (task: UUID, beat: Int, begun: Bool)? {
        shown.map { ($0.task, $0.now, $0.line != .waiting) }
    }

    /// The task still has to tell something that points at the screen: what is there has to stay.
    /// `leaving`: the step that asks opens something else there.
    public func needsTheScreen(_ task: UUID, leaving: Bool = false) -> Bool {
        guard let p = part(task), !p.asleep, !p.dismissed else { return false }
        // What it points at now lies under something: the step that uncovers it is not held. One
        // that opens another page uncovers nothing.
        if !leaving, shown?.task == task, pinsOfBeat.contains(where: { $0.value.covered }) { return false }
        let from = p.line == .said ? p.now + 1 : p.now
        guard from < p.beats.count else { return false }
        return p.beats[from...].contains { !$0.isEmpty }
    }

    /// All that `view` is made of, besides the displays and Fasty's own windows.
    struct Source: Equatable {
        var step: Int
        var pins: [Int: StagePin]
        var room: StageRoom?
    }

    var source: Source { Source(step: step, pins: pinsInUse, room: shown?.room) }

    /// The pins of what is shown now.
    public var pinsInUse: [Int: StagePin] {
        guard let p = shown else { return [:] }
        let used = Set(StageComposer.scene(p).flatMap { $0.item.ends }.compactMap { if case .pin(let n) = $0 { n } else { nil } })
        return p.pins.filter { used.contains($0.key) && !$0.value.gone }
    }

    /// The whole of it as it is drawn now. `own`: where Fasty's own windows are.
    public func view(displays: [DisplayInfo], own: [CGRect]) -> StageView? {
        guard let p = shown else { return nil }
        var v = StageComposer.view(p, displays: displays, own: own)
        v.step = step
        return v
    }
}
