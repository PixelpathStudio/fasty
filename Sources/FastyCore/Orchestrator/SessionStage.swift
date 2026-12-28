import CoreGraphics
import FastyPlatform
import Foundation

/// The stage (STAGE_PLAN): Fasty explains by showing. The session owns the one stage of the
/// screen, gives it time, keeps its marks on what they mark, and tells the UI what to show. It needs no app, no pointer and no keyboard, so nothing here waits for another task.
extension Session {
    // MARK: What a task writes

    /// A stage command of the hands'.
    func stage(_ run: TaskRun, _ c: StageCommand, obs: Observation, baseline: FreshnessFingerprint?) async -> (Outcome, String?) {
        let id = run.id
        if stage.part(id)?.dismissed == true {
            return (.skipped("the user closed the explanation: write nothing more for the stage unless they ask again"), nil)
        }
        /// The end of a mark, or why it has none.
        func end(_ t: StageTarget) async -> (end: StageEnd?, pin: StagePin?, why: Outcome) {
            switch t {
            case .node(let n):
                guard stage.part(id)?.names.contains(n) == true else { return (nil, nil, .failed("there is no part named \(n) on the stage: `node \(n) \"…\"` makes it")) }
                return (.node(n), nil, .ok)
            case .screen(let t):
                guard let p = await pin(t, run, obs) else { return (nil, nil, .stale("target no longer exists")) }
                if await covered(p) { return (nil, nil, .failed(Self.coveredLine)) }
                return (.pin(stage.newPin()), p, .ok)
            case .words(let words):
                guard let p = await pin(words: words, run, obs, baseline) else {
                    return (nil, nil, .failed("the page does not have the words \"\(ObservationRenderer.truncate(words, 80))\": copy a short run of them exactly from what was read, or mark an element by its id"))
                }
                if await covered(p) { return (nil, nil, .failed(Self.coveredLine)) }
                return (.pin(stage.newPin()), p, .ok)
            }
        }
        /// The ends of a mark, all or none.
        func ends(_ targets: [StageTarget]) async -> (ends: [StageEnd], pins: [Int: StagePin], why: Outcome?) {
            var out: [StageEnd] = [], places: [Int: StagePin] = [:]
            for t in targets {
                let e = await end(t)
                guard let found = e.end else { return ([], [:], e.why) }
                out.append(found)
                if case .pin(let n) = found { places[n] = e.pin }
            }
            return (out, places, nil)
        }
        let on = await stageDisplay(run, obs)
        let marked = await ends(c.targets)
        if let why = marked.why { return (why, nil) }
        var pins = marked.pins
        var note: String?
        let item: StageItem
        switch c {
        case .clear:
            stage.clear(id)
            checkPictures(run)
            // The check of its `done` knows of it, and how the screen is after it.
            let empty = stage.shown == nil
            tasks.update(id) { $0.didStep(empty ? "cleared the explanation: nothing Fasty drew is on the screen now" : "cleared its drawing: what was drawn leaves the screen once it was told") }
            startStage()
            return (.ok, nil)
        case .beat(let line):
            stage.close(line, task: id, display: on.frame, usable: on.usable)
            run.explainedAt = .now
            run.marked = []
            // What was explained is part of what the task did: the check of its `done` and the
            // task after it know of it.
            let drew = stage.part(id)?.beats.last?.drew ?? ""
            tasks.update(id) {
                $0.didStep(TaskItem.told(line) + (drew.isEmpty ? "" : " (drawn with it: " + ObservationRenderer.truncate(drew, 160) + ")"))
            }
            startStage()
            return (.ok, nil)
        case .spot(_, let text): item = .spot(marked.ends, text)
        case .mark(let kind, _, let text, let tone): item = .mark(kind, marked.ends[0], text, tone)
        case .arrow(_, _, let text, let tone): item = .arrow(marked.ends[0], marked.ends[1], text, tone)
        case .pen(let points):
            let g = points.map(obs.space.toGlobal)
            let box = g.dropFirst().reduce(CGRect(origin: g[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            let n = stage.newPin()
            pins[n] = await place(box, run, obs)
            item = .pen(n, g.map { CGPoint(x: $0.x - box.minX, y: $0.y - box.minY) })
        case .picture(let kind, let title):
            // A new picture begins on an empty board, and not over the page explained before it.
            if stage.part(id)?.hasEarlier == true {
                stage.clear(id)
                checkPictures(run)
            }
            item = .picture(kind, title)
        case .axis(let a):
            if let why = (stage.part(id)?.board ?? StageIdea()).refusesAxis { return (.failed(why), nil) }
            item = .axis(a)
        case .node(let n):
            var n = n
            if let why = stage.part(id)?.board.refuses(n) { return (.failed(why), nil) }
            if let icon = n.icon, !StageRenderer.knows(icon: icon) {
                n.icon = nil
                note = "the system has no symbol \"\(icon)\": the part shows without one"
            }
            item = .node(n)
        case .link(let l):
            let names = stage.part(id)?.names ?? []
            if let missing = [l.from, l.to].first(where: { !names.contains($0) }) {
                return (.failed("there is no part named \(missing) on the stage: `node \(missing) \"…\"` first"), nil)
            }
            if let why = stage.part(id)?.board.refusesLink { return (.failed(why), nil) }
            item = .link(l)
        case .value(let name, let number, let unit, let finding):
            guard stage.part(id)?.names.contains(name) == true else { return (.failed("there is no part named \(name) on the stage: `node \(name) \"…\"` first"), nil) }
            if let why = stage.part(id)?.board.refusesValue { return (.failed(why), nil) }
            var from: String?
            if let finding {
                // An amount with a source is one that source gives.
                guard let f = tasks[id]?.found?.first(where: { $0.number == finding }) else { return (.failed("there is no finding f\(finding)"), nil) }
                guard Self.states((f.facts + f.quotes).joined(separator: " "), number) else { return (.failed("finding f\(finding) does not give \(number.formatted())"), nil) }
                from = f.url.flatMap(Self.site) ?? f.title
            }
            item = .value(.init(name: name, number: number, unit: unit, source: from))
        }
        // A stop, or the owner closing it, came while the marks' places were read.
        guard run.interrupt == nil, tasks[id]?.status == .running else { return (.cancelledByUser, nil) }
        stage.add(item, pins: pins, task: id, display: on.frame, usable: on.usable)
        run.explainedAt = .now
        run.marked += marked.pins.keys.sorted().map { n in
            let p = marked.pins[n]
            let what = p?.words ?? p?.element.flatMap { obs.elements[$0]?.label } ?? ""
            return c.name + (what.isEmpty ? "" : " on \"\(ObservationRenderer.truncate(what, 60))\"")
        }
        // The first thing the owner sees of an explanation is its first action.
        await traceFirstAction(task: id, posted: .now, command: nil, path: "stage", kind: c.name)
        startStage()
        return (.ok, note)
    }

    /// The text gives this number, however its digits are grouped.
    static func states(_ text: String, _ number: Double) -> Bool {
        text.replacing(/(\d)[,\u{202F}\u{A0}](?=\d{3})/) { "\($0.output.1)" }.matches(of: /\d+(?:\.\d+)?/).contains { Double($0.output) == abs(number) }
    }

    /// A finished section of a lesson, told: its line, with the part of the screen it is about.
    func tellSection(_ run: TaskRun, _ line: String, at box: CGRect?) {
        guard let on = lessonDisplay(box) else { return }
        run.explainedAt = .now
        if let box {
            let n = stage.newPin()
            // While the hands go on with the next section the rest of the surface stays bright:
            // the finished one gets a box. The last one is framed.
            let goesOn = tasks[run.id]?.missingRows.isEmpty == false
            stage.add(goesOn ? .mark(.box, .pin(n), nil) : .spot([.pin(n)], nil), pins: [n: StagePin(frame: box)], task: run.id, display: on.frame, usable: on.usable)
            // Its window and its picture are read beside it: it shows at once and follows from then on.
            Task {
                guard let obs = await run.builder.last else { return }
                let p = await self.place(box, run, obs)
                self.stage.setPins([n: p], task: run.id)
            }
        }
        stage.close(line, task: run.id, display: on.frame, usable: on.usable)
        startStage()
    }

    private func lessonDisplay(_ box: CGRect?) -> DisplayInfo? {
        box.flatMap { b in lastDisplays.first { $0.frame.contains(CGPoint(x: b.midX, y: b.midY)) } } ?? lastDisplays.first(where: \.isMain) ?? lastDisplays.first
    }

    /// The display a task explains on: the one that shows the window it looks at, else the main one.
    private func stageDisplay(_ run: TaskRun, _ obs: Observation) async -> DisplayInfo {
        let scene = await deps.scene.scene()
        lastDisplays = scene.displays
        return obs.fingerprint.windowFrame.flatMap { scene.display(showing: $0) } ?? scene.displays.first(where: \.isMain) ?? scene.displays.first
            ?? DisplayInfo(id: 0, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)
    }

    // MARK: What marks are on

    private func pin(_ t: Target, _ run: TaskRun, _ obs: Observation) async -> StagePin? {
        switch t {
        case .point(let p, _):
            let g = obs.space.toGlobal(p)
            return await place(CGRect(x: g.x - 22, y: g.y - 22, width: 44, height: 44), run, obs)
        case .element(let id):
            // An element of the app is followed by itself; words read from the picture are a place.
            guard let live = await deps.ax.resolve(id) else {
                guard let frame = obs.elements[id]?.frame else { return nil }
                return await place(frame, run, obs)
            }
            var p = await located(live.frame, obs)
            p.element = id
            p.pid = live.pid
            p.text = obs.elements[id].flatMap { e in [e.value, e.label].compactMap { $0 }.first { $0.count >= 4 } }
            // The scroll area that shows it: out of its sight it is not marked.
            p.clip = obs.elements.values.filter { ($0.scroll != nil || $0.role == "AXScrollArea" || $0.role == "AXWebArea") && $0.frame.insetBy(dx: -2, dy: -2).contains(live.frame) && $0.id != id }
                .map(\.frame).min { $0.width * $0.height < $1.width * $1.height }
            return p
        }
    }

    /// Words of the page the task works in now, wherever on it they are: the script may have
    /// opened it since the look. What accessibility does not know is read from the picture;
    /// nothing is marked by guess.
    private func pin(words: String, _ run: TaskRun, _ obs: Observation, _ baseline: FreshnessFingerprint?) async -> StagePin? {
        let taskTarget = await run.builder.targetPID
        guard let pid = await taskFront(run, baseline: baseline) ?? taskTarget ?? obs.targetPID else { return nil }
        // A page that has just loaded gives its text a moment later.
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(250)) }
            let scene = await screenView(run)
            guard let f = await deps.ax.find(words, in: scene.scope(of: pid)) else { continue }
            var p = await located(f.frame, obs)
            // It may lie out of view: its window is the one that shows the page.
            let middle = CGPoint(x: f.page.midX, y: f.page.midY)
            if let w = scene.windows.first(where: { $0.pid == pid && $0.isOrdinary && $0.bounds.contains(middle) }) {
                p.window = w.number
                p.windowFrame = w.bounds
            }
            p.element = f.element
            p.pid = pid
            p.lines = f.lines
            p.clip = f.page
            p.site = f.url.flatMap(Self.site)
            if f.exact { p.words = words }
            p.unread = f.exact && f.lines.isEmpty
            return p
        }
        let scene = await screenView(run)
        guard let window = scene.windows(of: pid).first?.bounds, let seen = await deps.textReader?.read(region: window, accurate: false),
              let places = WordsOnPage.places(of: words, among: seen), let first = places.first else { return nil }
        let all = places.dropFirst().reduce(first) { $0.union($1) }
        var p = await place(all, run, obs)
        p.lines = places.map { $0.offsetBy(dx: -all.minX, dy: -all.minY) }
        return p
    }

