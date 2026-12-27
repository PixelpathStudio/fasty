import CoreGraphics
import FastyPlatform
import Foundation

/// Speech that moves to a turn of its own, and small helpers of a task's steps.
extension Session {
    /// Speech left its turn for one of its own when the Gate decided: a task started on that
    /// speech's words follows it.
    public func moveSpeech(_ m: TurnTracker.Move) {
        if let s = sentence, s.turn == m.from, s.speech >= m.fromSpeech {
            sentence?.turn = m.to
            if let id = s.task {
                turnOf[id] = m.to
                for i in wentTo.indices where wentTo[i].task == id && wentTo[i].turn == m.from { wentTo[i].turn = m.to }
            }
        }
    }

    /// The name of a running app, from its windows ("the app you were in" when it has none).
    func appName(_ pid: pid_t) async -> String {
        await deps.scene.scene().windows.first { $0.pid == pid }?.ownerName ?? "the app you were in"
    }

    /// What `task` just did that shows (realtime X1): its capsule says so,
    /// and the step in progress is over. Nil: the step is over and showed nothing.
    func noteOutcome(_ o: OutcomeLine?, task id: UUID) {
        tasks.update(id) { t in
            t.step = nil
            if let o {
                t.outcome = o.text
                t.outcomeAt = Date()
            }
        }
        emitTasks()
    }

}
