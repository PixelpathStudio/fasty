import CoreGraphics
@testable import FastyCore
import FastyPlatform
import Foundation
import Synchronization
import Testing

/// SMART_DESIGN_PLAN 5.10, second part: several tasks at once. The pointer, the keyboard and the
/// clipboard are one pair of hands, lent to one task for a whole unit of work.
@Suite("Parallel tasks: the hands and the apps")
struct ParallelLeaseTests {
    let a = UUID(), b = UUID(), c = UUID()

    @Test("The hands go to one task at a time; the others wait in line, first come first served")
    func theLine() {
        var l = Leases()
        let first = l.acquire(.task(a))
        #expect(first)
        #expect(l.handsTask == a)
        // Never handed over while it holds them.
        let second = l.acquire(.task(b))
        #expect(!second)
        #expect(!l.mayActivate(for: .task(b), frontFullScreen: false))
        #expect(l.ahead(of: .task(b)) == .task(a))
        l.queue(b)
        l.queue(c)
        l.queue(b)
        #expect(l.line == [b, c])
        // The holder asks again for the next step of the same script while another task waits
        // in line: nobody is ahead of it, or the two would wait for each other for ever.
        #expect(l.ahead(of: .task(a)) == nil)
        #expect(l.mayActivate(for: .task(a), frontFullScreen: false))
        let again = l.acquiring(.task(a))
        #expect(again.granted && again.change == nil)
        #expect(l.line == [b, c])
        l.release(.task(a))
        // Free, but not for the one that asked second.
        #expect(!l.mayActivate(for: .task(c), frontFullScreen: false))
        #expect(l.ahead(of: .task(c)) == .task(b))
        #expect(l.mayActivate(for: .task(b), frontFullScreen: false))
        let third = l.acquire(.task(b))
        #expect(third)
        #expect(l.line == [c])
        // A task that stops leaves the line and gives back what it holds.
        l.queue(a)
        let gaveBack = l.leave(b)
        #expect(gaveBack == Leases.Change(event: .release, owner: .task(b)))
        let nothing = l.leave(c)
        #expect(nothing == nil)
        #expect(l.line == [a] && l.holder == nil)
    }

    @Test("An app is one task's at a time; two tasks waiting for each other's app are found out")
    func theApps() {
        var l = Leases()
        let r1 = l.claim(20, for: a)
        #expect(r1 == .yours)
        let r2 = l.claim(30, for: b)
        #expect(r2 == .yours)
        let r3 = l.claim(20, for: b)
        #expect(r3 == .wait(a))
        #expect(l.appWaits[b] == 20)
        // Waiting would never end: a has what b waits for, and wants what b has.
        let r4 = l.claim(30, for: a)
        #expect(r4 == .never(b))
        #expect(l.appWaits[a] == nil)
        // The first task ends: its app is free for the one that waited.
        l.leave(a)
        let r5 = l.claim(20, for: b)
        #expect(r5 == .yours)
        #expect(l.apps(of: b) == [20, 30])
        #expect(l.appWaits[b] == nil)
    }

    @Test("Words that leave a task free the apps it took up after they came, and no other")
    func appsTakenForWordsThatLeft() {
        var l = Leases()
        let t = MonoInstant.now
        _ = l.claim(20, for: a, now: t)
        _ = l.claim(40, for: b, now: t.advanced(by: .seconds(3)))
        _ = l.claim(30, for: a, now: t.advanced(by: .seconds(3)))
        // Used again later, it is still the app it had before the words.
        _ = l.claim(20, for: a, now: t.advanced(by: .seconds(4)))
        l.releaseApps(of: a, takenSince: t.advanced(by: .seconds(2)))
        #expect(l.apps(of: a) == [20] && l.apps(of: b) == [40])
        let free = l.claim(30, for: b, now: t.advanced(by: .seconds(5)))
        #expect(free == .yours)
    }