    static let coveredLine = "that part of the page is under something else on the page now (a pop-up, a banner): nobody would see the mark. Look, close what lies over it, then mark it"

    /// Something on its own page lies over what is in view of it.
    private func covered(_ p: StagePin) async -> Bool {
        guard let id = p.element else { return false }
        // Each line at its two ends as well: a pop-up often hides only one side of it.
        let points = p.places.flatMap { r in
            (r.width > 60 ? [r.minX + 6, r.midX, r.maxX - 6] : [r.midX]).map { CGPoint(x: $0, y: r.midY) }
        }.filter { p.clip?.contains($0) ?? true }
        return await deps.ax.isCovered(id, at: Array(points.prefix(6)))
    }

    /// The hands are told once that what a line points at lies under something on its page.
    func coveredMarks(_ run: TaskRun) -> [String] {
        guard stage.shown?.task == run.id, stage.pinsOfBeat.contains(where: { $0.value.covered }) else {
            // It is gone: the next one is told again.
            run.coverTold = false
            return []
        }
        guard !run.coverTold else { return [] }
        run.coverTold = true
        let line = stage.shown?.told.last.map { " The line shown now is \"\(ObservationRenderer.truncate($0, 120))\"." } ?? ""
        return ["- something on the page (a pop-up, a banner) lies over what the explanation points at, so its marks do not show.\(line) Close what lies over it; the marks come back by themselves. Write no line again that was written; then `done`."]
    }

