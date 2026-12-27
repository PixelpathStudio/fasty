import AppKit
import Combine
import FastyCore
import SwiftUI

/// The panel (final plan 6): the task list as it is, in the bottom-right corner of the display
/// you work on. Numbered rows in the order they were made, a box around the rows of one task,
/// each row's state on the row, and a status line that also says why Fasty is silent. Nothing
/// re-sorts, expires, hides behind a hover or hops to another corner. Never captured in
/// screenshots and never in the tree Fasty reads.
public enum TaskPanel {
    public static let width: CGFloat = 340
    public static let rowHeight: CGFloat = 24
    public static let detailHeight: CGFloat = 16
    public static let resultHeight: CGFloat = 56
    public static let boxHeaderHeight: CGFloat = 22
    public static let boxPadding: CGFloat = 6
    public static let statusHeight: CGFloat = 28
    public static let draftHeight: CGFloat = 24
    /// Four rows fit without scrolling; a longer list scrolls and the status line shows a count.
    public static let rowsWithoutScroll = 4
    public static var listMaxHeight: CGFloat {
        CGFloat(rowsWithoutScroll) * (rowHeight + detailHeight) + boxHeaderHeight + 2 * boxPadding
    }
    /// With nothing unfinished for this long, the panel shrinks to its status line.
    public static let shrinksAfter: TimeInterval = 60

    public enum Tone: Sendable, Equatable { case plain, working, done, needsYou, problem }

    /// What a row's button does.
    public enum Control: Sendable, Equatable, Hashable {
        case stop(UUID)
        case cancel(UUID)
        case cancelRow(UUID, Int)
        case retry(UUID)
        /// The task's long answer opens in the reading panel again.
        case read(UUID)

        public var title: String {
            switch self {
            case .stop: "Stop"
            case .cancel, .cancelRow: "Cancel"
            case .retry: "Retry"
            case .read: "Read"
            }
        }
    }

    /// One numbered row: a one-step task, or one item of a task's to-do list.
    public struct Row: Identifiable, Equatable, Sendable {
        public var id: String
        public var task: UUID
        public var number: Int
        public var text: String
        /// Its state, on the row: "working", "✓ done", "Queued", "After 3", "Blocked".
        public var state: String
        public var tone: Tone
        /// "changed", "Redo": what the owner's later words did to it.
        public var marks: [String] = []
        /// The part under it that needs no hover or click: the step in hand, the question, why
        /// it waits, what it found.
        public var detail: String?
        /// A named wait: the state counts down to this.
        public var waitUntil: Date?
        /// Finished rows stay, dimmed.
        public var dimmed = false
        public var struck = false
        public var controls: [Control] = []
        /// The full result, shown by a click on the row.
        public var result: String?
    }

    /// One task. With a to-do list it is a box around its rows; a one-step task is one row, no box.
    public struct Box: Identifiable, Equatable, Sendable {
        public var id: UUID
        /// The heading of the box: the goal of the task's brief when it has one, else the task's
        /// words. Nil: no box.
        public var title: String?
        /// The whole brief (goal, role, what is delivered, how to tell it is done), shown when
        /// the pointer rests on the heading and read by VoiceOver.
        public var brief: String?
        /// "1 of 2 done · save the note missing", and the task's own state when it is not working.
        public var note: String?
        /// What the task does now while no row of it is in work: with every row over it still
        /// checks the result, waits, or finishes, and that has no row to stand under.
        public var detail: String?
        public var controls: [Control] = []
        public var dimmed = false
        public var rows: [Row]
    }

    static func capitalized(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    static func given(_ s: String?) -> String? {
        s.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : capitalized($0) }
    }

    /// "After 2", "After 2 and 3".
    public static func after(_ numbers: [Int]) -> String {
        "After " + ListFormatter.localizedString(byJoining: numbers.map(String.init))
    }

