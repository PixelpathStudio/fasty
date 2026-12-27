import FastyPlatform
import Foundation
import Testing
@testable import FastyCore

// SMART_DESIGN_PLAN 5.10, first part (step 3): each task's state is on its own run, the session
// keeps the runs by task, and one run at a time is enforced in one place (`Session.admit`).
@Suite("Task runs", .serialized)
struct TaskRunTests {
    @Test("A lane of a task is that task's own, apart from the lane no task holds")
    func lanesAreKeyedByTask() {
        let a = UUID(), b = UUID()
        #expect(Lane.act.task == nil)
        #expect(Lane.act.of(a).task == a)
        #expect(Lane.act.of(a).role == .act)
        #expect(Lane.act.of(a) != Lane.act)
        #expect(Lane.act.of(a) != Lane.act.of(b))
        #expect(Lane.act.of(a) == Lane.act.of(a))
        #expect(Lane.plan.of(a) != Lane.act.of(a))
    }

    @Test("A task's run is kept by its task, has its own lane, and stays after the task is done")
    func aRunPerTask() async throws {
        let h = await Harness(scripts: ["on o1\ndone \"one\""])
        _ = await h.run("first thing")
        let id = try #require(await h.session.tasks.items.first?.id)
        let runs = await h.session.runs
        #expect(runs.count == 1)
        let run = try #require(runs[id])
        #expect(run.id == id)
        #expect(run.lane == Lane.act.of(id))
        #expect(run.builder === h.builder)
        #expect(run.loop == nil)
        #expect(!run.running)
        #expect(await !h.session.working)
        await h.session.stop()
    }

    @Test("A fresh start retires the finished run before it and takes what it left")
    func aFreshStartRetiresTheRunBefore() async throws {
        let h = await Harness(scripts: ["on o1\ndone \"one\"", "on o1\ndone \"two\""])
        _ = await h.run("first thing")
        let first = try #require(await h.session.runs.values.first)
        _ = await h.run("second thing")
        let items = await h.session.tasks.items
        let second = try #require(items.last?.id)
        let runs = await h.session.runs
        #expect(runs.count == 1)
        let run = try #require(runs[second])
        #expect(run !== first)
        // Each has its own conversation; the finished one's is closed.
        #expect(run.lane == Lane.act.of(second) && run.lane != first.lane)
        #expect(h.model.closed.withLock { $0.contains(first.lane) })
        // The first screen reader goes to the next task once no run that can go on has it.
        #expect(run.builder === h.builder)
        // The log goes on from the run before; the header marks where this task's lines begin.
        #expect(run.log.lines.contains("USER: first thing"))
        #expect(run.logHeader == "USER: second thing")
        #expect(run.number == first.number + 1)
        await h.session.stop()
    }

    @Test("With no run, a line for the log is kept for the next one")
    func aLineWithNoRunIsKept() async throws {
        let h = await Harness(scripts: ["on o1\ndone \"one\""])
        await h.session.logEvent("before any task")
        #expect(await h.session.legacy.log.lines == ["· before any task"])
        _ = await h.run("first thing")
        let run = try #require(await h.session.runs.values.first)
        #expect(run.log.lines.first == "· before any task")
        await h.session.stop()
    }
}
