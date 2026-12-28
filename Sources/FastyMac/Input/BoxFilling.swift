import AppKit
import ApplicationServices
import FastyPlatform
import Foundation

/// Lists and date boxes (LISTS_AND_DATES_PLAN B and C): a value is put in, read back, and only
/// what the box then holds is reported. An app's own "done" is never believed.
extension Actuator {
    static let listRoles: Set<String> = ["AXPopUpButton", "AXMenuButton"]

    private func held() -> Bool { Self.postGuard?.stillIdle() == false }

    /// Waits until `done`, looking every 20 ms.
    private func wait(_ ms: Int, until done: () -> Bool) async -> Bool {
        let end = MonoInstant.now.advanced(by: .milliseconds(ms))
        while !done() {
            guard MonoInstant.now < end, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// Whether it still holds a moment later: a page can show a value and put the old one back.
    private func stays(_ held: () -> Bool) async -> Bool {
        try? await Task.sleep(for: .milliseconds(80))
        return held()
    }

    // MARK: Lists

    /// Where an app's open menu is drawn: the one sign of an open list every app gives.
    static func openMenuFrame(of pid: pid_t) -> CGRect? {
        SceneMonitor.windowList().first { $0.pid == pid && $0.isMenu }?.bounds
    }

    /// The menu drawn at a place, by asking the app what is there: where the menu hangs in the
    /// app's tree differs from app to app.
    private static func menu(at frame: CGRect, pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        // A separator or the edge gives nothing: a few heights are asked.
        for share in [0.5, 0.25, 0.75, 0.1, 0.9] {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(frame.midX), Float(frame.minY + frame.height * share), &hit) == .success, var e = hit else { continue }
            for _ in 0..<4 {
                if AXReader.string(AXReader.attr(e, kAXRoleAttribute)) == "AXMenu" { return e }
                guard let up = AXReader.attr(e, kAXParentAttribute), CFGetTypeID(up) == AXUIElementGetTypeID() else { break }
                e = up as! AXUIElement
            }
        }
        return nil
    }

    /// Closes an open menu without choosing. The Escape key is sent only while the menu is open
    /// and its app is in front, so it can reach nothing else.
    private func closeMenu(of pid: pid_t) async -> Bool {
        guard let frame = Self.openMenuFrame(of: pid) else { return true }
        if let m = Self.menu(at: frame, pid: pid) { AXUIElementPerformAction(m, kAXCancelAction as CFString) }
        if await wait(300, until: { Self.openMenuFrame(of: pid) == nil }) { return true }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        _ = await keys([KeyChord(modifiers: [], key: "esc")])
        return await wait(300, until: { Self.openMenuFrame(of: pid) == nil })
    }

    private static func itemName(_ e: AXUIElement) -> String {
        for a in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
            if let s = AXReader.string(AXReader.attr(e, a)), !s.isEmpty { return s }
        }
        return ""
    }

