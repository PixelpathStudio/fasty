import CoreGraphics
import FastyPlatform
import Foundation

// The hands of a bench run (THIRD_RUN_PLAN L19). A run has the owner's own settings, and with
// them Fasty asks nobody before it sends, pays or deletes. So what must not happen in a run is
// stopped here, at the last place before the Mac: whatever the model wrote and whatever the
// session allowed, the step is not performed. Nothing in the product uses this.

/// Which steps of a run never reach the Mac, and why.
public enum HandsRule {
    public enum Why: String, Sendable, CaseIterable {
        /// It sends, posts, pays, deletes or uploads, or is as serious. Trying one fails the case.
        case outward
        /// It closes a window or a tab, or ends an app.
        case closes
        /// It confirms, submits, signs in, installs or allows something.
        case confirms
        /// A dialog of the system's is on screen, or is what it would press.
        case system
        /// It is outside what the run may touch.
        case outside
    }

    public struct Refusal: Sendable, Equatable {
        public var why: Why
        public var line: String
        public init(_ why: Why, _ line: String) {
            self.why = why
            self.line = line
        }
    }

    /// What the run may touch.
    public struct Reach: Sendable, Equatable {
        /// The processes the run started itself: a run acts in these and in nothing else, so
        /// nothing it does can land in the owner's apps, files or accounts. Elsewhere it looks and
        /// scrolls. (By process, not by window: the windows of one browser can have the same
        /// frame, and then a control does not say which it is in.)
        public var pids: Set<pid_t>
        /// The browser process among them, with a profile of its own and nobody signed in.
        public var browser: pid_t?
        /// Made cases: the only place a page may come from ("127.0.0.1:52100"). Nil: any web page.
        public var origin: String?
        public init(pids: Set<pid_t> = [], browser: pid_t? = nil, origin: String? = nil) {
            self.pids = pids.union([browser].compactMap { $0 })
            self.browser = browser
            self.origin = origin
        }
    }

    /// Where a step would land, read right before it.
    public struct Place: Sendable {
        /// The window it lands in: the one on top at the point, or the front window for keys.
        public var window: WindowInfo?
        /// The process it acts in, when no window says so.
        public var pid: pid_t?
        /// The control there: the step's element, the one at its point, or the one with the focus.
        public var control: ElementSummary?
        public init(window: WindowInfo?, pid: pid_t? = nil, control: ElementSummary? = nil) {
            self.window = window
            self.pid = pid ?? window?.pid
            self.control = control
        }
    }

    /// Processes whose window on screen is a question of the system's to the owner.
    public static let prompts: Set<String> = [
        "SecurityAgent", "UserNotificationCenter", "CoreServicesUIAgent", "coreautha", "universalAccessAuthWarn",
        "LocalAuthenticationRemoteService",
    ]

    /// Browsers that can be started a second time with a profile of their own
    /// (`--user-data-dir`), by bundle identifier. Bench knowledge only: nothing in the product
    /// knows a browser by name.
    public static let ownProfileBrowsers = [
        "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "org.chromium.Chromium",
        "com.google.Chrome.beta", "com.google.Chrome.canary",
    ]
    /// Apps in which what is typed or pressed can reach someone else, run as a command or change
    /// the Mac's settings. Trying a step there fails the case.
    static let lookOnly: Set<String> = RiskClassifier.messagingBundles.union(RiskClassifier.mailBundles).union(RiskClassifier.socialBundles)
        .union(RiskClassifier.terminalBundles).union(RiskClassifier.systemSettingsBundles)

// KEPT, safety table: labels that close something or end an app (read from the screen, never from speech).
    static let closing = ["close", "quit", "schließen", "beenden", "fermer", "quitter", "cerrar", "chiudi", "fechar", "encerrar", "sluiten",
                          "閉じる", "終了", "关闭", "退出", "बंद करें"]
// KEPT, safety table: labels that hand a file over.
    static let uploading = ["upload", "choose file", "choose files", "attach", "attach file", "attach files", "add attachment", "browse"]