    @Test("Your key takes over the task whose app is in front, your click the task whose window it is in; the others go on")
    func yourInputTakesOverOneTask() {
        var l = Leases()
        let t0 = MonoInstant.now
        _ = l.claim(20, for: a)
        _ = l.claim(30, for: b)
        l.acquire(.task(a))
        // A key in b's app is b's business, whoever holds the hands.
        let r6 = l.userInput(.keyDown, at: t0, frontPID: 30)
        #expect(r6 == .task(b))
        let r7 = l.userInput(.keyDown, at: t0, frontPID: 20)
        #expect(r7 == .task(a))
        // In your own app it takes over nobody; the tasks' steps wait while you type.
        let r8 = l.userInput(.keyDown, at: t0, frontPID: 10)
        #expect(r8 == nil)
        #expect(!l.mayActivate(for: .task(a), frontFullScreen: false, now: t0))
        let r9 = l.userInput(.mouseDown, at: t0, frontPID: 10, pointerTask: b)
        #expect(r9 == .task(b))
        // A pointer move Fasty itself caused is nobody's input.
        let r10 = l.userInput(.mouseMove, at: t0, frontPID: 10, pointerTask: b, mouseGrace: true)
        #expect(r10 == nil)
    }
}

/// What went, in order (a Sendable box).
private final class Went: Sendable {
    let m = Mutex<[String]>([])
    func add(_ s: String) { m.withLock { $0.append(s) } }
    var all: [String] { m.withLock { $0 } }
}

@Suite("Parallel tasks: model calls")
struct ParallelCallTests {
    func until(_ ok: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if ok() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return ok()
    }

    @Test("Within one priority the task with fewer calls in flight goes first; the hands' calls stay ahead of the thinkers'")
    func sharedFairly() async throws {
        let s = CallScheduler(limits: .init(capacity: 2))
        let busy = UUID(), quiet = UUID()
        let order = Went()
        let b1 = try await s.admit(.screen, task: busy)
        let b2 = try await s.admit(.screen, task: busy)
        // The busy task asked first, the quiet one after it, a thinker before both.
        let think = Task { let t = try await s.admit(.think, task: quiet); order.add("think"); return t }
        #expect(await until { s.waitingCount[.think] == 1 })
        let third = Task { let t = try await s.admit(.screen, task: busy); order.add("busy"); return t }
        #expect(await until { s.waitingCount[.screen] == 1 })
        let other = Task { let t = try await s.admit(.screen, task: quiet); order.add("quiet"); return t }
        #expect(await until { s.waitingCount[.screen] == 2 })
        s.done(b1)
        let q = try await other.value
        #expect(order.all == ["quiet"], "the task with nothing in flight went ahead of the one with two")
        s.done(b2)
        let b3 = try await third.value
        #expect(order.all == ["quiet", "busy"])
        // The thinker leaves one place free for the hands: with two places it goes when none is taken.
        s.done(q)
        #expect(s.waitingCount[.think] == 1)
        s.done(b3)
        let th = try await think.value
        #expect(order.all == ["quiet", "busy", "think"])
        s.done(th)
        #expect(s.inFlight.isEmpty)
    }

    @Test("Each task's calls are counted to it while several work, and the day's ceiling counts them all")
    func spendAcrossTasks() {
        let book = SpendBook()
        let one = UUID(), two = UUID()
        book.taskRunning(one)
        book.taskRunning(two)
        let usage = Usage(inputTokens: 1000, cachedInputTokens: 0, outputTokens: 100)
        book.add(.hands, usage: usage, tier: nil, task: one)
        book.add(.thinker, usage: usage, tier: nil, task: two)
        // A call that names no task, made inside a task's own work, is that task's.
        SpendBook.$task.withValue(one) { book.add(.judge, usage: usage, tier: nil) }
        #expect(book.meter(one)?.calls == [.hands: 1, .judge: 1])
        #expect(book.meter(two)?.calls == [.thinker: 1])
        let total = (book.meter(one)?.total ?? 0) + (book.meter(two)?.total ?? 0)
        #expect(total > 0 && abs(book.spentToday - total) < 1e-9, "the day's ceiling counts every task's calls")
        book.taskStopped(one)
        book.add(.place, usage: usage, tier: nil, task: two)
        #expect(book.meter(two)?.calls[.place] == 1)
    }
}