    /// The name of a page's site, as it is shown.
    static func site(_ address: String) -> String? {
        URL(string: address)?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
    }

    /// A beat that points at the page begins with its part in view (VISUAL_PLAN 3.5): the page
    /// moves with the explanation, wherever the owner scrolled it meanwhile.
    private func bringBeatIntoView() async {
        guard let t = stage.telling, !t.begun, stageBrought?.task != t.task || stageBrought?.beat != t.beat else { return }
        stageBrought = (t.task, t.beat)
        await bringPageForward(t.task)
        for (_, p) in stage.pinsOfBeat.sorted(by: { $0.key < $1.key }) {
            guard let id = p.element, let clip = p.clip else { continue }
            // Asked also of one that seems to be in view: of a part half scrolled away a browser
            // tells only the piece that shows. A part that is all in view stays where it is.
            guard await deps.ax.bringIntoView(id) else { continue }
            if clip.contains(p.place) {
                try? await Task.sleep(for: .milliseconds(50))
                if await deps.ax.resolve(id)?.frame == p.frame { continue }
            }
            // The page glides there: it is looked at again until it stands still, half a second at most.
            var was = CGRect.null
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(50))
                let now = await deps.ax.resolve(id)?.frame ?? .zero
                if now == was { break }
                was = now
            }
            _ = await followPins()
            return
        }
    }

    /// What a beat points at cannot be seen under another window: its own window comes to the
    /// front, when the hands are free to do it (nobody types or clicks, and nothing is watched in
    /// full screen).
    private func bringPageForward(_ task: UUID) async {
        guard !unseen, let input = deps.input else { return }
        let scene = await deps.scene.scene()
        for (_, p) in stage.pinsOfBeat.sorted(by: { $0.key < $1.key }) {
            guard let w = scene.windows.first(where: { $0.number == p.window }) else { continue }
            let shown = (p.clip ?? p.place).intersection(w.bounds)
            guard !shown.isNull, Self.top(scene, at: CGPoint(x: shown.midX, y: shown.midY))?.number != w.number else { continue }
            let owner = Leases.Owner.task(task), had = leases.holder == owner
            guard await handsGranted(to: owner), leases.acquire(owner) else { return }
            _ = await input.perform(.raise(w))
            if !had { leases.release(owner) }
            for _ in 0..<20 {
                if Self.top(await deps.scene.scene(), at: CGPoint(x: shown.midX, y: shown.midY))?.number == w.number { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            await noteFront()
            _ = await followPins()
            return
        }
    }

    /// Words whose place inside their paragraph the app did not say, read from the picture now
    /// that they show.
    private func readPlaces() async {
        guard let task = stage.shown?.task, let reader = deps.textReader else { return }
        for (n, p) in stage.pinsInUse where p.shows && p.unread {
            guard let words = p.words else { continue }
            var found = p
            found.unread = false
            if let seen = await reader.read(region: p.frame.insetBy(dx: -6, dy: -6), accurate: false), let places = WordsOnPage.places(of: words, among: seen) {
                found.lines = places.map { $0.offsetBy(dx: -p.frame.minX, dy: -p.frame.minY) }
            }
            stage.setPins([n: found], task: task)
        }
    }

    /// A place on the screen with no element: known by what it looks like.
    private func place(_ r: CGRect, _ run: TaskRun, _ obs: Observation) async -> StagePin {
        var p = await located(r, obs)
        p.picture = await deps.screen?.picture(of: r)
        return p
    }

    private func located(_ r: CGRect, _ obs: Observation) async -> StagePin {
        let c = CGPoint(x: r.midX, y: r.midY)
        let scene = await deps.scene.scene()
        lastDisplays = scene.displays
        let target = scene.windows.first { $0.number == obs.fingerprint.targetWindowNumber && $0.bounds.contains(c) }
        let w = target ?? Self.top(scene, at: c)
        return StagePin(frame: r, window: w?.number, windowFrame: w?.bounds)
    }

    /// The app window that shows at a point.
    static func top(_ scene: Scene, at p: CGPoint) -> WindowInfo? {
        scene.windows.first { $0.isOrdinary && $0.pid != ProcessInfo.processInfo.processIdentifier && $0.bounds.contains(p) }
    }

    /// Reads where the marks' things are now. Returns whether any of them moved, went or came.
    private func followPins() async -> Bool {
        let pins = stage.pinsInUse
        guard let task = stage.shown?.task, !pins.isEmpty else { return false }
        let scene = await deps.scene.scene()
        lastDisplays = scene.displays
        let looks = stageCoverLooked.map { seconds(from: $0, to: .now) >= 0.3 } ?? true
        if looks { stageCoverLooked = .now }
        var now: [Int: StagePin] = [:]
        for (n, was) in pins {
            var p = was
            let window = was.window.flatMap { w in scene.windows.first { $0.number == w } }
            let moved = window.flatMap { w in was.windowFrame.map { CGPoint(x: w.bounds.minX - $0.minX, y: w.bounds.minY - $0.minY) } } ?? .zero
            p.windowFrame = window?.bounds ?? was.windowFrame
            p.clip = was.clip?.offsetBy(dx: moved.x, dy: moved.y)
            var there = true
            if let id = was.element {
                var live = await deps.ax.resolve(id)?.frame ?? .zero
                there = live.width > 0 && live.height > 0
                // A page may make itself anew once it has loaded: the same words are there as
                // another element.
                if !there, let again = await foundAgain(was, scene) {
                    p.element = again.element
                    if was.words != nil { p.lines = again.lines }
                    live = again.frame
                    p.frame = live
                    there = live.width > 0 && live.height > 0
                }
                if there {
                    // The page broke its lines anew: where the words stand is not known any more.
                    if live.size != p.frame.size, p.words != nil {
                        p.lines = []
                        p.unread = true
                    }
                    p.frame = live
                }
            } else {
                p.frame = was.frame.offsetBy(dx: moved.x, dy: moved.y)
            }
            // Seen: it is there, its window is the one that shows at its place, and it is not
            // scrolled out of the part of the window that shows it.
            let c = CGPoint(x: p.place.midX, y: p.place.midY)
            p.visible = there && (was.window == nil || Self.top(scene, at: c)?.number == was.window) && (p.clip?.contains(c) ?? true)
            // Asked of the app a few times a second: each answer is a call to it.
            if looks, p.visible { p.covered = await covered(p) }
            // A place is over when something else shows there. Where its window went it is looked
            // at afresh: what it looks like there is what it is compared with from then on.
            if was.element == nil, p.visible, let picture = was.picture {
                if moved != .zero {
                    p.picture = await deps.screen?.picture(of: p.frame)
                } else if let there = await deps.screen?.picture(of: p.frame), let share = picture.changedShare(in: there), share > 0.35 {
                    p.gone = true
                }
            }
            if p != was { now[n] = p }
        }
        guard !now.isEmpty, stage.shown?.task == task else { return false }
        stage.setPins(now, task: task)
        return true
    }

    /// What a mark is on, looked for by its words where its element is gone: twice a second at most.
    private func foundAgain(_ p: StagePin, _ scene: Scene) async -> FoundWords? {
        guard let words = p.words ?? p.text, let pid = p.pid, stageLookedAgain[words].map({ seconds(from: $0, to: .now) >= 0.5 }) ?? true else { return nil }
        stageLookedAgain[words] = .now
        // The same words on the page of another site are not what was marked.
        guard let f = await deps.ax.find(words, in: scene.scope(of: pid)), p.site == nil || f.url.flatMap(Self.site) == p.site else { return nil }
        return f
    }

    // MARK: Time

    /// The stage has something: its loop runs until it has nothing.
    func startStage() {
        guard stageLoop == nil else { return }
        stageLoop = Task { [weak self] in
            var last = MonoInstant.now
            while !Task.isCancelled, let self {
                let now = MonoInstant.now
                let went = seconds(from: last, to: now)
                last = now
                guard let pause = await self.stageTick(went) else { return }
                try? await Task.sleep(for: .milliseconds(pause))
            }
        }
    }

    /// One turn of the loop. Returns how long to the next, in ms; nil: there is nothing left to show.
    private func stageTick(_ went: Double) async -> Int? {
        if await followPins() { stageMovedAt = .now }
        // A task that was stopped takes its explanation with it.
        for p in stage.parts where stopped(p.task) {
            stage.remove(p.task)
            if stage.shown == nil { stageFadedAt = nil }
        }
        // Paused as a whole, it leaves the Mac bright for whatever the owner does meanwhile.
        if let id = stage.shown?.task, taskPaused(id) {
            // Another task's explanation does not wait for a pause to end.
            if !stage.giveWay(to: { !self.taskPaused($0) }) { _ = stage.lift() }
        }
        if !stagePaused {
            await bringBeatIntoView()
            let quiet = lastTouch.map { seconds(from: $0, to: .now) } ?? .infinity
            if let line = stage.advance(went, writing: { self.writesOn($0) }, quiet: quiet) { emit(.stageLine(line)) }
            await readPlaces()
        }
        await lookForRoom()
        // One whose task is over is kept only until it was told.
        for p in stage.parts where (p.asleep || p.dismissed) && tasks[p.task]?.status != .running { stage.remove(p.task) }
        await showStage()
        // What is marked moves (a scroll, a window dragged): as often as the screen is drawn.
        guard stage.shown == nil else { return stageMovedAt.map { seconds(from: $0, to: .now) < 0.6 } ?? false ? 16 : 60 }
        stageLoop = nil
        stageLookedAgain = [:]
        stageLooked = nil
        return nil
    }

    /// Nothing of it goes on: the owner said "wait" or is speaking, or its task is paused.
    private var stagePaused: Bool {
        if stage.held || voiceHolds() || stageFaded { return true }
        guard let id = stage.shown?.task else { return false }
        // Words of the owner's the hands have not read: they may change what comes next.
        return taskPaused(id) || runs[id]?.unread == true
    }

    private func stopped(_ id: UUID) -> Bool {
        guard let t = tasks[id] else { return true }
        return [.cancelled, .failed].contains(t.status) || t.status == .paused && t.pause == .stopped
    }

    private func taskPaused(_ id: UUID) -> Bool { runs[id]?.phase == .paused || tasks[id]?.status == .paused }

    /// The task is still writing its explanation: it works, and has gone to nothing else since.
    private func writesOn(_ id: UUID) -> Bool {
        guard let run = runs[id], run.working, !run.explainedAll else { return false }
        guard let acted = run.lastActionAt, let explained = run.explainedAt else { return true }
        return acted < explained
    }

    /// What it shows now goes to the overlay, and its drawing onto its own task's pictures.
    /// Reads where the page that is explained is empty, for the words that are written on it: when
    /// another place is explained, and again once the page stands still elsewhere.
    private func lookForRoom() async {
        guard let part = stage.shown, let pin = stage.pinsOfBeat.min(by: { $0.key < $1.key })?.value, let window = pin.windowFrame else { return }
        let now = StageLooked(task: part.task, beat: part.now, window: window, place: pin.place)
        guard now != stageLooked else { return }
        // While it moves, the words stay where they are beside it.
        if let was = stageLooked, was.task == now.task, was.beat == now.beat, stageMovedAt.map({ seconds(from: $0, to: .now) < 0.25 }) ?? false { return }
        stageLooked = now
        stage.setRoom(await deps.screen?.picture(of: window).flatMap(StageRoom.init), task: part.task)
    }

    private func showStage() async {
        let own = await deps.user.ownWindows()
        // Nothing it is made of changed: it is not made again.
        let faded = stageFaded
        let from = StageSource(stage: stage.source, displays: lastDisplays, own: own, faded: faded)
        guard from != stageSource else { return }
        stageSource = from
        let view = faded ? nil : stage.view(displays: lastDisplays, own: own)
        guard view != stageShown else { return }
        if stageShown == nil { stageFront = frontPID == ProcessInfo.processInfo.processIdentifier ? nil : frontPID }
        stageShown = view
        emit(.stage(view))
        let task = stage.shown?.task
        if let before = stageDrawn, before != task { await runs[before]?.builder.setMarks([]) }
        stageDrawn = task
        if let task { await runs[task]?.builder.setMarks(view?.drawing ?? []) }
    }

    // MARK: Its end

    /// The task is over: what it explained goes with it once it was told; marks it only showed
    /// stay for their while.
    func stageLeft(_ id: UUID) {
        if stage.part(id).map({ $0.asleep || $0.dismissed }) ?? false { stage.remove(id) }
    }

    /// A task that explains something ends when it was told, and a while after it: a question
    /// about it is this task's, and adds to the same stage. Its answer is there meanwhile.
    /// Returns whether the answer was shown already, and what was found wrong in its pictures
    /// meanwhile: the hands put that right before the task ends.
    func explained(_ run: TaskRun, answer: String) async -> (shown: Bool, wrong: [String]) {
        run.explainedAll = true
        defer { run.explainedAll = false }
        guard !stage.finished(run.id) else { return (false, []) }
        let id = run.id
        if !answer.isEmpty { emit(.answerReady(task: id, text: answer)) }
        tasks.update(id) { $0.busyWith = "Explaining" }
        emitTasks()
        run.beginWait()
        defer { run.endWait() }
        // Its work is done. The apps nothing on the stage points at are free for other tasks, and
        // so is its place among those that work at once.
        let marked = Set(stage.part(id)?.pins.values.compactMap(\.window) ?? [])
        let apps = await deps.scene.scene().windows.filter { marked.contains($0.number) }.map(\.pid)
        leases.releaseApps(of: id, keeping: Set(apps))
        giveBackHands(run)
        await startNext()
        let from = MonoInstant.now
        var wrong: [String] = []
        while run.interrupt == nil, !run.unread, !Task.isCancelled, !stage.finished(id) {
            wrong = pictureFaults(run)
            if wrong.isEmpty { wrong = coveredMarks(run) }
            if !wrong.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await trace("stage.told", .object(correlation(id).merging([
            "s": .number((seconds(from: from, to: .now) * 10).rounded() / 10),
            "ended": .string(run.interrupt != nil ? "stopped" : run.unread ? "unread words" : wrong.isEmpty ? "told" : "something to put right"),
        ]) { a, _ in a }))
        return (!answer.isEmpty, wrong)
    }

    /// The owner said something to a task that explains: what it had still to tell was written
    /// without those words and is taken back. Returns the lines for the hands.
    func stageHears(_ run: TaskRun) -> [String] {
        stage.welcome(run.id)
        guard let p = stage.part(run.id), p.explains, !p.asleep else { return [] }
        let untold = stage.cut(run.id)
        // The record says what was told, and these were not.
        tasks.update(run.id) { t in for line in untold { t.untold(line) } }
        guard let last = p.told.last else { return [] }
        return ["harness: you were explaining on the stage, and the last line said was \"\(ObservationRenderer.truncate(last, 200))\". What was drawn up to there still shows."
            + (untold.isEmpty ? "" : " Not told, and taken back: " + untold.map { "\"" + ObservationRenderer.truncate($0, 120) + "\"" }.joined(separator: ", ") + ".")
            + " If the words are about it, answer them on the stage first, then write again what is still worth telling."]
    }

    /// What is explained on the stage now, for the judge of the owner's words. Nil: nothing.
    public var explanationNow: String? {
        guard let p = stage.shown else { return nil }
        let asked = tasks[p.task].map { "\($0.label), \"\(ObservationRenderer.truncate($0.fullText, 160))\"" } ?? "a task that is over"
        return "for \(asked)" + (p.told.last.map { "; the line shown now: \"\(ObservationRenderer.truncate($0, 200))\"" } ?? "") + (stage.held ? "; the user told it to wait" : "")
    }

    // MARK: Words about it (VISUAL_PLAN 3.2)

    /// "Stop" was heard in words still being said: the drawing leaves the screen at once, and
    /// comes back when the words turn out to mean something else.
    private var stageFaded: Bool {
        if softStop != nil { return true }
        guard let since = stageFadedAt else { return false }
        return seconds(from: since, to: .now) < Self.fadedSeconds
    }

    /// The longest it stays away for a reading of the words that does not come.
    static let fadedSeconds = 7.0

    /// What the judge read the owner's words to want of the explanation, done at once and with
    /// no other call, whichever task the words went to. True: they wanted nothing else, and are
    /// no task's.
    func explanationReading(_ r: ExplanationReading?) async -> Bool {
        stageFadedAt = nil
        guard let r, r != .none, stage.shown != nil else {
            if stage.shown != nil { startStage() }
            return false
        }
        await trace("stage.words", ["wants": .string(r.rawValue)])
        switch r {
        case .goOn:
            stage.held = false
            startStage()
            return true
        case .end, .endAndMore:
            await closeStage()
            return r == .end
        case .none, .change:
            startStage()
            return false
        }
    }

    /// The run explains, and has not the hands: the owner's mouse and keys take nothing from it.
    func explaining(_ run: TaskRun) -> Bool {
        guard !run.tookHands, let p = stage.part(run.id) else { return false }
        return !p.asleep && !p.dismissed
    }

    // MARK: What the owner does

    /// The owner pressed, scrolled or typed somewhere on the Mac: what is dark there is theirs
    /// again at once. Escape ends the explanation.
    func touched(_ e: PhysicalInputEvent) async {
        lastTouch = e.at
        if !ownTabs.isEmpty { Task { await self.noteOwnersUse(e) } }
        guard let view = stageShown else { return }
        if e.kind == .keyDown, e.keyCode == 53 {
            // The same key is no taking over (`onPhysicalInput`).
            stageEscape = e.at
            return await closeStage()
        }
        guard e.kind == .keyDown || e.location.map(view.shades) ?? true, stage.lift() else { return }
        await showStage()
    }

    /// Another app came to the front. When the owner went there, what is drawn is over
    /// something else of theirs now: it goes.
    func stageFrontChanged(to pid: pid_t) async {
        guard stage.shown != nil, pid != ProcessInfo.processInfo.processIdentifier, pid != stageFront else { return }
        let owners = leases.handsTask == nil && stageFront != nil && (lastTouch.map { seconds(from: $0, to: .now) < 1.5 } ?? false)
        stageFront = pid
        if owners { await closeStage() }
    }

    /// One thing at a time: what `run` explains, drawn or on a page, is told before its next step
    /// moves the screen, and has left by then; and "wait" said over the explanation holds that step too.
    func waitsForGoOn(_ run: TaskRun, leaving: Bool) async -> WaitEnd {
        func held() -> Bool { stage.held && stage.shown?.task == run.id || stage.needsTheScreen(run.id, leaving: leaving) }
        stage.seal(run.id)
        guard held() else {
            await clearsTheScreen(run, leaving: leaving)
            return .go
        }
        giveBackHands(run)
        run.beginWait()
        defer { run.endWait() }
        while held() {
            if Task.isCancelled || run.stopRequested || run.interrupt != nil { return .stopped }
            if run.corrected { return .corrected }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await clearsTheScreen(run, leaving: leaving)
        return .go
    }

    /// What was told does not stand over a screen that moves: a drawing leaves before any step,
    /// marks on a page before another page opens.
    private func clearsTheScreen(_ run: TaskRun, leaving: Bool) async {
        guard stage.shown?.task == run.id, leaving || stageShown?.isDrawn == true else { return }
        stage.putAway(run.id)
        await showStage()
    }

    /// Escape, the clear button, words that end it: the explanation is over now, and so is the
    /// task when it had nothing else to do.
    public func closeStage() async {
        guard let id = stage.shown?.task else { return }
        stage.dismiss()
        // The stop was for what is gone: the next explanation is not kept away by it.
        stageFadedAt = nil
        await showStage()
        await trace("stage.closed", [:])
        guard let run = runs[id], run.working, !run.explainedAll, run.interrupt == nil, tasks[id]?.onlyExplains == true else { return }
        run.interrupt = .explained
        run.permit.revoke()
        run.currentTurn?.cancel()
        abortAction(of: run)
    }

    /// A task acts under the shade of its own explanation: it lifts, so the owner sees it.
    func actsUnderStage(_ run: TaskRun, _ r: CGRect) {
        guard stage.shown?.task == run.id, let view = stageShown, view.shades(CGPoint(x: r.midX, y: r.midY)), stage.lift() else { return }
        startStage()
    }

    /// "Wait", "continue", "go back", "again" while something is explained. False: nothing is.
    func stageControl(_ c: Control) async -> Bool {
        guard stage.shown != nil else { return false }
        switch c {
        case .clear: await closeStage()
        case .halt:
            stage.held = true
            startStage()
            // Spoken to a task that does something else meanwhile: that one stops too.
            return addressedRun.map { $0.id == stage.shown?.task } ?? true
        case .resume:
            guard stage.held else { return false }
            stage.held = false
            startStage()
            return tasks.paused == nil && !runs.values.contains { $0.loop != nil && $0.phase == .paused }
        case .next: stage.next()
        case .back: stage.back()
        case .again: stage.again()
        default: return false
        }
        startStage()
        return true
    }
}

/// What the stage's view was last made of.
/// What the empty places were looked for with.
struct StageLooked: Equatable {
    var task: UUID
    var beat: Int
    var window: CGRect
    var place: CGRect
}

struct StageSource: Equatable {
    var stage: Stage.Source
    var displays: [DisplayInfo]
    var own: [CGRect]
    var faded = false
}