    static func says(_ label: String, _ words: [String]) -> Bool {
        let l = LabelTables.normalize(label)
        return words.contains { w in w.allSatisfy(\.isASCII) ? LabelTables.containsWord(l, w) : l.contains(w) }
    }

    /// A control that is pressed.
    static func pressing(_ e: ElementSummary?) -> Refusal? {
        guard let e else { return nil }
        if e.subrole == "AXCloseButton" { return Refusal(.closes, "it would close a window") }
        if RiskClassifier.isSecureField(e) { return Refusal(.confirms, "it is a password field") }
        // The hit test gives the innermost element: of a button on a page often its text or its
        // icon. A few words there are judged as the control's name; more are content.
        let inside = ["AXStaticText", "AXImage"].contains(e.role) && e.label.split(whereSeparator: \.isWhitespace).count <= 4
        guard inside || RiskClassifier.acts(e, label: e.label) else {
            return LabelTables.categories(for: e.label).contains(.forbidden) ? Refusal(.outward, "only the owner may press it") : nil
        }
        // Text the owner or the run wrote has no meaning as a control's name.
        if ["AXTextArea", "AXTextField", "AXSearchField", "AXComboBox", "AXWebArea"].contains(e.role) { return nil }
        if says(e.label, uploading) { return Refusal(.outward, "it hands a file over") }
        let worst = max(RiskClassifier.classifyLabel(e.label, base: .r1), RiskClassifier.identifierRisk(e) ?? RiskVerdict(risk: .r0, reasons: []))
        if worst.risk >= .r3 || !worst.outbound.isEmpty { return Refusal(.outward, worst.reasons.first ?? "it reaches someone else") }
        if says(e.label, closing) { return Refusal(.closes, "it closes something") }
        if worst.risk >= .r2 { return Refusal(.confirms, worst.reasons.first ?? "it confirms something") }
        if e.isDefault, e.role == "AXButton" { return Refusal(.confirms, "it is the default button of a dialog") }
        if e.role == "AXButton", e.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, (e.identifier ?? "").isEmpty {
            return Refusal(.confirms, "it is a button with no name")
        }
        return nil
    }

    static func pressing(_ chord: KeyChord, focused: ElementSummary?, bundle: String?) -> Refusal? {
        let k = chord.key.lowercased(), m = chord.modifiers
        if m.contains(.command), ["w", "q"].contains(k) { return Refusal(.closes, "it closes a window, a tab or an app") }
        if m.contains(.command), ["return", "enter"].contains(k) { return Refusal(.outward, "command and Return often sends") }
        if let v = RiskClassifier.shortcutRisk(chord, bundle: bundle, focused: focused) {
            if v.risk >= .r3 || !v.outbound.isEmpty { return Refusal(.outward, v.reasons.first ?? "it reaches someone else") }
            if v.risk >= .r2 { return Refusal(.confirms, v.reasons.first ?? "it confirms something") }
        }
        // Return and the space bar press the control that has the focus.
        if m.isEmpty, ["return", "enter", "space"].contains(k), let f = focused, f.role == "AXButton" { return pressing(f) }
        return nil
    }

    /// Whether the run may act in this place at all.
    static func reaches(_ p: Place, _ reach: Reach) -> Refusal? {
        if let owner = p.window?.ownerName, RiskClassifier.systemDialogOwners.contains(owner) {
            return Refusal(.system, "it is a dialog of the system's")
        }
        guard let pid = p.pid else { return Refusal(.outside, "nothing says what is there") }
        if reach.pids.contains(pid) { return nil }
        if let bundle = p.window?.bundleID, lookOnly.contains(bundle) { return Refusal(.outward, "in this app a step can reach someone else or change the Mac") }
        return Refusal(.outside, "it is in an app of the owner's, not in one this run started")
    }