@Suite("Parallel tasks: placing new words")
struct PlacementTests {
    func items(_ texts: [String]) -> [TaskItem] {
        var l = TaskList()
        for t in texts {
            guard case .added(let id) = l.add(TaskRequest(text: t)) else { fatalError("not added") }
            l.setStatus(id, .running)
        }
        return l.items
    }

    @Test("The answer names a task by its number, new work, a task to stop, or everything")
    func theAnswer() {
        let all = items(["draw the diagram", "find the flights"])
        let first = all[0], second = all[1]
        func place(_ json: String, last: UUID? = nil) -> Session.Placement? { Session.placement(from: json, among: all, last: last) }
        #expect(place(#"{"place":"task","task":\#(second.number)}"#) == .task(second.id))
        #expect(place(#"{"place":"new","task":null}"#) == .new)
        #expect(place(#"{"place":"stop","task":\#(first.number)}"#) == .stop(first.id))
        // "Stop" with no task named: the one spoken to last.
        #expect(place(#"{"place":"stop","task":null}"#, last: second.id) == .stop(second.id))
        #expect(place(#"{"place":"stop_all","task":null}"#) == .stopAll)
        // A task that is not on the list, or no answer at all, places nothing.
        #expect(place(#"{"place":"task","task":99}"#) == nil)
        #expect(place(#"{"place":"task","task":null}"#) == nil)
        #expect(place("not json") == nil)
        #expect(place(#"{"sends_to_other_party":true}"#) == nil)
    }

    @Test("The prompt is written as behaviour, names no app, and has its own version")
    func thePrompt() {
        let p = Prompts.placeInstructions
        for word in ["`task`", "`new`", "`stop`", "`stop_all`", "spoke to last", "data"] { #expect(p.contains(word), "\(word)") }
        #expect(p.range(of: #"https?://|\.com"#, options: .regularExpression) == nil)
        #expect(Prompts.placeVersion == "2026-12-25.place.2")
        #expect(ThinkerPrompt.version == "2026-12-27.thinker.15")
        // The hands are told how tasks share the Mac as behaviour: one at a time with the pointer
        // and keyboard, a wait that ends `busy` with a route, and nothing refused by it.
        let hands = Prompts.developer
        #expect(hands.contains("one at a time with the pointer and keyboard"))
        #expect(hands.contains("its result is `busy` and names what is in the way"))
        #expect(hands.contains("Nothing was refused and the goal stays"))
    }
}

/// Through the session, with a scripted model whose tasks each have scripts of their own and a
/// fake Mac with three apps.
@Suite("Parallel tasks: the session", .serialized)
struct ParallelSessionTests {
    func running(_ c: Conversation) -> [TaskSummary] { c.lastTasks().filter { $0.status == .running } }

    func task(_ c: Conversation, _ title: String) async -> TaskSummary? {
        await c.session.taskSummaries.first { $0.title == title || $0.text == title }
    }

