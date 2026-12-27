import Foundation
import Testing
@testable import FastyCore
@testable import FastyPlatform

extension Conversation {
    /// The planner's rows for the task at work, written into its record as a reply of the
    /// planner's would write them (SECOND_RUN_PLAN 3.C: the hands write none). `title` names the
    /// task when several work at once. Returns the rows' numbers.
    @discardableResult
    func plan(_ rows: [String], task title: String? = nil) async -> [Int] {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            let numbers: [Int]? = await session.inside { s in
                guard let t = s.tasks.unfinished.first(where: { $0.status == .running && (title == nil || $0.text == title) }) else { return nil }
                s.tasks.editRows(t.id) { t, next in for r in rows { _ = t.thinkerWrite(.init(text: r), next: &next) } }
                s.emitTasks()
                return s.tasks[t.id]?.liveRows.map(\.number)
            }
            if let numbers { return numbers }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("no task was at work to plan")
        return []
    }
}

extension Session {
    /// A reply of the planner's to a job of `kind`, taken into the task's record as the session
    /// takes one the moment it is read. What the hands are told of it comes with `deliverPlan`.
    func take(_ run: TaskRun, _ kind: ThinkerJobKind, rows: [TaskItem.ThinkerRow] = [], say: String = "", look: (String, Int)? = nil,
              sections: [Int] = [], verdict: ThinkerReply.Verdict = .none, question: String = "", words: String? = nil) {
        guard let th = run.thinker else { return }
        var reply = ThinkerReply()
        reply.rows = rows
        reply.say = say
        reply.verdict = verdict
        reply.question = question
        thinkerApply(run, th, ThinkerJob(kind: kind, ask: "harness: job \(kind.rawValue)", look: look.map { (id: $0.0, batch: $0.1) }, sections: sections), reply,
                     words: words ?? tasks[run.id].map(Self.ownerWords) ?? "")
    }
}