    /// The state of a task that is not a box, or of a box as a whole.
    public static func taskState(_ t: TaskSummary) -> (text: String, tone: Tone) {
        if t.listFull { return ("List full", .problem) }
        switch t.status {
        case .queued:
            if t.blocked != nil { return ("Blocked", .problem) }
            return (t.after.isEmpty ? "Queued" : after(t.after), .plain)
        // With several working, the one the pointer and keyboard are lent to says so.
        case .running: return (t.hasHands ? "working · has the pointer and keyboard" : "working", .working)
        case .waiting: return ("needs you", .needsYou)
        case .paused:
            switch t.pause {
            case .stopped: return ("Waiting · stopped", .needsYou)
            case .halted: return ("Waiting · say what to change", .needsYou)
            case .interrupted: return ("Waiting · Fasty restarted", .needsYou)
            case .degraded: return ("Waiting · permissions", .problem)
            case nil: return ("Waiting", .needsYou)
            }
        // A result with something missing never reads as plainly done (THIRD_RUN_PLAN H).
        case .done: return given(t.gap) == nil ? ("✓ done", .done) : ("done, with gaps", .problem)
        case .incomplete: return ("incomplete", .problem)
        case .failed: return ("failed", .problem)
        case .cancelled: return ("cancelled", .plain)
        }
    }

    /// Why a ready task has not started: as many tasks as may work at once are working.
    public static func waitsForPlace(_ limit: Int) -> String {
        "Waiting · \(limit) tasks are working, starts when one ends"
    }

    /// What a working task is doing right now, for the line under its row.
    static func doing(_ t: TaskSummary) -> String? {
        held(t) ?? given(t.step) ?? given(t.nowDoing) ?? given(t.outcome)
    }

    /// What holds a working task now: a wait with its reason, the owner's turn, a check, a look
    /// at what was drawn. It is what happens, so no plan line stands in its place.
    static func held(_ t: TaskSummary) -> String? {
        t.waitingFor.map { "Waiting for " + $0 } ?? given(t.busyWith)
    }

    /// Why an unfinished task is not moving, or what it is doing (final plan 6: work that is not
    /// progressing shows its reason, and no work sits idle unexplained).
    /// `held`: the list is held after Stop.
    public static func reason(_ t: TaskSummary, held: Bool = false) -> String? {
        switch t.status {
        case .running: return doing(t) ?? "Thinking"
        // A queued row's own state says it waits its turn ("queued", "After 2"); one that is
        // ready and waits only for a place among the working tasks says that.
        case .queued: return t.blocked ?? (held ? "Held after Stop" : t.waitsForPlace.map { waitsForPlace($0) })
        case .waiting: return given(t.detail) ?? "Waiting for your answer"
        case .paused: return given(t.detail) ?? "Paused"
        case .done, .incomplete, .failed, .cancelled: return nil
        }
    }

    /// Which parts of hearing are live (final plan 6, diagnostics).
    public struct Hearing: Sendable, Equatable {
        /// The microphone runs and the local recogniser hears it.
        public var recognition = false
        /// The model for the Gate's one question: "cloud", "on-device", or nil when none is reachable.
        public var gate: String?
        /// Accepted requests get a second, cloud transcript.
        public var secondTranscript = false
        public init(recognition: Bool = false, gate: String? = nil, secondTranscript: Bool = false) {
            self.recognition = recognition
            self.gate = gate
            self.secondTranscript = secondTranscript
        }
    }

    /// The diagnostics line: each of the three parts, live or not.
    public static func diagnostics(_ h: Hearing) -> String {
        ["Recognition " + (h.recognition ? "on" : "off"), "Gate " + (h.gate ?? "off"),
         "Second transcription " + (h.secondTranscript ? "on" : "off")].joined(separator: " · ")
    }

    /// The line is drawn when a part that hands-free listening needs is down (it explains
    /// silence); otherwise it is the status line's tooltip.
    public static func diagnosticsShown(_ h: Hearing, _ s: Situation) -> Bool {
        guard s.handsFree, !s.microphoneOff, s.locked == nil else { return false }
        return !h.recognition || h.gate == nil
    }

    /// The line under a task's row or box.
    static func taskDetail(_ t: TaskSummary, held: Bool = false) -> String? {
        switch t.status {
        case .running, .queued: return reason(t, held: held)
        case .waiting, .paused: return reason(t, held: held)
        case .incomplete, .failed: return given(t.detail)
        case .done: return given(t.detail) ?? given(t.outcome)
        case .cancelled: return nil
        }
    }