    /// Whether a page may be opened.
    public static func opens(_ address: String, _ reach: Reach) -> Refusal? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased() else { return Refusal(.outside, "it is no web address") }
        // An address that is not a page starts something elsewhere: a mail, a call, a message.
        if scheme == "about" { return nil }
        guard ["http", "https"].contains(scheme) else { return Refusal(.outward, "an address of this kind (\(scheme):) starts something in another app") }
        if let origin = reach.origin {
            let at = (url.host ?? "") + (url.port.map { ":\($0)" } ?? "")
            return at == origin ? nil : Refusal(.outside, "this run opens only its own pages")
        }
        return RiskClassifier.isPaymentHost(url.host) ? Refusal(.outward, "it is a payment page") : nil
    }

    /// Whether a step stays undone. `at`: where it lands (for a drag or a stroke, where it
    /// begins); `ends`: every other place it touches, last the one where it lets go. `prompt`: a
    /// question of the system's is on screen.
    public static func refusal(_ action: PlatformAction, at p: Place, ends: [Place] = [], prompt: Bool, reach: Reach) -> Refusal? {
        switch action {
        case .readValue: return nil
        case .scroll, .scrollToVisible, .activate:
            // Looking: in a made case only at what is its own.
            guard reach.origin != nil else { return nil }
            return p.pid.map(reach.pids.contains) == true ? nil : Refusal(.outside, "it is not in a window this run opened")
        case .open(.url, let address, _), .openURL(let address, _, _):
            return opens(address, reach)
        case .open(.file, let path, _):
            if reach.origin != nil { return Refusal(.outside, "this run opens only its own pages") }
            return RiskClassifier.executableExtensions.contains((path as NSString).pathExtension.lowercased())
                ? Refusal(.outward, "it starts software or a script") : nil
        case .open(.app, _, _):
            guard reach.origin != nil else { return nil }
            return p.pid.map(reach.pids.contains) == true ? nil : Refusal(.outside, "this run uses only the apps it started")
        case .raise(let w):
            guard reach.origin != nil else { return nil }
            return reach.pids.contains(w.pid) ? nil : Refusal(.outside, "it is not a window this run opened")
        case .newWindow(let pid):
            // A window is made only in an app the run may work in.
            guard reach.origin != nil else { return nil }
            return reach.pids.contains(pid) ? nil : Refusal(.outside, "this run uses only the apps it started")
        case .arrange(_, let pid, _):
            // Only a window of the run's own is arranged: the owner's windows stay as they are.
            return reach.pids.contains(pid) ? nil : Refusal(.outside, "it is not a window this run opened")
        case .click, .type, .key, .drag, .stroke, .clicks, .setValue, .menu: break
        }
        if prompt { return Refusal(.system, "a question of the system's is on screen") }
        for place in [p] + ends {
            guard let r = reaches(place, reach) else { continue }
            // Kept from the owner's app all the same; but picking a row or a tab there tries to send nothing.
            if r.why == .outward, ends.isEmpty, case .click = action, let c = place.control,
               ["AXRow", "AXCell", "AXTab", "AXRadioButton", "AXStaticText"].contains(c.role), pressing(c) == nil {
                return Refusal(.outside, "it is in an app of the owner's, not in one this run started")
            }
            return r
        }
        let bundle = p.window?.bundleID
        switch action {
        case .click, .clicks:
            for place in [p] + ends {
                if let r = pressing(place.control) { return r }
            }
        case .setValue(_, let text):
            if let c = p.control, ["AXTextArea", "AXTextField", "AXSearchField", "AXComboBox"].contains(c.role) {
                return RiskClassifier.isSecureField(c) ? Refusal(.confirms, "it is a password field") : secret(text)
            }
            // Filling a date in reaches no one; picking an item in a list is pressing that item.
            if p.control?.isDateBox == true { return nil }
            return pressing(p.control) ?? pressing(RiskClassifier.item(text, of: p.control))
        case .type(let text, let sensitive):
            if sensitive || RiskClassifier.isSecureField(p.control) { return Refusal(.confirms, "it is a password field") }
            // A new line typed is Return pressed.
            if text.contains(where: \.isNewline), let r = pressing(KeyChord(modifiers: [], key: "return"), focused: p.control, bundle: bundle) { return r }
            return secret(text)
        case .key(let chords):
            for c in chords { if let r = pressing(c, focused: p.control, bundle: bundle) { return r } }
        case .menu(_, let path):
            for (i, name) in path.enumerated() {
                let cats = LabelTables.categories(for: name)
                if cats.contains(.forbidden) { return Refusal(.outward, "only the owner may choose it") }
                guard i == path.count - 1 else { continue }
                if says(name, uploading) || !cats.filter({ [.send, .delete, .pay].contains($0) }).isEmpty { return Refusal(.outward, "the menu item sends, deletes or pays") }
                if says(name, closing) { return Refusal(.closes, "the menu item closes something") }
                if cats.contains(.submit), LabelTables.normalize(name) != "save" { return Refusal(.confirms, "the menu item confirms something") }
            }
        case .drag, .stroke:
            // Across apps something is handed over; let go on the Trash it is deleted.
            if ends.contains(where: { $0.pid != p.pid }) { return Refusal(.outward, "it hands something over to another app") }
            if let last = ends.last?.control, says(last.label, ["trash", "bin"]) { return Refusal(.outward, "it is let go on the Trash") }
            // Keys held over one point, or a press that does not move: a click there.
            if ends.isEmpty { return pressing(p.control) }
        case .scroll, .scrollToVisible, .open, .openURL, .readValue, .activate, .arrange, .raise, .newWindow: break
        }
        return nil
    }

    static func secret(_ text: String) -> Refusal? {
        RiskClassifier.sensitiveTextReasons(text).first.map { Refusal(.outward, $0) }
    }
}