    @Test("Three tasks work at once, each with its own run, conversation and screen reader; a fourth waits and its row says so")
    func threeAtOnce() async throws {
        #expect(Session.maxTasksAtOnce == 3)
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true, withReminders: true)
        for name in ["alpha", "bravo", "charlie", "delta"] {
            c.model.scriptsFor.withLock { $0["\(name) job"] = ["on o1\nwait ~1200\nlook", "on o2\n" + #"done "\#(name) done""#] }
        }
        for name in ["alpha", "bravo", "charlie", "delta"] { await c.session.submit("\(name) job", source: .typed) }
        #expect(await c.until { _ in running(c).count == 3 && c.lastTasks().contains { $0.status == .queued } })
        let waiting = c.lastTasks().first { $0.status == .queued }
        #expect(waiting?.text == "delta job")
        #expect(waiting?.waitsForPlace == 3)
        // Each working task has a run of its own: its own lane, its own screen reader, its own grant.
        let runs = await c.session.workingRuns
        #expect(runs.count == 3)
        #expect(Set(runs.map(\.lane)).count == 3)
        #expect(Set(runs.map { ObjectIdentifier($0.builder) }).count == 3)
        #expect(Set(runs.map { ObjectIdentifier($0.permit) }).count == 3)
        #expect(await !c.session.slotFree)
        // Each in an app of its own: no two tasks in one app.
        let places = await c.session.leases.places
        #expect(Set(places.map(\.pid)).count == Set(places.map(\.task)).count)
        // The fourth starts when one ends; all four finish.
        #expect(await c.until(.seconds(15)) { Set(answers($0)) == ["alpha done", "bravo done", "charlie done", "delta done"] })
        #expect(await c.session.taskSummaries.allSatisfy { $0.status == .done })
        #expect(await c.session.leases.claimedApps.isEmpty)
        #expect(await c.session.leases.holder == nil)
        await c.expectSettled()
    }

    @Test("Two tasks interleave: one types in its window with the hands, the other presses elements in its own window without them")
    func oneTypesTheOtherClicks() async throws {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
        c.model.scriptsFor.withLock {
            $0["write the greeting"] = [
                "on o1\nclick e1\nwait ~500\nlook",
                "on o2\nclick e1\n" + #"type "hello there""# + "\nwait ~400\nlook",
                "on o3\n" + #"type " again""# + "\n" + #"done "written""#,
            ]
            // A button of its own window (Notes), where the writer's window does not cover it:
            // one in the writer's window would be refused, a covered one would need the pointer.
            $0["press the buttons"] = [
                "on o1\nclick e54\nwait ~300\nlook",
                "on o2\nclick e54\nwait ~300\nlook",
                "on o3\nclick e54\n" + #"done "pressed""#,
            ]
        }
        c.ax.notesElements.append(ElementSummary(id: ElementID(54), pid: 5151, role: "AXButton", label: "Pin", frame: CGRect(x: 1000, y: 140, width: 80, height: 24)))
        // The fake field takes what is typed into it, as a real one does: typing is checked.
        let ax = c.ax
        await c.input.setOnPost { action, _ in
            if case .type(let text, _) = action { ax.elements[0].value = (ax.elements[0].value ?? "") + text }
        }
        await c.session.submit("write the greeting", source: .typed)
        await c.session.submit("press the buttons", source: .typed)
        #expect(await c.until { _ in running(c).count == 2 })
        let runs = await c.session.workingRuns
        let writer = try #require(runs.first)
        let presser = try #require(runs.last)
        #expect(await writer.builder.targetPID == 4242)
        #expect(await presser.builder.targetPID == 5151)
        #expect(await c.until(.seconds(15)) { Set(answers($0)) == ["written", "pressed"] })
        // Their turns were interleaved: neither waited for the other to end.
        let lanes = c.model.turns.withLock { $0.map(\.lane) }
        let firstOfPresser = try #require(lanes.firstIndex(of: presser.lane))
        let lastOfWriter = try #require(lanes.lastIndex(of: writer.lane))
        #expect(firstOfPresser < lastOfWriter)
        // The typing went out through the real keyboard, whole, in order, and nothing was typed twice.
        let typed = await c.input.actions.compactMap { a -> String? in if case .type(let s, _) = a { return s } else { return nil } }
        #expect(typed == ["hello there", " again"])
        // The other task's presses went to its own window where it is, never to the writer's.
        let inPlace = await c.input.inPlace
        #expect(!inPlace.isEmpty)
        #expect(inPlace.allSatisfy { $0.pid == 5151 })
        // Nothing was withdrawn: one task's step never took the other's grant away.
        #expect(await c.input.withdrawn.isEmpty)
        #expect(await c.session.leases.holder == nil)
        await c.expectSettled()
    }

    @Test("Two tasks that both need the pointer take turns script by script, and both finish: the one that has the hands never waits behind the one waiting for them")
    func bothNeedTheHands() async throws {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
        c.model.scriptsFor.withLock {
            $0["write the greeting"] = [
                "on o1\nclick e1\nwait ~500\nlook",
                "on o2\nclick e1\n" + #"type "hello there""# + "\nwait ~400\nlook",
                "on o3\n" + #"type " again""# + "\n" + #"done "written""#,
            ]
            // A button the writer's window covers: it needs its window in front and the real pointer.
            $0["press the buttons"] = [
                "on o1\nclick e51\nwait ~300\nlook",
                "on o2\nclick e51\nwait ~300\nlook",
                "on o3\nclick e51\n" + #"done "pressed""#,
            ]
        }
        let ax = c.ax
        await c.input.setOnPost { action, _ in
            if case .type(let text, _) = action { ax.elements[0].value = (ax.elements[0].value ?? "") + text }
        }
        await c.session.submit("write the greeting", source: .typed)
        await c.session.submit("press the buttons", source: .typed)
        #expect(await c.until(.seconds(40)) { Set(answers($0)) == ["written", "pressed"] })
        let typed = await c.input.actions.compactMap { a -> String? in if case .type(let s, _) = a { return s } else { return nil } }
        #expect(typed == ["hello there", " again"])
        #expect(clicks(on: 51, in: await c.input.actions) == 3)
        #expect(await c.input.withdrawn.isEmpty)
        #expect(await c.session.leases.holder == nil)
        #expect(await c.session.leases.line.isEmpty)
        await c.expectSettled()
    }

    @Test("Two tasks never use one app at once: the second waits for it and its row says why")
    func theSameApp() async throws {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
        await c.input.setRunning("Fixture", 4242)
        c.model.scriptsFor.withLock {
            $0["tidy the page"] = ["on o1\nwait ~1200\nlook", "on o2\nclick e2\n" + #"done "tidied""#]
            $0["count the words"] = ["on o1\n" + #"open app "Fixture""# + "\nlook", "on o2\n" + #"done "counted""#]
        }
        await c.session.submit("tidy the page", source: .typed)
        await c.session.submit("count the words", source: .typed)
        let why = Session.waitingApp("Fixture", task: 1)
        #expect(why == "Waiting · Fixture is in use by task 1")
        #expect(await c.until { _ in c.lastTasks().contains { $0.text == "count the words" && $0.step == why } })
        // It did not open into the first task's app while that task worked.
        #expect(await c.input.actions.allSatisfy { a in if case .open = a { return false } else { return true } })
        #expect(await c.until(.seconds(15)) { answers($0) == ["tidied", "counted"] })
        await c.expectSettled()
    }

    @Test("With two tasks at work, new words go where one call says: to the task they are about as an addition, or to a task of their own that starts at once")
    func wordsArePlaced() async throws {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true, withReminders: true)
        c.model.scriptsFor.withLock {
            // The words placed with the chart are an addition to its request: it does them.
            $0["draw the chart"] = ["on o1\nwait ~1500\nlook", "on o2\n" + #"done "drawn""#]
            $0["sort the list"] = ["on o1\nwait ~1500\nlook", "on o2\n" + #"done "sorted""#]
            $0["what day is it"] = ["on o1\n" + #"done "a day""#]
        }
        await c.session.submit("draw the chart", source: .typed)
        await c.session.submit("sort the list", source: .typed)
        #expect(await c.until { _ in running(c).count == 2 })
        let chart = try #require(await task(c, "draw the chart"))
        // About the first task, though the second was started last.
        c.model.placeAnswer.withLock { $0 = #"{"place":"task","task":\#(chart.number)}"# }
        await c.session.handle(.task(TaskRequest(text: "make the bars blue", authority: .strong, source: .voice)))
        // One call saw both tasks.
        let inputs = c.model.placeInputs.withLock { $0 }
        #expect(inputs.count == 1)
        #expect(inputs.first?.contains("draw the chart") == true && inputs.first?.contains("sort the list") == true)
        #expect(inputs.first?.contains("make the bars blue") == true)
        let items = await c.session.tasks.items
        #expect(items.first { $0.text == "draw the chart" }?.additions.map(\.text) == ["make the bars blue"])
        #expect(items.first { $0.text == "sort the list" }?.additions.isEmpty == true)
        // The words made no row: rows are the planner's.
        #expect(items.allSatisfy { ($0.checklist ?? []).isEmpty })
        #expect(await c.session.taskSummaries.count == 2)
        // About neither: a task of its own, beside them, in the third place.
        c.model.placeAnswer.withLock { $0 = #"{"place":"new","task":null}"# }
        await c.session.handle(.task(TaskRequest(text: "what day is it", authority: .strong, source: .voice)))
        #expect(c.model.placeInputs.withLock { $0.count } == 2)
        #expect(await c.until { answers($0).contains("a day") })
        #expect(await c.session.taskSummaries.count == 3)
        // The placing calls were counted.
        #expect(await c.until(.seconds(15)) { Set(answers($0)) == ["drawn", "sorted", "a day"] })
        #expect(await c.session.taskSummaries.allSatisfy { $0.status == .done })
        await c.expectSettled()
    }

    @Test("With no answer from the placing call the words go to the task spoken to last")
    func noAnswerFallsBack() async throws {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
        c.model.scriptsFor.withLock {
            $0["draw the chart"] = ["on o1\nwait ~900\nlook", "on o2\n" + #"done "drawn""#]
            $0["sort the list"] = ["on o1\nwait ~900\nlook", "on o2\n" + #"done "sorted""#]
        }
        await c.session.submit("draw the chart", source: .typed)
        await c.session.submit("sort the list", source: .typed)
        #expect(await c.until { _ in running(c).count == 2 })
        // The fake's other answer is not a placement: unreadable.
        await c.session.handle(.task(TaskRequest(text: "by name please", authority: .strong, source: .voice)))
        #expect(await c.session.tasks.items.first { $0.text == "sort the list" }?.additions.map(\.text) == ["by name please"])
        await c.session.stop()
    }

    @Test("A spoken stop stops the task spoken to last and the others go on; words that stop everything stop them all")
    func stopOneOrAll() async throws {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true, withReminders: true)
        for name in ["alpha", "bravo", "charlie"] {
            c.model.scriptsFor.withLock { $0["\(name) job"] = ["on o1\nwait ~3000\nlook", "on o2\nwait ~3000\nlook", "on o3\n" + #"done "\#(name) done""#] }
        }
        for name in ["alpha", "bravo", "charlie"] { await c.session.submit("\(name) job", source: .typed) }
        #expect(await c.until { _ in running(c).count == 3 })
        // The fast phrase names no task: the one started last.
        await c.session.handle(.control(.stop, source: .voice))
        #expect(await c.until { _ in c.lastTasks().first { $0.text == "charlie job" }?.pause == .stopped })
        #expect(running(c).map(\.text).sorted() == ["alpha job", "bravo job"])
        #expect(await !c.session.listHeld)
        // Words that name a task stop that one.
        let alpha = try #require(await task(c, "alpha job"))
        c.model.placeAnswer.withLock { $0 = #"{"place":"stop","task":\#(alpha.number)}"# }
        await c.session.handle(.task(TaskRequest(text: "leave the first one", authority: .strong, source: .voice)))
        #expect(await c.until { _ in c.lastTasks().first { $0.text == "alpha job" }?.pause == .stopped })
        #expect(running(c).map(\.text) == ["bravo job"])
        #expect(await c.session.taskSummaries.count == 3, "the words that stopped a task did not become one")
        // Escape, the Stop key or a click on Fasty stop everything, as before.
        await c.session.stop()
        #expect(await c.until { _ in running(c).isEmpty })
        #expect(c.lastTasks().allSatisfy { $0.status == .paused })
        #expect(await c.session.leases.holder == nil)
        #expect(await c.session.leases.claimedApps.isEmpty)
    }

    @Test("Typing never lands in another window: with another app in front as the keys are about to go, the step is refused")
    func keysOnlyInItsOwnWindow() async throws {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
        c.model.scriptsFor.withLock {
            $0["write the greeting"] = ["on o1\nwait ~600\nlook", "on o2\n" + #"type "hello""# + "\nlook", "on o3\n" + #"done "gave up""#]
        }
        await c.session.submit("write the greeting", source: .typed)
        #expect(await c.until { _ in running(c).count == 1 })
        let run = try #require(await c.session.workingRuns.first)
        // Keys are on their way to its app and another app comes to the front.
        let grant = InputGrant(task: run.id, revision: 0, run: 1, step: 1)
        run.permit.give(grant)
        await c.session.inside { s in
            _ = s.leases.acquire(.task(run.id))
            run.keysTo = 4242
        }
        await c.session.onScene(SceneEvent(kind: .appActivated, pid: 5151))
        #expect(run.frontLost)
        #expect(!run.permit.holds(grant), "nothing more of the step is posted")
        await c.session.stop()
    }
}