    static func taskControls(_ t: TaskSummary) -> [Control] {
        // A long answer is read in the panel beside the list: its row opens it again.
        let read: [Control] = t.status.isFinal && t.result.map(LongAnswer.isLong) == true ? [.read(t.id)] : []
        switch t.status {
        case .running: return [.stop(t.id)]
        case .queued, .waiting, .paused: return [.cancel(t.id)]
        case .incomplete, .failed: return read + [.retry(t.id)]
        case .done, .cancelled: return read
        }
    }

    /// The list as the panel draws it: every task in the order it was made, nothing left out.
    public static func boxes(_ tasks: [TaskSummary]) -> [Box] {
        // The list is held after Stop: its queued rows say so.
        let held = tasks.contains { $0.status == .paused && ($0.pause == .stopped || $0.pause == .halted) }
        return tasks.map { t in
            let final = t.status.isFinal
            let state = taskState(t)
            let brief = t.brief.map { b in
                ["Goal: " + b.goal, "Role: " + b.role, "Delivers: " + b.deliverable, "Done when: " + b.doneTest].joined(separator: "\n")
            }
            guard !t.parts.isEmpty else {
                var row = Row(id: t.id.uuidString, task: t.id, number: t.number, text: capitalized(t.title), state: state.text, tone: state.tone)
                if let left = given(t.leftOut) { row.marks.append("left for you: " + left) }
                if let gap = given(t.gap) { row.marks.append("gap: " + gap) }
                row.detail = t.listFull ? given(t.detail) : taskDetail(t, held: held)
                // Of a long answer the row keeps its one line; the whole is in the reading panel.
                if t.status.isFinal, let r = t.result, LongAnswer.isLong(r) { row.detail = LongAnswer.summary(r) }
                row.waitUntil = t.status == .running ? t.waitUntil : nil
                row.dimmed = final && !t.listFull
                row.struck = t.status == .cancelled && !t.listFull
                row.controls = taskControls(t)
                row.result = t.result ?? given(t.detail)
                // A task with a brief is a box even before it has rows: the brief is its heading.
                guard let b = t.brief else { return Box(id: t.id, title: nil, rows: [row]) }
                return Box(id: t.id, title: capitalized(b.goal), brief: brief, note: nil, dimmed: final, rows: [row])
            }
            let rows = t.parts.map { p -> Row in
                var row = Row(id: t.id.uuidString + "/" + p.id.uuidString, task: t.id, number: p.number, text: capitalized(p.text), state: "open", tone: .plain)
                // What shows a done row: the findings it points at, by where they were read.
                let shown = (p.evidence ?? []).compactMap { t.sources[$0] }
                if (p.reopened ?? 0) > 0, p.isOpen { row.marks.append("opened again") }
                if let left = given(p.left) { row.marks.append("left for you: " + left) }
                // Its steps: how many are over, and the one in hand.
                let steps = p.stepProgress
                let inHand = given(p.stepInHand?.text)
                if p.withdrawn {
                    row.state = "withdrawn"
                    row.dimmed = true
                    row.struck = true
                    return row
                }
                switch p.status {
                case .open:
                    row.state = final ? "not done" : "open"
                    row.tone = final && t.status != .cancelled ? .problem : .plain
                    if !final { row.controls = [.cancelRow(t.id, p.number)] }
                    if !final, let steps { row.state = "open · " + steps }
                    if !final { row.detail = p.stepsPending == true ? "Thinking through the steps" : inHand }
                case .working:
                    row.state = steps.map { "working · " + $0 } ?? "working"
                    row.tone = .working
                    row.detail = Self.held(t) ?? (p.stepsPending == true ? given(t.step) ?? "Thinking through the steps" : inHand ?? doing(t))
                    row.waitUntil = t.waitUntil
                    row.controls = [.stop(t.id)]
                case .done:
                    row.state = "✓ done"
                    row.tone = .done
                    // A section of a lesson whose line was told shows what it means.
                    row.detail = (p.lessonSaid == true ? given(p.lesson) : nil) ?? given(shown.joined(separator: " · ")) ?? given(p.produced)
                    row.dimmed = true
                case .skipped:
                    row.state = "skipped"
                    row.tone = .problem
                    row.detail = given(p.reason)
                case .failed:
                    row.state = "failed"
                    row.tone = .problem
                    row.detail = given(p.reason)
                }
                var full = [p.lessonSaid == true && p.status == .done ? p.lesson : nil,
                            shown.isEmpty || p.status != .done ? nil : "Shown by: " + shown.joined(separator: "; "), p.produced.map { "Made: " + $0 },
                            p.status == .done ? nil : p.reason].compactMap { $0 }.filter { !$0.isEmpty }
                if full.isEmpty, p.status == .working, let d = row.detail { full = [d] }
                row.result = full.isEmpty ? nil : full.joined(separator: "\n")
                return row
            }
            var note = [t.progress, t.status == .running ? nil : state.text].compactMap { $0 }
            if t.status != .running, t.status != .done, let d = taskDetail(t) { note.append(d) }
            if let left = given(t.leftOut) { note.append("left for you: " + left) }
            if let gap = given(t.gap) { note.append("gap: " + gap) }
            // The working row says what is done now and has Stop; with no such row the box has both.
            let rowInWork = rows.contains { $0.tone == .working }
            return Box(id: t.id, title: capitalized(t.brief?.goal ?? t.title), brief: brief, note: note.joined(separator: " · "),
                       detail: t.status == .running && !rowInWork ? reason(t) : nil,
                       controls: rowInWork ? [] : taskControls(t), dimmed: final, rows: rows)
        }
    }

