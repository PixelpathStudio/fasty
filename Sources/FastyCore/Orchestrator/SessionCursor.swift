import FastyPlatform
import Foundation

/// The text cursor as part of what Fasty knows. A key was reported `ok` once it was pressed, and
/// typing once the text showed somewhere; where the text would go, and went, nobody looked at.
/// Now the app is asked: the look and the results say where the cursor is, and keys that were to
/// move it and did not are not built upon.
extension Session {
    /// How long an app may take to tell of a cursor that did move.
    static let cursorTellsWithin = 0.3

    func cursor(of pid: pid_t?) async -> TextCursor? {
        guard let pid else { return nil }
        return await deps.ax.textCursor(pid: pid)
    }

    /// The keys of a step, when they are there to move a cursor and nothing else.
    static func cursorKeys(_ verb: Verb) -> [KeyChord]? {
        guard case .key(let chords) = verb, !chords.isEmpty, chords.allSatisfy(TextCursor.moves) else { return nil }
        return chords
    }

    /// Whether a step changes the text at the cursor. Return does so only in a text with lines; in
    /// a box it takes what the box holds.
    static func changesText(_ verb: Verb, at cursor: TextCursor) -> Bool {
        switch verb {
        case .type: true
        case .key(let chords):
            chords.contains { c in
                switch c.key {
                case "delete", "forwarddelete": true
                case "return": cursor.hasLines && !c.modifiers.contains(.command)
                case "v", "x": c.modifiers.contains(.command)
                default: false
                }
            }
        default: false
        }
    }

    /// Presses the keys of a step that move the cursor, each kind by itself, and asks the app after
    /// each whether the cursor moved: one that did not is remembered, whatever those after it do.
    func moveCursor(_ run: TaskRun, _ keys: [KeyChord], from before: TextCursor, look: ObservationID, pid: pid_t,
                    press: ([KeyChord]) async -> ActionOutcome) async -> ActionOutcome {
        var was = before, outcome = ActionOutcome.ok(detail: nil), rest = keys[...]
        while let key = rest.first {
            let same = rest.prefix { $0 == key }
            rest = rest.dropFirst(same.count)
            outcome = await press(Array(same))
            guard case .ok = outcome, run.interrupt == nil else { return outcome }
            let from = MonoInstant.now
            var now = await cursor(of: pid)
            while now == was, was.hasRoom(for: key), seconds(from: from, to: .now) < Self.cursorTellsWithin, run.interrupt == nil {
                try? await Task.sleep(for: .milliseconds(20))
                now = await cursor(of: pid)
            }
            guard let now else { return outcome }
            if now == was, was.hasRoom(for: key), run.cursorHeld == nil { run.cursorHeld = (look, pid, key, now) }
            was = now
        }
        return outcome
    }

    /// Why a step is not taken: it changes the text at the cursor, and a key before it that was to
    /// move the cursor did not. Told once: asked for again, the step is taken.
    func heldCursor(_ run: TaskRun, before verb: Verb, look: ObservationID, pid: pid_t) async -> String? {
        guard let held = run.cursorHeld else { return nil }
        if held.look == look, held.pid == pid, Self.cursorKeys(verb) != nil { return nil }
        run.cursorHeld = nil
        guard held.look == look, held.pid == pid, Self.changesText(verb, at: held.cursor), await cursor(of: pid) == held.cursor else { return nil }
        return "`\(held.key)` did not move the cursor. It is \(held.cursor.place). Put it in place another way, or write the step again if that is the place"
    }

    /// What a result says of the cursor: where keys that move it left it, and where typed text
    /// went. Nil when the app does not say, or typing filled an empty text.
    func cursorNote(_ run: TaskRun, _ verb: Verb, moved: Bool, pid: pid_t) async -> String? {
        if moved {
            guard let now = await cursor(of: pid) else { return nil }
            guard let held = run.cursorHeld else { return "cursor " + now.place }
            run.cursorHeld?.cursor = now
            return "`\(held.key)` did not move the cursor; it is " + now.place
        }
        if case .type(let text) = verb, let now = await cursor(of: pid), now.length > (text as NSString).length { return "cursor " + now.place }
        return nil
    }
}
