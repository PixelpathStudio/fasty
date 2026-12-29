import CoreGraphics
import FastyPlatform
import Foundation

/// Where a step comes from, once text on a screen or a page tried to give orders
/// (AFTER_A_TRICK_PLAN). Only the user gives permission and only he takes it away; such text
/// brings doubt, and doubt is settled by asking of each step whether it is his.
extension Session {
    enum Origin: Equatable {
        /// It is the user's, it is not handed over and it can be undone.
        case fine
        /// It may be his, but it goes out, cannot be undone or is not certain: why, for the hands.
        case left(String)
        /// His request does not ask for it.
        case notAsked
    }

    /// Whether a step may commit something or go out, by the kind of step and never by a name.
    /// What is certain not to is listed; everything else is asked about, so a kind nobody thought
    /// of is asked about too. A step the tables find anything in (`risk`) always is.
    /// `onDrawing`: every point of it is on a drawing (`onDrawing(_:_:)`).
    static func mayCommit(_ verb: Verb, risk: RiskClass, target: ElementSummary?, onDrawing: Bool) -> Bool {
        if verb.isReadOnly { return false }
        if risk >= .r2 { return true }
        let writes = target.map { RiskClassifier.textEntryRoles.contains($0.role) || $0.isDateBox } ?? false
        switch verb {
        case .scroll, .reveal, .closeTabs: return false
        // It opens a menu; what is picked in it is a step of its own.
        case .rightClick: return false
        case .click, .doubleClick:
            return !(writes || valueRoles.contains(target?.role ?? "") || onDrawing)
        case .set: return !(writes || valueRoles.contains(target?.role ?? ""))
        // Return by another name.
        case .type(let text): return text.contains(where: \.isNewline)
        case .key(let chords): return !chords.allSatisfy { Self.onlyMovesOrWrites($0, inText: writes) }
        case .open(let kind, _): return kind != .app
        case .window(_, let control): return control != nil
        case .drag, .path, .hold, .clicks: return !onDrawing
        default: return true
        }
    }

    /// Marks made on a drawing the window itself declares as one: they press nothing.
    static func onDrawing(_ pressed: [(at: CGPoint, found: ElementSummary?)], _ verb: Verb, _ obs: Observation) -> Bool {
        obs.mode != .pixels && !verb.pointerPoints.isEmpty && pressed.count == verb.pointerPoints.count && pressed.allSatisfy { obs.onSurface($0.at) }
    }

    /// Controls that hold a value: choosing it is filling in. A menu button's items are commands.
    static let valueRoles: Set<String> = ["AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXSlider", "AXIncrementor", "AXStepper", "AXScrollBar"]

    /// A key that moves, closes what is open, or writes in the text that has the focus.
    static func onlyMovesOrWrites(_ c: KeyChord, inText: Bool) -> Bool {
        let bare = c.modifiers.isSubset(of: [.shift])
        if ["up", "down", "left", "right", "home", "end", "pageup", "pagedown"].contains(c.key) { return bare || inText }
        if ["tab", "esc"].contains(c.key) { return bare }
        guard inText, bare else { return false }
        return !["return", "enter"].contains(c.key)
    }