    public static func rowCount(_ boxes: [Box]) -> Int { boxes.reduce(0) { $0 + $1.rows.count } }

    /// A row's state as shown now: a named wait counts its time down.
    public static func stateText(_ row: Row, now: Date = Date()) -> String {
        guard let until = row.waitUntil, row.tone == .working else { return row.state }
        let left = Int(until.timeIntervalSince(now).rounded(.up))
        return left > 0 ? "waiting · \(left) s left" : "waiting"
    }

    static func rowHeight(_ row: Row, expanded: Bool) -> CGFloat {
        rowHeight + (expanded && row.result != nil ? resultHeight : row.detail != nil ? detailHeight : 0)
    }

    /// The height of the rows, all of them (the list scrolls past `listMaxHeight`).
    public static func listHeight(_ boxes: [Box], expanded: Set<String> = []) -> CGFloat {
        boxes.reduce(0) { sum, b in
            let rows = b.rows.reduce(0) { $0 + rowHeight($1, expanded: expanded.contains($1.id)) }
            return sum + rows + (b.title == nil ? 0 : boxHeaderHeight + 2 * boxPadding) + (b.detail == nil ? 0 : detailHeight) + 4
        }
    }

    /// Tasks that are over: "Clear finished" removes them.
    public static func finished(_ tasks: [TaskSummary]) -> [UUID] { tasks.filter(\.status.isFinal).map(\.id) }

    /// The draft line: the words being heard now, under the rows. Nil: nothing is being heard.
    /// Long speech shows its end, where the new words are.
    public static func draft(_ words: String) -> String? {
        let w = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return nil }
        return w.count <= 120 ? w : "…" + w.suffix(119)
    }

    /// Whether the panel is only its status line: nothing unfinished for a minute, nothing being heard.
    public static func shrunk(_ tasks: [TaskSummary], quietSince: Date?, hearing: Bool, now: Date = Date()) -> Bool {
        guard !hearing, !tasks.contains(where: { !$0.status.isFinal }) else { return false }
        guard let quietSince else { return tasks.isEmpty }
        return now.timeIntervalSince(quietSince) >= shrinksAfter
    }

    /// A step's target is under the panel (both in global, top-left coordinates).
    public static func covers(_ frame: CGRect, _ p: CGPoint) -> Bool {
        frame.insetBy(dx: -8, dy: -8).contains(p)
    }

    /// What the status line needs to know.
    public struct Situation: Sendable, Equatable {
        public var handsFree = true
        public var hearing = false
        public var microphoneOff = false
        public var missingPermission: String?
        public var offline = false
        /// "Screen locked", "Asleep".
        public var locked: String?
        public var heldAfterStop = false
        public var confirming = false
        /// A reply is being spoken and Fasty cannot hear over it.
        public var cannotInterrupt = false
        public init() {}
    }

    /// The status line. A reason Fasty is silent comes first, most blocking first (final plan 6);
    /// then how it listens, and what is on the list.
    public static func statusLine(_ s: Situation, tasks: [TaskSummary]) -> String {
        var parts: [String] = []
        if let l = s.locked {
            parts.append(capitalized(l))
        } else if let p = s.missingPermission {
            parts.append("Needs \(p)")
        } else if s.offline {
            parts.append("Offline")
        } else if s.microphoneOff {
            parts.append("Microphone off")
        } else if s.confirming {
            parts.append("Waiting for your OK")
        } else if s.heldAfterStop {
            parts.append("Held after Stop · say continue")
        } else if s.cannotInterrupt {
            parts.append("Speaking · can't hear you until it ends")
        } else if s.hearing {
            parts.append("Hearing you")
        } else {
            parts.append(s.handsFree ? "Listening" : "Hold the key to talk")
        }
        let working = tasks.filter { $0.status == .running }.count
        let queued = tasks.filter { $0.status == .queued }.count
        let needsYou = tasks.filter { $0.status == .waiting || $0.status == .paused }.count
        if working > 0 { parts.append("\(working) working") }
        if needsYou > 0 { parts.append("\(needsYou) waiting") }
        if queued > 0 { parts.append("\(queued) queued") }
        return parts.joined(separator: " · ")
    }

    public static func accessibilityLabel(_ row: Row, now: Date = Date()) -> String {
        var s = "Row \(row.number), \(row.text), \(stateText(row, now: now).replacingOccurrences(of: "✓ ", with: ""))"
        if !row.marks.isEmpty { s += ", " + row.marks.joined(separator: ", ") }
        if let d = row.detail { s += ": " + d }
        return s
    }
}

