import FastyPlatform
import Foundation

/// What happened on screen, in a few words (realtime plan X1): the island's chips and the
/// capsule's line say what Fasty did ("Opened youtube.com", "Safari ready"), never only what you
/// said. Written by the harness from what it did, not by the model, so it is always true.
public enum OutcomeLine: Sendable, Equatable {
    /// An app, site or file came up: "Opened youtube.com".
    case opened(String)
    /// Opened behind your window while you spoke; it comes forward when you stop: "Safari ready".
    case ready(String)
    /// A repair replaced an early open ("Safari, no, Chrome"): "Switched to Chrome".
    case switched(to: String)
    /// An early open nobody wanted, left because you had moved on: "Safari left open".
    case leftOpen(String)
    /// An early open nobody wanted, undone by bringing back the app you were in: "Went back to
    /// Notes". What it opened stays open behind (an app, or a page's tab), so this names only
    /// what came back.
    case wentBack(to: String)
    /// A step that changed something: "Clicked Send", "Typed in Notes", "Pressed ⌘N".
    case did(String)
    /// A learned shortcut replayed the request with no model call (W5, `Session.replayShortcut`).
    case learnedShortcut

    /// The words shown.
    public var text: String {
        switch self {
        case .opened(let what): "Opened \(what)"
        case .ready(let what): "\(what) ready"
        case .switched(let to): "Switched to \(to)"
        case .leftOpen(let what): "\(what) left open"
        case .wentBack(let to): "Went back to \(to)"
        case .did(let what): what
        case .learnedShortcut: "Learned shortcut"
        }
    }

    /// What the island's chip says this is, for its mark.
    public enum Tone: Sendable, Equatable {
        /// Done as asked.
        case done
        /// Ready behind your window.
        case ready
        /// Something was changed or undone for you.
        case changed
        /// Left as it was; worth a look.
        case attention
        /// Fasty went faster because it learned.
        case learned
    }

    public var tone: Tone {
        switch self {
        case .opened, .did: .done
        case .ready: .ready
        case .switched, .wentBack: .changed
        case .leftOpen: .attention
        case .learnedShortcut: .learned
        }
    }

    /// "safari" → "Safari", "youtube.com" stays.
    public static func display(_ label: String) -> String {
        label.contains(".") ? label : label.prefix(1).uppercased() + label.dropFirst()
    }

    /// The outcome of a step that changed something, from its verb, the label of the element it
    /// acted on (when known) and the app it acted in. Nil for steps that show nothing.
    public static func after(_ verb: Verb, label: String?, app: String?) -> OutcomeLine? {
        let name = label.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : short($0) }
        let inApp = app.flatMap { $0.isEmpty ? nil : " in \($0)" } ?? ""
        switch verb {
        case .click, .doubleClick, .rightClick:
            return .did(name.map { "Clicked \($0)" } ?? "Clicked" + inApp)
        case .type:
            return .did("Typed" + inApp)
        case .set:
            return .did(name.map { "Filled \($0)" } ?? "Filled a field" + inApp)
        case .key(let chords):
            return .did("Pressed " + chords.map(symbols).joined(separator: " "))
        case .scroll(_, let d, _):
            return .did("Scrolled \(d.rawValue)" + inApp)
        case .drag:
            return .did("Dragged" + inApp)
        case .path, .hold:
            return .did("Drew" + inApp)
        case .clicks:
            return .did("Clicked" + inApp)
        case .menu(let path):
            return path.isEmpty ? nil : .did("Chose " + path.map(short).joined(separator: " › "))
        case .window(let act, _):
            switch act {
            case .fullScreen: return .did("Went full screen" + inApp)
            case .exitFullScreen: return .did("Left full screen" + inApp)
            case .minimise: return .did("Minimised the window" + inApp)
            case .restore: return .did("Brought the window back" + inApp)
            case .zoom: return .did("Zoomed the window" + inApp)
            case .move: return .did("Moved the window" + inApp)
            }
        case .open(let kind, let what):
            switch kind {
            case .app: return .opened(display(what))
            case .url: return .opened(host(what))
            case .file: return .opened(short((what as NSString).lastPathComponent))
            }
        case .closeTabs: return .did("Closed the tabs it opened")
        default:
            return nil
        }
    }

    /// "click · Send" (the verb and the element's label, as `willAct` gives them) → "Clicking Send".
    public static func stepPhrase(_ step: String) -> String {
        let parts = step.components(separatedBy: " · ")
        let verb = parts.first ?? step
        let target = parts.count > 1 ? " " + parts.dropFirst().joined(separator: " · ") : ""
        let words: [String: String] = [
            "click": "Clicking", "dclick": "Double-clicking", "rclick": "Right-clicking", "type": "Typing",
            "key": "Pressing a key", "scroll": "Scrolling", "reveal": "Scrolling to", "drag": "Dragging",
            "set": "Setting", "menu": "Choosing", "window": "Arranging the window:", "open": "Opening", "read": "Reading", "wait": "Waiting for",
            "look": "Looking at the screen", "circle": "Circling", "arrow": "Pointing at", "label": "Labelling",
        ]
        guard let w = words[verb] else { return step }
        if verb == "type" || verb == "key" || verb == "look" { return w }
        return w + target
    }

    /// "https://www.youtube.com/results?q=x" → "youtube.com".
    static func host(_ url: String) -> String {
        let withScheme = url.contains("://") ? url : "https://" + url
        guard let h = URL(string: withScheme)?.host, !h.isEmpty else { return short(url) }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    /// Element labels can be long; a chip has room for a few words.
    static func short(_ s: String) -> String {
        s.count > 32 ? String(s.prefix(31)) + "…" : s
    }

    /// "cmd+shift+n" → "⌘⇧N".
    static func symbols(_ c: KeyChord) -> String {
        let order: [(Modifier, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"), (.function, "fn ")]
        let mods = order.filter { c.modifiers.contains($0.0) }.map(\.1).joined()
        let named: [String: String] = ["return": "Return", "enter": "Return", "tab": "Tab", "esc": "Esc", "escape": "Esc", "space": "Space",
                                       "delete": "Delete", "backspace": "Delete", "left": "←", "right": "→", "up": "↑", "down": "↓"]
        let key = named[c.key] ?? (c.key.count == 1 ? c.key.uppercased() : c.key.capitalized)
        return mods + key
    }
}