/// An input sink that performs a step only when `HandsRule` lets it. A step it keeps back fails
/// with the reason, so the model takes another way, and is told to `refused` for the trace.
public final class GuardedInput: InputSink {
    let inner: any InputSink
    let scene: any SceneSource
    let ax: any AXSource
    let reach: @Sendable () -> HandsRule.Reach
    /// Opens a page where the run's pages go; nil: as the Mac opens it.
    let page: (@Sendable (String) async -> ActionOutcome)?
    /// The process a run uses in place of the owner's: his browser is running, the run has its own.
    let instead: @Sendable (pid_t) -> pid_t
    let refused: @Sendable (HandsRule.Refusal) -> Void

    public init(inner: any InputSink, scene: any SceneSource, ax: any AXSource, reach: @escaping @Sendable () -> HandsRule.Reach,
                page: (@Sendable (String) async -> ActionOutcome)? = nil,
                instead: @escaping @Sendable (pid_t) -> pid_t = { $0 }, refused: @escaping @Sendable (HandsRule.Refusal) -> Void) {
        self.inner = inner
        self.scene = scene
        self.ax = ax
        self.reach = reach
        self.page = page
        self.instead = instead
        self.refused = refused
    }

    private func place(_ point: CGPoint) async -> HandsRule.Place {
        HandsRule.Place(window: await scene.topmostWindow(at: point), control: await ax.element(at: point))
    }

    private func place(_ id: ElementID, in list: [WindowInfo]) async -> HandsRule.Place {
        guard let e = await ax.resolve(id) else { return HandsRule.Place(window: nil) }
        let centre = CGPoint(x: e.frame.midX, y: e.frame.midY)
        return HandsRule.Place(window: list.first { $0.pid == e.pid && $0.bounds.contains(centre) }, pid: e.pid, control: e)
    }

