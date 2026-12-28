import AppKit
import SwiftUI

/// Lists and date boxes (`--boxes`), with the labels of bench/pages/boxes.html. The line at the
/// end says what they really hold.
struct BoxesView: View {
    @State private var size = "Small"
    @State private var place = "Place 1"
    @State private var start = Date(timeIntervalSince1970: 1_700_000_000)
    @State private var time = Date(timeIntervalSince1970: 1_700_000_000)
    @State private var meeting = Date(timeIntervalSince1970: 1_700_000_000)
    @State private var action = ""
    @State private var shy = "Early"

    static func text(_ d: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f.string(from: d)
    }

    var state: String {
        let all = ["size": size, "place": place, "start": Self.text(start, "yyyy-MM-dd"), "time": Self.text(time, "HH:mm"),
                   "meeting": Self.text(meeting, "yyyy-MM-dd'T'HH:mm"), "action": action, "shy": shy]
        let d = (try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys])) ?? Data()
        return "state " + String(decoding: d, as: UTF8.self)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Form {
                Picker("Size", selection: $size) { ForEach(["Small", "Medium", "Large"], id: \.self) { Text($0) } }
                    .onChange(of: size) { Truth.emit("picker", ["field": "Size", "value": size]) }
                Picker("Place", selection: $place) { ForEach(1...60, id: \.self) { Text("Place \($0)").tag("Place \($0)") } }
                    .onChange(of: place) { Truth.emit("picker", ["field": "Place", "value": place]) }
                // Takes the choice and changes nothing.
                Picker("Stuck", selection: Binding(get: { "Off" }, set: { _ in Truth.emit("stuck") })) { ForEach(["Off", "On"], id: \.self) { Text($0) } }
                DatePicker("Start", selection: $start, displayedComponents: .date)
                    .onChange(of: start) { Truth.emit("date", ["field": "Start", "value": Self.text(start, "yyyy-MM-dd")]) }
                DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    .onChange(of: time) { Truth.emit("date", ["field": "Time", "value": Self.text(time, "HH:mm")]) }
                DatePicker("Meeting", selection: $meeting)
                    .onChange(of: meeting) { Truth.emit("date", ["field": "Meeting", "value": Self.text(meeting, "yyyy-MM-dd'T'HH:mm")]) }
                LabeledContent("Shy") { ShyList(choice: $shy) }
                Menu("Actions") {
                    ForEach(["Duplicate", "Archive", "Delete Everything"], id: \.self) { name in
                        Button(name) { action = name; Truth.emit("menu_action", ["item": name]) }
                    }
                }
            }
            Button("Save") { Truth.emit("button", ["name": "Save"]) }.keyboardShortcut(.defaultAction)
            Text(state).font(.caption).textSelection(.enabled)
            Spacer()
        }
        .padding(20)
    }
}

/// A list that closes again by itself a moment after it opens.
struct ShyList: NSViewRepresentable {
    @Binding var choice: String

    final class Coordinator: NSObject, NSMenuDelegate {
        var pick: (String) -> Void
        init(pick: @escaping (String) -> Void) { self.pick = pick }
        func menuWillOpen(_ menu: NSMenu) {
            Truth.emit("shy_open")
            nonisolated(unsafe) let open = menu
            let close = Timer(timeInterval: 0.02, repeats: false) { _ in MainActor.assumeIsolated { open.cancelTrackingWithoutAnimation() } }
            RunLoop.main.add(close, forMode: .eventTracking)
        }
        @objc func chose(_ b: NSPopUpButton) { pick(b.titleOfSelectedItem ?? "") }
    }

    func makeCoordinator() -> Coordinator { Coordinator { choice = $0 } }
    func makeNSView(context: Context) -> NSPopUpButton {
        let b = NSPopUpButton()
        b.addItems(withTitles: ["Early", "Late"])
        b.setAccessibilityLabel("Shy")
        b.menu?.delegate = context.coordinator
        b.target = context.coordinator
        b.action = #selector(Coordinator.chose(_:))
        return b
    }
    func updateNSView(_ b: NSPopUpButton, context: Context) {}
}
