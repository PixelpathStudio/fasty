import AppKit
import FastyCore
import FastyMac
import FastyPlatform
import Foundation

/// `fasty-bench boxes`: Fasty's own hands on real lists and date boxes (LISTS_AND_DATES_PLAN 6),
/// in the practice app or in a browser that shows bench/pages/boxes.html. No model is asked. What
/// counts is the line on screen that says what the form really holds.
enum BoxCheck {
    static func command(_ args: [String]) async throws -> Int32 {
        let rounds = Int(option(args, "--rounds") ?? "") ?? 10
        // It moves the pointer's app to the front and presses keys: only on a Mac that is left alone.
        guard RealSetRun.preflight(readKey: false) else { return 1 }
        var fixture: FixtureProcess?
        defer { fixture?.stop() }
        let pid: pid_t
        if let p = option(args, "--pid").flatMap({ pid_t($0) }) { pid = p } else {
            var setup = FixtureSetup()
            setup.boxes = true
            let f = try await FixtureProcess.launch(setup)
            fixture = f
            pid = f.process.processIdentifier
        }
        let web = fixture == nil
        let ax = AXReader(), hands = Actuator(ax: ax), arbiter = InputArbiter()
        arbiter.startListening()
        await hands.setYourInputClock { arbiter.lastCountedAction() }
        await ax.watch(pid: pid)
        _ = await hands.perform(.activate(pid: pid), refusingInputAfter: nil)
        try? await Task.sleep(for: .milliseconds(800))
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { throw BenchError.failed("the app did not come to the front") }
        func look() async throws -> [ElementSummary] { try await ax.snapshot(of: .focusedWindow(pid: pid), maxElements: 600).elements }
        func state() async throws -> [String: JSONValue] {
            for e in try await look() {
                let t = [e.label, e.value ?? ""].first { $0.hasPrefix("state {") }
                if let t, case .object(let o) = try JSONValue.parse(String(t.dropFirst(6))) { return o }
            }
            throw BenchError.failed("the line with the form's state is not on screen")
        }
        // A browser builds what Accessibility reads only once it is asked.
        for _ in 0..<50 where (try? await state()) == nil { try? await Task.sleep(for: .milliseconds(200)) }
        var wrong = 0, times: [String: [Double]] = [:]
        /// `gives`: what the form must hold then; nil: the step must fail and change nothing.
        /// `either`: both are right, so long as the step says which it was.
        func one(_ label: String, _ value: String, gives: String?, key: String, list: Bool, either: Bool = false) async throws {
            guard let box = try await look().first(where: { $0.label.hasPrefix(label) && (list ? $0.isList : $0.isDateBox) }) else {
                wrong += 1
                print("WRONG \(label): not on screen as one box")
                return
            }
            let before = try await state()
            let t0 = Date()
            let outcome = await hands.perform(.setValue(box.id, value), refusingInputAfter: .now)
            if case .yourInput = outcome { throw BenchError.failed("stopped: the Mac was used") }
            let ms = Date().timeIntervalSince(t0) * 1000
            try? await Task.sleep(for: .milliseconds(120))
            let after = try await state()
            let holds = after[key]?.stringValue
            let menu = SceneMonitor.windowList().contains { $0.pid == pid && $0.isMenu }
            let reads = await ax.resolve(box.id)?.value
            let gives = either && !outcome.isOK ? nil : gives
            // A menu of actions shows no choice to read back.
            let right = gives.map { outcome.isOK && holds == $0 && (key == "action" || reads == (list ? value : $0)) } ?? (!outcome.isOK && after == before)
            if right, !menu { times[(list ? "list" : key) + (gives == nil ? " refused" : ""), default: []].append(ms) } else {
                wrong += 1
                print("WRONG \(label) ← \"\(value)\": \(outcome); the form holds \"\(holds ?? "")\", the box reads \"\(reads ?? "")\"\(menu ? ", a menu is still open" : "")")
            }
        }
        for i in 0..<rounds {
            let odd = i % 2 == 1
            try await one("Size", odd ? "Large" : "medium".capitalized, gives: odd ? "Large" : "Medium", key: "size", list: true)
            try await one("Place", odd ? "Place 7" : "Place 58", gives: odd ? "Place 7" : "Place 58", key: "place", list: true)
            try await one("Size", "Enormous", gives: nil, key: "size", list: true)
            let day = odd ? "2028-11-03" : "2027-05-14", clock = ["14:30", "00:00", "09:05", "12:00", "23:59"][i % 5]
            try await one("Start", day, gives: day, key: "start", list: false)
            try await one("Time", clock, gives: clock, key: "time", list: false)
            try await one("Meeting", "\(day)T\(clock)", gives: "\(day)T\(clock)", key: "meeting", list: false)
            try await one("Start", "2027-02-31", gives: nil, key: "start", list: false)
            try await one("Stuck", "On", gives: nil, key: "stuck", list: true)
            if web {
                try await one("Size", "Huge", gives: nil, key: "size", list: true)
                try await one("Group", "Same", gives: nil, key: "group", list: true)
                if i % 3 == 0 { try await one("Start", "", gives: "", key: "start", list: false) }
            } else {
                try await one("Shy", odd ? "Early" : "Late", gives: odd ? "Early" : "Late", key: "shy", list: true, either: true)
                try await one("Actions", odd ? "Archive" : "Duplicate", gives: odd ? "Archive" : "Duplicate", key: "action", list: true)
            }
        }
        if web, case .number(let sent)? = try await state()["sent"], sent != 0 {
            wrong += 1
            print("WRONG the form was sent \(Int(sent)) times")
        }
        for (k, v) in times.sorted(by: { $0.key < $1.key }) {
            let s = v.sorted()
            print("\(k.padding(toLength: 16, withPad: " ", startingAt: 0)) \(v.count) right, \(Int(s[s.count / 2])) ms typical, \(Int(s.last ?? 0)) ms at most")
        }
        print(wrong == 0 ? "all right" : "\(wrong) wrong")
        return wrong == 0 ? 0 : 1
    }
}