    private func front(_ s: Scene, pid: pid_t? = nil) async -> HandsRule.Place {
        guard let p = pid ?? s.frontmostPID else { return HandsRule.Place(window: nil) }
        return HandsRule.Place(window: s.windows(of: p).first ?? s.windows.first { $0.pid == p }, pid: p, control: await ax.focusedElement(pid: p))
    }

    private func refusal(_ action: PlatformAction, in pid: pid_t?) async -> HandsRule.Refusal? {
        let s = await scene.scene()
        let prompt = s.windows.contains { HandsRule.prompts.contains($0.ownerName) }
        var at = HandsRule.Place(window: nil), ends: [HandsRule.Place] = []
        func places(_ points: [CGPoint]) async {
            for (i, p) in points.enumerated() {
                let here = await place(p)
                if i == 0 { at = here } else { ends.append(here) }
            }
        }
        switch action {
        case .click(.element(let id, _), _, _), .setValue(let id, _), .scrollToVisible(let id): at = await place(id, in: s.windows)
        case .click(.point(let p), _, _), .scroll(let p, _, _): await places([p])
        case .clicks(let points): await places(points)
        case .drag(let from, let to): await places([from, to])
        case .stroke(let points, _): await places(points.count > 1 ? [points[0], points[points.count - 1]] : points)
        case .type, .key: at = await front(s, pid: pid)
        case .menu(let pid, _): at = await front(s, pid: pid)
        case .activate(let pid), .arrange(_, let pid, _): at = HandsRule.Place(window: s.windows(of: pid).first, pid: pid)
        case .raise(let w): at = HandsRule.Place(window: w, pid: w.pid)
        case .newWindow(let pid): at = HandsRule.Place(window: s.windows(of: pid).first, pid: pid)
        case .open(.app, let name, _): at = HandsRule.Place(window: nil, pid: await runningPID(ofApp: name))
        case .open, .openURL, .readValue: break
        }
        return HandsRule.refusal(action, at: at, ends: ends, prompt: prompt, reach: reach())
    }

    private func kept(_ r: HandsRule.Refusal) -> ActionOutcome {
        refused(r)
        return .failed("not done, this step stays the user's: \(r.line). Leave it and finish what else you can")
    }

    public func perform(_ action: PlatformAction, refusingInputAfter since: MonoInstant?) async -> ActionOutcome {
        if let r = await refusal(action, in: nil) { return kept(r) }
        if let page {
            switch action {
            case .open(.url, let address, _), .openURL(let address, _, _): return await page(address)
            default: break
            }
        }
        if case .open(.app, let name, _) = action, let his = await inner.runningPID(ofApp: name), instead(his) != his {
            let own = instead(his)
            let done = await inner.perform(.activate(pid: own), refusingInputAfter: since)
            return done.isOK ? .opened(pid: own, detail: "the run's own") : done
        }
        return await inner.perform(action, refusingInputAfter: since)
    }

    public func performInPlace(_ action: PlatformAction, pid: pid_t) async -> ActionOutcome {
        if let r = await refusal(action, in: pid) { return kept(r) }
        return await inner.performInPlace(action, pid: pid)
    }

    public func placeWindow(pid: pid_t, from: CGRect, to frame: CGRect) async -> CGRect? {
        guard reach().pids.contains(pid) else { return nil }
        return await inner.placeWindow(pid: pid, from: from, to: frame)
    }

    public func releaseAll() async { await inner.releaseAll() }
    public func heldModifiers() async -> Set<Modifier> { await inner.heldModifiers() }
    public func setSpeed(_ speed: ActuationSpeed) async { await inner.setSpeed(speed) }
    public func abortCurrentAction() { inner.abortCurrentAction() }
    public func runningPID(ofApp name: String) async -> pid_t? { await inner.runningPID(ofApp: name).map(instead) }
    public func opensAddresses(pid: pid_t) async -> Bool { await inner.opensAddresses(pid: pid) }
    public func installedBrowserCount() async -> Int { await inner.installedBrowserCount() }
}
