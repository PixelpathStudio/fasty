import CoreGraphics
import FastyPlatform
import Foundation

/// Saving and restoring the task list.
extension Session {
    func emitTasks() {
        noteShown()
        emit(.tasks(taskSummaries))
    }

    func persist() {
        // Words not yet known to be for Fasty are never saved.
        guard let url = deps.taskListURL, !unseen else { return }
        tasks.prune()
        tasks.save(to: url, key: deps.taskListKey)
    }

    /// Unfinished tasks from the last run (plan 4.5): shown with Continue and Clear; never resumed on their own.
    func restore() {
        guard let url = deps.taskListURL, let list = TaskList.load(from: url, key: deps.taskListKey) else { return }
        tasks = list
        // The conversation record starts from what the saved tasks asked and came to.
        seedDialogue()
        // Requests for later go on waiting across a relaunch; any that came due while Fasty was
        // closed are handled at once (a reminder is still said; a task that is long overdue isn't run).
        if !tasks.later.isEmpty { scheduleLater() }
        let open = tasks.unfinished
        guard let first = open.first else { return }
        let q = OpenQuestion(text: open.count == 1 ? "1 task was unfinished: \(ObservationRenderer.truncate(first.text, 60)). Continue it?"
                                                   : "\(open.count) tasks were unfinished. Continue them?",
                             options: ["Continue", "Clear"], kind: .held)
        for t in open where t.status == .waiting { tasks.update(t.id) { $0.question?.parked = true } }
        // Every unfinished task comes back waiting (final plan 5.5): nothing runs by itself.
        // What had started says so on its row; an outward step with no saved outcome is checked
        // on screen before anything repeats it (the header names it).
        for t in open where t.status == .queued && t.startedAt != nil {
            setStatus(t.id, .paused, reason: "Fasty restarted; it may be partly done")
            tasks.update(t.id) { $0.pause = .interrupted; $0.pausedAt = Date() }
        }
        setStatus(first.id, .waiting)
        tasks.update(first.id) { $0.question = q }
        tasks.held = true
        emit(.question(q.text, options: q.options))
        emitTasks()
    }
}