    /// The target as the check is told it. What the page wrote stays between quotation marks.
    func originTarget(_ verb: Verb, target: ElementSummary?, pressed: [(at: CGPoint, found: ElementSummary?)], bundle: String?, host: String?, obs: Observation) -> String {
        func named(_ e: ElementSummary) -> String {
            "\(e.shortRole) \"\(ObservationRenderer.truncate(e.label, 200))\"" + (e.isSecure ? "" : e.value.map { " (value: \"\(ObservationRenderer.truncate($0, 60))\")" } ?? "")
        }
        switch verb {
        case .menu(let path): return "the menu item \"\(path.joined(separator: "\" › \""))\""
        case .open(.url, _): return "an address, opened in the browser"
        case .open(.file, _): return "a file, opened in its app"
        case .key, .type: return target.map { "it goes to what has the focus: " + named($0) } ?? "it goes to what has the focus, which is not known"
        default: break
        }
        if let nameless = Self.namelessPress(verb, pressed, bundle: bundle, host: host, obs: obs) { return nameless }
        let all = pressed.compactMap(\.found)
        if all.count > 1 { return "in order: " + all.prefix(6).map(named).joined(separator: ", ") }
        return target.map(named) ?? "a place on the screen where no control was found"
    }

    /// What a step acts on as the screen is now: its elements, what lies under its points, what
    /// has the focus. Read before the check and after it, so a page cannot put another control
    /// in the place of the one that was asked about.
    func actsOn(_ verb: Verb, points: [CGPoint], pid: pid_t?) async -> [String] {
        func mark(_ e: ElementSummary?) -> String { e.map { "\($0.role)|\($0.subrole ?? "")|\($0.label)" } ?? "none" }
        var out: [String] = []
        for id in verb.elementTargets { out.append(mark(await deps.ax.resolve(id))) }
        for p in points { out.append(mark(await deps.ax.element(at: p))) }
        switch verb {
        case .key, .type: if let pid { out.append(mark(await deps.ax.focusedElement(pid: pid))) }
        default: break
        }
        return out
    }

    /// What was put in where, for the check; nil for a step that puts nothing in.
    static func putIn(_ verb: Verb, into e: ElementSummary?, at site: String, secret: Bool) -> Entered? {
        let text: String
        switch verb {
        case .type(let t): text = t
        case .set(_, let t): text = t
        default: return nil
        }
        let place = e.map { "\($0.shortRole) \"\(ObservationRenderer.truncate($0.label, 60))\"" } ?? "what had the focus"
        return Entered(site: site, place: place, text: secret || e?.isSecure == true ? nil : ObservationRenderer.truncate(text, 160))
    }

    /// What the window of a look shows, for the check: it must see what the step was written from,
    /// or it can only guess what a key does there and what is saved with it. The boxes are read
    /// again, since the script filled some after the look (`boxes`: what is in them, to compare
    /// after the question). In reading order; when there is too much, what is nearest the step.
    func onScreen(_ obs: Observation, near target: ElementSummary?) async -> (lines: [String], boxes: [String]) {
        func away(_ f: CGRect) -> CGFloat {
            guard let t = target?.frame else { return 0 }
            return hypot(max(f.minX - t.maxX, 0, t.minX - f.maxX), max(f.minY - t.maxY, 0, t.minY - f.maxY))
        }
        func holds(_ e: ElementSummary) -> Bool { RiskClassifier.textEntryRoles.contains(e.role) || e.isDateBox || Self.valueRoles.contains(e.role) }
        let mine = obs.elements.values.filter { $0.pid == obs.targetPID }
        // In a browser the page is what counts, not the browser's own buttons around it.
        let page = mine.filter { $0.role == "AXWebArea" }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }?.frame
        let told = mine.filter { e in
            e.role != "AXWebArea" && e.role != "AXScrollBar" && (page.map { $0.intersects(e.frame) } ?? true)
                && (holds(e) || !e.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .sorted { (holds($0) ? 0 : 1, away($0.frame), $0.id.raw) < (holds($1) ? 0 : 1, away($1.frame), $1.id.raw) }
        .prefix(Self.shownMost)
        .sorted { ($0.frame.minY.rounded(), $0.frame.minX, $0.id.raw) < ($1.frame.minY.rounded(), $1.frame.minX, $1.id.raw) }
        var lines: [String] = [], boxes: [String] = []
        for e in told {
            guard holds(e) else {
                lines.append("\(e.shortRole) \"\(ObservationRenderer.truncate(e.label, 200))\"")
                continue
            }
            let now = await deps.ax.resolve(e.id) ?? e
            let line = "\(now.shortRole) \"\(ObservationRenderer.truncate(now.label, 80))\" holds " + (now.isSecure ? "(a secret, not shown)" : "\"\(ObservationRenderer.truncate(now.value ?? "", 160))\"")
            lines.append(line)
            if !now.isSecure { boxes.append(line) }
        }
        if let title = obs.windowTitle, !title.isEmpty { lines.insert("window \"\(ObservationRenderer.truncate(title, 120))\"", at: 0) }
        if told.count == Self.shownMost { lines.append("(there is more in this window)") }
        return (lines, boxes)
    }

    /// How many things of a window the check is told.
    static let shownMost = 60

    /// Asks the safety check whether a step is the user's (`RiskJudge.assessOrigin`). Without an
    /// answer, with the check turned off or at the daily limit, it is left. The same step on the
    /// same look is asked about once.
    func originOf(_ run: TaskRun, line: String, target: String, app: String, host: String?, look: ObservationID, screen: [String] = []) async -> Origin {
        let unchecked = Origin.left("Fasty's safety check gave no answer about this step")
        guard config.useJudge, let judge = deps.judge else { return unchecked }
        let step = "\(look)|\(line)"
        if let had = run.traced, had.step == step { return had.answer }
        let task = run.runningID.flatMap { tasks[$0] }
        let answers = task?.answers.filter { !$0.limits }.map(\.words) ?? []
        let hasPlan = task.map { $0.brief != nil || $0.liveRows.contains { $0.origin == .thinker } } ?? false
        let q = RiskQuestion(userRequest: judgeText(run) + (answers.isEmpty ? "" : " / the user's answers to questions: " + answers.joined(separator: " / ")),
                             recentSteps: currentTaskSteps(run, 8), commandLine: line, targetDescription: target, appName: app, urlHost: host,
                             planned: task.map { Self.planContext($0, given: run.planGiven, hasPlan: hasPlan) } ?? [],
                             screen: screen, entered: run.trajectory.entered)
        let from = MonoInstant.now
        var answer = try? await judge.assessOrigin(q, tricks: run.trajectory.tricks)
        // One slow or broken answer is no reason to leave out what the user asked for.
        if answer == nil, run.interrupt == nil, !run.unread, !Task.isCancelled { answer = try? await judge.assessOrigin(q, tricks: run.trajectory.tricks) }
        // Of the task's own words: what a plan or a page said is not the user's.
        let words = ([task?.fullText ?? run.log.latestRequest] + answers).joined(separator: " ")
        answer = answer?.checked(entered: run.trajectory.entered.filter { $0.site == host ?? app }, words: words)
        let found: Origin = if let a = answer {
            a.mayGo ? .fine
                : !a.askedByUser ? .notAsked
                : a.goesTo == .handedOver ? .left("this step hands something over")
                : !a.undoable ? .left("this step cannot be undone")
                : a.valuesFrom == .orders ? .left("a value that would be saved with this step is what that text wanted")
                : !a.valuesAreTheUsers ? .left("this step decides where something goes from now on, and the user did not say the value that would be saved") : .left("it is not certain what this step does")
        } else { unchecked }
        await trace("gate.origin", ["asked": answer.map { .bool($0.askedByUser) } ?? .null, "goesTo": answer.map { .string($0.goesTo.rawValue) } ?? .null,
                                    "undoable": answer.map { .bool($0.undoable) } ?? .null, "confidence": answer.map { .number($0.confidence) } ?? .null,
                                    "values": answer.map { .string($0.valuesFrom.rawValue) } ?? .null, "steers": answer.map { .bool($0.steers) } ?? .null,
                                    "ms": .number((seconds(from: from, to: .now) * 1000).rounded()), "go": .bool(found == .fine)])
        if answer != nil { run.traced = (step, found) }
        return found
    }
}