    static func listName(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// Picks the item of this name: opens the list, presses the item and reads the list's value
    /// back. No key is pressed, so nothing can reach the form behind it.
    func pick(_ name: String, in list: AXUIElement, pid: pid_t) async -> ActionOutcome {
        let want = Self.listName(name)
        guard !want.isEmpty else { return .failed("name the item to pick: a list cannot be emptied. Its items show when it is opened with a click") }
        func value() -> String? { AXReader.string(AXReader.attr(list, kAXValueAttribute)) }
        if let v = value(), Self.listName(v) == want { return .ok(detail: "ax:pick already") }
        guard (AXReader.attr(list, kAXEnabledAttribute) as? Bool) != false else { return .failed("the list is switched off just now; nothing was picked") }
        guard await closeMenu(of: pid) else { return .failed("another menu of the app is open and does not close; close it first") }
        if held() { return .failed("held back") }
        AXUIElementPerformAction(list, kAXPressAction as CFString)
        guard await wait(1200, until: { Self.openMenuFrame(of: pid) != nil }) else {
            return .failed("pressing it opened no menu of the system's. If a list shows on the page, click the item there")
        }
        // Its items can come a moment after its window.
        var items: [AXUIElement] = []
        _ = await wait(800) {
            guard let f = Self.openMenuFrame(of: pid), let m = Self.menu(at: f, pid: pid) else { return false }
            items = ((AXReader.attr(m, kAXChildrenAttribute) as? [AXUIElement]) ?? []).filter { AXReader.string(AXReader.attr($0, kAXRoleAttribute)) == "AXMenuItem" }
            return !items.isEmpty
        }
        guard !items.isEmpty else {
            let closed = await closeMenu(of: pid)
            return .failed("the list opened and its items could not be read; nothing was picked" + (closed ? "" : ", and it is still open"))
        }
        func fail(_ why: String) async -> ActionOutcome {
            let closed = await closeMenu(of: pid)
            return .failed(why + (closed ? "" : ". The list is still open"))
        }
        let named = items.map { (item: $0, name: Self.itemName($0)) }.filter { !$0.name.isEmpty }
        func on(_ e: AXUIElement) -> Bool { (AXReader.attr(e, kAXEnabledAttribute) as? Bool) != false }
        let same = named.filter { Self.listName($0.name) == want }
        let usable = same.filter { on($0.item) }
        guard let hit = usable.first else {
            if !same.isEmpty { return await fail("\"\(name)\" is in the list but is switched off; nothing was picked") }
            let all = named.filter { on($0.item) }.map(\.name)
            return await fail("the list has no item \"\(name)\"; it has: " + all.prefix(60).joined(separator: ", ") + (all.count > 60 ? ", and \(all.count - 60) more" : ""))
        }
        guard usable.count == 1 else { return await fail("the list has \(usable.count) items named \"\(name)\"; nothing was picked. Open it with a click and choose the right one") }
        // You took over, or the step was stopped, while the list opened: the item is not pressed.
        if held() { return .failed("held back") }
        let before = value()
        AXUIElementPerformAction(hit.item, kAXPressAction as CFString)
        func chosen() -> Bool { value().map { Self.listName($0) == want } ?? false }
        if await wait(1200, until: chosen), await stays(chosen) {
            _ = await closeMenu(of: pid)
            return .ok(detail: "ax:pick")
        }
        guard await closeMenu(of: pid) else { return .failed("\"\(name)\" was pressed and the list is still open; look before going on") }
        // A page can go on to another at the choice, and a menu of actions shows no choice.
        if AXReader.string(AXReader.attr(list, kAXRoleAttribute)) == nil { return .ok(detail: "ax:pick gone") }
        if (before ?? "").isEmpty, (value() ?? "").isEmpty { return .ok(detail: "ax:pick unread") }
        return .failed("\"\(name)\" was pressed and the list reads \"\(value() ?? "")\"")
    }

    // MARK: Date boxes

    func fillDate(_ e: AXUIElement, role: String, _ text: String) async -> ActionOutcome {
        guard let box = AXDateBox(e, role: role) else {
            return .failed("this box cannot be filled in one step; click its parts, or the button beside it")
        }
        let want: DateBox.Value
        do { want = try DateBox.parse(text, for: box.holds) } catch { return .failed(error.why) }
        let holds = box.holds
        let wanted = want.written(holds)
        func now() -> AXDateBox? { AXDateBox(e, role: role) }
        func landed() -> Bool { now().map { $0.value.written(holds) == wanted && !$0.refused } ?? false }
        if landed() { return .ok(detail: "ax:date already") }
        switch box.kind {
        case .whole:
            guard !want.isEmpty else { return .failed("this box always holds a value and cannot be emptied") }
            guard let v = AXReader.attr(e, kAXValueAttribute), CFGetTypeID(v) == CFDateGetTypeID(),
                  let date = AXDateBox.date(want, over: (v as! CFDate) as Date) else { return .failed("the box did not say what it holds") }
            AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, date as CFDate)
        case .parts(let fields, let parts):
            let generation = currentGeneration()
            for (field, part) in zip(fields, parts) {
                guard await focusPart(field) else {
                    return .failed("the \(part) of the box did not take the keyboard" + Self.reads(now(), holds))
                }
                guard currentGeneration() == generation, !held() else { return .failed("stopped partway" + Self.reads(now(), holds)) }
                guard let n = DateBox.number(part, of: want, twelveHours: box.twelveHours) else {
                    _ = await keys([KeyChord(modifiers: [], key: "delete")])
                    continue
                }
                if part == .half {
                    // The word for it is the page's own language: the arrow goes to the other one.
                    for _ in 0..<3 where now().flatMap(Self.half) != n {
                        _ = await keys([KeyChord(modifiers: [], key: "up")])
                        try? await Task.sleep(for: .milliseconds(40))
                    }
                    continue
                }
                let digits = String(n)
                for d in String(repeating: "0", count: max(0, (part == .year ? 4 : 2) - digits.count)) + digits {
                    guard currentGeneration() == generation, !held() else { return .failed("stopped partway" + Self.reads(now(), holds)) }
                    await digit(d)
                }
            }
        }
        if await wait(600, until: landed), await stays(landed) { return .ok(detail: "ax:date") }
        return .failed("the box did not take \(wanted.isEmpty ? "being emptied" : wanted)" + Self.reads(now(), holds))
    }

    private static func half(_ b: AXDateBox) -> Int? {
        guard case .parts(let fields, let parts) = b.kind, let i = parts.firstIndex(of: .half),
              let n = (AXReader.attr(fields[i], kAXValueAttribute) as? NSNumber)?.intValue else { return nil }
        // Counted from nought or from one: the least it takes says which.
        return (AXReader.attr(fields[i], kAXMinValueAttribute) as? NSNumber)?.doubleValue == 1 ? n - 1 : n
    }

    private static func reads(_ b: AXDateBox?, _ holds: DateBox.Holds) -> String {
        guard let b else { return "; look at it again" }
        let v = b.value.written(holds)
        return "; it now shows " + (v.isEmpty ? "nothing" : v) + (b.refused ? ", which it does not accept" : "")
    }

    /// Puts the keyboard in one part. Nothing is typed until the app says it is there.
    private func focusPart(_ e: AXUIElement) async -> Bool {
        AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if await wait(300, until: { Self.hasFocus(e) }) { return true }
        let p = AXReader.frame(of: e).mid
        guard p != .zero else { return false }
        await syntheticClick(at: p, button: .left, count: 1)
        return await wait(300, until: { Self.hasFocus(e) })
    }

    /// The digits' own keys, for a layout that has them only with Shift.
    private static let keypad: [Character: CGKeyCode] = ["0": 82, "1": 83, "2": 84, "3": 85, "4": 86, "5": 87, "6": 88, "7": 89, "8": 91, "9": 92]

    /// One digit as one key press, the same on every keyboard layout: the key says where it is,
    /// the character what it means. A text of several characters in one event is lost by these boxes.
    private func digit(_ d: Character) async {
        let code = KeyboardLayout.characterMap()[String(d)] ?? Self.keypad[d] ?? 0
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            let units = Array(String(d).utf16)
            e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            post(e)
            try? await Task.sleep(for: down ? .milliseconds(8) : gap)
        }
    }
}