@MainActor
final class PanelState: ObservableObject {
    /// Rows whose full result is open (a click).
    @Published var expanded: Set<String> = []
}

struct PanelActions {
    var toggle: (String) -> Void = { _ in }
    var act: (TaskPanel.Control) -> Void = { _ in }
    var clearFinished: () -> Void = {}
}

/// The panel's content.
struct TaskPanelView: View {
    var boxes: [TaskPanel.Box]
    var status: String
    /// Which hearing parts are live; drawn under the status line when `showDiagnostics`.
    var diagnostics: String? = nil
    var showDiagnostics = false
    var draft: String? = nil
    var shrunk = false
    var canClear = false
    /// The working mark's clock, shared with the puck, and whether a "stop" is pending (X5).
    var clock = RingClock()
    var frozen = false
    @ObservedObject var state: PanelState
    var actions: PanelActions

    var body: some View {
        let rows = TaskPanel.rowCount(boxes)
        let height = TaskPanel.listHeight(boxes, expanded: state.expanded)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(status)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(FastyTheme.text)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if rows > TaskPanel.rowsWithoutScroll, !shrunk {
                    Text("\(rows) rows").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(FastyTheme.secondary)
                        .accessibilityLabel("\(rows) rows; scroll for the rest")
                }
                if canClear {
                    Button(action: actions.clearFinished) {
                        Text("Clear finished").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(FastyTheme.flashText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: TaskPanel.statusHeight)
            .help(diagnostics ?? "")
            .accessibilityElement(children: .contain)
            if showDiagnostics, let diagnostics {
                Text(diagnostics)
                    .font(.system(size: 10.5))
                    .foregroundStyle(FastyTheme.secondary)
                    .lineLimit(1).truncationMode(.tail)
                    .padding(.horizontal, 12).padding(.bottom, 5)
                    .accessibilityLabel("Diagnostics: " + diagnostics)
            }
            if !shrunk, !boxes.isEmpty || draft != nil {
                Rectangle().fill(FastyTheme.line.opacity(0.6)).frame(height: 0.5)
                if !boxes.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: height > TaskPanel.listMaxHeight) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(boxes) { b in
                                    BoxView(box: b, expanded: state.expanded, clock: clock, frozen: frozen, actions: actions).id(b.id)
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                        }
                        .frame(height: min(height, TaskPanel.listMaxHeight) + 8)
                        .onChange(of: working) { _, id in
                            if let id { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
                if let draft { DraftRow(words: draft) }
            }
        }
        .frame(width: TaskPanel.width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line.opacity(0.7), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        )
        .padding(10)
    }

    /// The task being worked on: the list keeps it in view.
    private var working: UUID? { boxes.first { b in b.detail != nil || b.rows.contains { $0.tone == .working } }?.id }
}

/// One task: a box around its rows, or its one row.
struct BoxView: View {
    var box: TaskPanel.Box
    var expanded: Set<String>
    var clock = RingClock()
    var frozen = false
    var actions: PanelActions

    var body: some View {
        if let title = box.title {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(FastyTheme.text).lineLimit(1)
                        .help(box.brief ?? title)
                    if let n = box.note, !n.isEmpty {
                        Text(n).font(.system(size: 10.5)).foregroundStyle(FastyTheme.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    ForEach(box.controls, id: \.self) { c in ControlButton(control: c, act: actions.act) }
                }
                .frame(height: TaskPanel.boxHeaderHeight)
                if let d = box.detail {
                    HStack(spacing: 6) {
                        StatusMark(status: .running, clock: clock, frozen: frozen)
                        Text(d).font(.system(size: 10.5)).foregroundStyle(FastyTheme.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: TaskPanel.detailHeight)
                }
                ForEach(box.rows) { r in
                    RowView(row: r, expanded: expanded.contains(r.id), clock: clock, frozen: frozen, actions: actions).equatable()
                }
            }
            .padding(.horizontal, 6).padding(.vertical, TaskPanel.boxPadding)
            .background(RoundedRectangle(cornerRadius: 7).strokeBorder(FastyTheme.line, lineWidth: 0.75))
            .opacity(box.dimmed ? 0.62 : 1)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(spoken(title))
        } else {
            ForEach(box.rows) { r in
                RowView(row: r, expanded: expanded.contains(r.id), clock: clock, frozen: frozen, actions: actions).equatable()
                    .padding(.horizontal, 6)
            }
        }
    }
}

extension BoxView {
    /// What VoiceOver reads of the box: its title, how far it is, what it does now, its brief.
    func spoken(_ title: String) -> String {
        var s = "Task: " + title
        if let n = box.note { s += ", " + n }
        if let d = box.detail { s += ": " + d }
        if let b = box.brief { s += ". " + b.replacingOccurrences(of: "\n", with: ". ") }
        return s
    }
}

struct ControlButton: View {
    var control: TaskPanel.Control
    var act: (TaskPanel.Control) -> Void

    var body: some View {
        Button { act(control) } label: {
            Text(control.title).font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(control.title == "Retry" || control.title == "Read" ? FastyTheme.flashText : FastyTheme.stopText)
                .padding(.horizontal, 5).frame(height: 16)
                .background(Capsule().strokeBorder(FastyTheme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }
}

/// One numbered row. Equal rows are not drawn again: only a row that changed is.
struct RowView: View, Equatable {
    var row: TaskPanel.Row
    var expanded: Bool
    var clock = RingClock()
    var frozen = false
    var actions: PanelActions

    nonisolated static func == (a: RowView, b: RowView) -> Bool {
        a.row == b.row && a.expanded == b.expanded && a.frozen == b.frozen
    }

    private var stateColor: Color {
        switch row.tone {
        case .plain: FastyTheme.secondary
        case .working: FastyTheme.text
        case .done: FastyTheme.done
        case .needsYou: FastyTheme.flashText
        case .problem: FastyTheme.emberText
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("\(row.number)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(FastyTheme.secondary)
                    .frame(width: 20, alignment: .trailing)
                Text(row.text)
                    .font(.system(size: 12, weight: row.tone == .working ? .semibold : .regular))
                    .foregroundStyle(FastyTheme.text)
                    .strikethrough(row.struck)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(row.marks, id: \.self) { m in
                    Text(m).font(.system(size: 10, weight: .semibold)).foregroundStyle(FastyTheme.flashText).fixedSize()
                }
                if row.tone == .working { StatusMark(status: .running, clock: clock, frozen: frozen) }
                if row.waitUntil != nil {
                    TimelineView(.periodic(from: .now, by: 1)) { c in stateLabel(TaskPanel.stateText(row, now: c.date)) }
                } else {
                    stateLabel(row.state)
                }
                ForEach(row.controls, id: \.self) { c in ControlButton(control: c, act: actions.act) }
            }
            .frame(height: TaskPanel.rowHeight)
            if expanded, let r = row.result {
                Text(r).font(.system(size: 11)).foregroundStyle(FastyTheme.text).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .frame(height: TaskPanel.resultHeight, alignment: .topLeading)
                    .padding(.leading, 26)
            } else if let d = row.detail {
                Text(d).font(.system(size: 10.5)).foregroundStyle(FastyTheme.secondary).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: TaskPanel.detailHeight)
                    .padding(.leading, 26)
            }
        }
        .opacity(row.dimmed ? 0.6 : 1)
        .contentShape(Rectangle())
        .onTapGesture { actions.toggle(row.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TaskPanel.accessibilityLabel(row))
        .accessibilityHint(row.result == nil ? "" : "Shows the full result")
    }

    private func stateLabel(_ s: String) -> some View {
        Text(s).font(.system(size: 10.5, weight: .medium).monospacedDigit()).foregroundStyle(stateColor).fixedSize()
    }
}

/// The draft line: the words being heard, not yet a row.
struct DraftRow: View {
    var words: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform").font(.system(size: 10, weight: .semibold)).foregroundStyle(FastyTheme.flashText)
                .frame(width: 14, height: 14).accessibilityHidden(true)
            Text(words)
                .font(.system(size: 12).italic())
                .foregroundStyle(FastyTheme.secondary)
                .lineLimit(1).truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .frame(height: TaskPanel.draftHeight)
        .overlay(alignment: .top) {
            Rectangle().fill(FastyTheme.line.opacity(0.6)).frame(height: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Hearing: \(words)")
    }
}

/// A task's mark. A working task's mark turns on the puck's ring clock, held still in silver
/// while a "stop" is pending (realtime X5).
struct StatusMark: View {
    var status: TaskStatus
    var clock = RingClock()
    var frozen = false
    /// A fixed moment to draw (the gallery); nil draws live.
    var moment: Date? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch status {
            case .running:
                MomentView(moment: moment, paused: frozen || reduceMotion) { now in
                    Circle().trim(from: 0, to: 0.72)
                        .stroke(frozen ? AnyShapeStyle(FastyTheme.silver) : AnyShapeStyle(AngularGradient(colors: [FastyTheme.flash, FastyTheme.ember], center: .center)),
                                style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(clock.angle(at: now, reduceMotion: reduceMotion)))
                }
            case .queued:
                Circle().fill(FastyTheme.silver).frame(width: 6, height: 6)
            case .waiting:
                Circle().fill(FastyTheme.flash).frame(width: 8, height: 8)
            case .paused:
                Image(systemName: "pause.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(FastyTheme.secondary)
            case .done:
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(FastyTheme.done)
            case .incomplete, .failed, .cancelled:
                Circle().fill(FastyTheme.ember).frame(width: 7, height: 7)
            }
        }
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }
}

/// The panel's window: bottom right of the display you work on, over full-screen apps too.
@MainActor
public final class TaskPanelController {
    private let panel: NSPanel
    private let model: AppModel
    private let state = PanelState()
    private var observers: [AnyCancellable] = []
    private var refresh: Timer?
    /// It has shown once (you spoke, or a task was made): from then on it stays, shrunk when idle.
    private var appeared = false
    /// Since when nothing has been unfinished.
    private var quietSince: Date?
    private var clearUntil: Date?
    public var stopTask: (UUID) -> Void = { _ in }
    public var cancelTask: (UUID) -> Void = { _ in }
    public var cancelRow: (UUID, Int) -> Void = { _, _ in }
    public var retryTask: (UUID) -> Void = { _ in }
    public var clearFinished: () -> Void = {}
    /// The reading panel for long answers, beside this one.
    public let answers: AnswerPanelController

    public init(model: AppModel) {
        self.model = model
        answers = AnswerPanelController(model: model)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: TaskPanel.width + 20, height: 60),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Never in screenshots, screen sharing, or what Fasty sees.
        panel.sharingType = .none
        // On every space, and over full-screen apps.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.setAccessibilityLabel("Fasty tasks")
        panel.contentView = NSHostingView(rootView: TaskPanelView(boxes: [], status: "", state: state, actions: actions))
        // Whatever the panel shows comes from the model: the list, the words being heard, and
        // the reasons Fasty is silent.
        observers.append(model.objectWillChange.throttle(for: .milliseconds(50), scheduler: RunLoop.main, latest: true).sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.update() } }
        })
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    private var actions: PanelActions {
        PanelActions(
            toggle: { [weak self] id in
                guard let self else { return }
                if self.state.expanded.contains(id) { self.state.expanded.remove(id) } else { self.state.expanded.insert(id) }
                self.update()
            },
            act: { [weak self] c in
                switch c {
                case .stop(let id): self?.stopTask(id)
                case .cancel(let id): self?.cancelTask(id)
                case .cancelRow(let id, let n): self?.cancelRow(id, n)
                case .retry(let id): self?.retryTask(id)
                case .read(let id): self?.model.reopenAnswer(id)
                }
            },
            clearFinished: { [weak self] in self?.clearFinished() })
    }

    /// What the status line reads, from the model.
    static func situation(_ m: AppModel) -> TaskPanel.Situation {
        var s = TaskPanel.Situation()
        s.handsFree = m.settings.listeningMode.alwaysOn
        s.hearing = m.listening
        s.microphoneOff = m.settings.listeningMode.alwaysOn && m.microphoneMuted
        s.missingPermission = m.missingPermissions.first?.shortName
        s.offline = m.offline
        s.locked = m.systemPauseReason
        // One task of several stopped by voice holds nothing: the others work on, and the line
        // counts it as waiting.
        s.heldAfterStop = m.taskList.contains { $0.status == .paused && ($0.pause == .stopped || $0.pause == .halted) }
            && !m.taskList.contains { $0.status == .running }
        s.confirming = m.state == .confirming
        s.cannotInterrupt = m.speech.speaking && !m.settings.hearWhileSpeaking
        return s
    }

    private func update() {
        let list = model.taskList
        let draft = TaskPanel.draft(model.transcript)
        let unfinished = list.contains { !$0.status.isFinal }
        if unfinished || draft != nil {
            quietSince = nil
        } else if quietSince == nil {
            quietSince = Date()
        }
        if !list.isEmpty || draft != nil { appeared = true }
        guard appeared else {
            panel.orderOut(nil)
            answers.show(nil, beside: nil)
            return
        }
        let boxes = TaskPanel.boxes(list)
        let live = Set(boxes.flatMap { $0.rows.map(\.id) })
        if !state.expanded.isSubset(of: live) { state.expanded.formIntersection(live) }
        let shrunk = TaskPanel.shrunk(list, quietSince: quietSince, hearing: draft != nil)
        let host = panel.contentView as? NSHostingView<TaskPanelView>
        let situation = Self.situation(model)
        host?.rootView = TaskPanelView(boxes: boxes, status: TaskPanel.statusLine(situation, tasks: list),
                                       diagnostics: TaskPanel.diagnostics(model.hearing),
                                       showDiagnostics: TaskPanel.diagnosticsShown(model.hearing, situation), draft: draft,
                                       shrunk: shrunk, canClear: !TaskPanel.finished(list).isEmpty && !shrunk,
                                       clock: model.ringClock, frozen: model.stopPending, state: state, actions: actions)
        place(host?.fittingSize ?? CGSize(width: TaskPanel.width + 20, height: 60))
        panel.orderFrontRegardless()
        answers.show(model.openAnswer, beside: panel.frame)
        // The one timer left: the moment the idle panel shrinks.
        refresh?.invalidate()
        if !shrunk, !unfinished, draft == nil, let q = quietSince {
            refresh = Timer.scheduledTimer(withTimeInterval: max(0.1, TaskPanel.shrinksAfter - Date().timeIntervalSince(q) + 0.05), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
    }

    /// The display you are working on: the one the pointer is on.
    private var screen: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    /// Always the bottom-right corner: it never hops to another one.
    private func place(_ size: CGSize) {
        guard let s = screen else { return }
        let v = s.visibleFrame
        panel.setFrame(NSRect(x: v.maxX - size.width, y: v.minY, width: size.width, height: size.height), display: true)
    }

    /// Fasty is about to act at `p` (global, top-left origin). If the panel covers it, the panel
    /// goes see-through and lets the click pass to the app under it, then comes back. Fasty
    /// never clicks the panel, and the panel never moves out of the way.
    public func keepClear(of p: CGPoint) {
        answers.keepClear(of: p)
        guard panel.isVisible else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let f = panel.frame
        let cg = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
        guard TaskPanel.covers(cg, p) else { return }
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0.25
        let until = Date().addingTimeInterval(1.2)
        clearUntil = until
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let u = self.clearUntil, u <= until else { return }
                self.clearUntil = nil
                self.panel.ignoresMouseEvents = false
                self.panel.alphaValue = 1
            }
        }
    }
}
