import AppKit
import ApplicationServices
import FastyPlatform
import Foundation

/// AXUIElement wrapped so it can be a dictionary key (CFEqual/CFHash identity).
struct AXKey: Hashable, @unchecked Sendable {
    let element: AXUIElement
    static func == (a: AXKey, b: AXKey) -> Bool { CFEqual(a.element, b.element) }
    func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
}

/// Reads accessibility trees quickly and keeps element ids stable within an epoch (plan 5.2).
public final class AXReader: AXSource, @unchecked Sendable {
    private struct Registry {
        var next = 1
        var byKey: [AXKey: ElementID] = [:]
        var byID: [ElementID: (element: AXUIElement, pid: pid_t)] = [:]
        /// Role, identifier, label and position bucket → id, so an element that a web view or
        /// Electron app recreated keeps its id (plan 5.2).
        var bySemantic: [String: ElementID] = [:]
    }

    private let registry = Locked(Registry())
    private let broadcaster = Broadcaster<AXEvent>()
    private let observerThread = RunLoopThread(name: "dev.fasty.ax-observers")
    private let observers = Locked([pid_t: AXObserver]())
    private let enabledApps = Locked(Set<pid_t>())
    private let systemWide = AXUIElementCreateSystemWide()
    /// Per-call accessibility timeout (plan 5.2: 150 ms), so a hung app cannot stall observation.
    public var messagingTimeout: Float = 0.15

    static let interactiveRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox",
        "AXPopUpButton", "AXMenuButton", "AXSlider", "AXIncrementor", "AXLink", "AXMenuItem", "AXMenuBarItem",
        "AXTab", "AXDisclosureTriangle", "AXCell", "AXRow", "AXColorWell", "AXDateField", "AXStepper",
        "AXSegmentedControl", "AXSwitch", "AXToggle", "AXOutlineRow", "AXDockItem", "AXSecureTextField",
    ]
    static let textRoles: Set<String> = ["AXStaticText", "AXHeading", "AXImage"]
    static let listRoles: Set<String> = ["AXList", "AXTable", "AXOutline", "AXBrowser", "AXGrid"]
    static let chromiumBundles: Set<String> = [
        "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
    ]

    public init() {}

    public static var isTrusted: Bool { AXIsProcessTrusted() }

    // MARK: Attribute helpers

    static func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func string(_ v: CFTypeRef?) -> String? {
        guard let v else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        if let u = v as? URL { return u.absoluteString }
        if CFGetTypeID(v) == CFURLGetTypeID() { return (v as! CFURL as URL).absoluteString }
        if let a = v as? NSAttributedString { return a.string }
        return nil
    }

    static func point(_ v: CFTypeRef?) -> CGPoint? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    static func size(_ v: CFTypeRef?) -> CGSize? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    static let batchAttributes: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
        kAXIdentifierAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXFocusedAttribute,
        kAXChildrenAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute, "AXVisibleChildren", kAXTitleUIElementAttribute,
    ]

    struct Raw {
        var role = ""
        var subrole: String?
        var title: String?
        var desc: String?
        var value: CFTypeRef?
        var identifier: String?
        var frame: CGRect = .zero
        var enabled = true
        var focused = false
        var children: [AXUIElement] = []
        var visibleChildren: [AXUIElement]?
        var placeholder: String?
        var help: String?
        var titleElement: AXUIElement?
        var ok = true
    }

    static func read(_ e: AXUIElement) -> Raw {
        var values: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(e, batchAttributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
        var r = Raw()
        guard err == .success, let arr = values as? [AnyObject], arr.count == batchAttributes.count else {
            r.ok = false
            return r
        }
        func v(_ i: Int) -> CFTypeRef? {
            let o = arr[i]
            if CFGetTypeID(o) == AXValueGetTypeID(), AXValueGetType(o as! AXValue) == .axError { return nil }
            return o
        }
        r.role = string(v(0)) ?? ""
        r.subrole = string(v(1))
        r.title = string(v(2))
        r.desc = string(v(3))
        r.value = v(4)
        r.identifier = string(v(5))
        let p = point(v(6)) ?? .zero
        let s = size(v(7)) ?? .zero
        r.frame = CGRect(origin: p, size: s)
        r.enabled = (v(8) as? Bool) ?? true
        r.focused = (v(9) as? Bool) ?? false
        r.children = (v(10) as? [AXUIElement]) ?? []
        r.placeholder = string(v(11))
        r.help = string(v(12))
        r.visibleChildren = v(13) as? [AXUIElement]
        if let t = v(14), CFGetTypeID(t) == AXUIElementGetTypeID() { r.titleElement = (t as! AXUIElement) }
        return r
    }

    // MARK: Registry

    private func register(_ e: AXUIElement, pid: pid_t, semantic: String? = nil) -> ElementID {
        // Is the element an existing id's replacement? Only if that id's element is gone, so two
        // live elements never share an id.
        var candidate: (ElementID, AXUIElement)?
        registry.withLock { r in
            if r.byKey[AXKey(element: e)] == nil, let semantic, let id = r.bySemantic[semantic], let old = r.byID[id] {
                candidate = (id, old.element)
            }
        }
        var reuse: ElementID?
        if let (id, old) = candidate {
            var role: CFTypeRef?
            if AXUIElementCopyAttributeValue(old, kAXRoleAttribute as CFString, &role) == .invalidUIElement { reuse = id }
        }
        return registry.withLock { r in
            let key = AXKey(element: e)
            if let id = r.byKey[key] { return id }
            if let id = reuse {
                r.byKey[key] = id
                r.byID[id] = (e, pid)
                return id
            }
            let id = ElementID(r.next)
            r.next += 1
            r.byKey[key] = id
            r.byID[id] = (e, pid)
            if let semantic { r.bySemantic[semantic] = id }
            return id
        }
    }

    /// Identity that survives an element being recreated: role, AXIdentifier or label, and a coarse
    /// position (40-point buckets).
    static func semanticKey(pid: pid_t, role: String, identifier: String?, label: String, frame: CGRect) -> String? {
        let name = identifier?.isEmpty == false ? "id:" + identifier! : (label.isEmpty ? nil : "l:" + String(label.prefix(60)))
        guard let name else { return nil }
        return "\(pid)|\(role)|\(name)|\(Int(frame.midX / 40))|\(Int(frame.midY / 40))"
    }

    func axElement(for id: ElementID) -> (element: AXUIElement, pid: pid_t)? {
        registry.withLock { $0.byID[id] }
    }

    public func resetIdentifiers() async {
        registry.withLock { $0 = Registry() }
    }

    // MARK: Summaries

    func summary(of e: AXUIElement, raw r: Raw, pid: pid_t, depth: Int, defaultButton: AXUIElement?,
                 focusedElement: AXUIElement? = nil) -> ElementSummary {
        var label = r.title ?? ""
        if label.isEmpty, let te = r.titleElement { label = Self.string(Self.attr(te, kAXValueAttribute)) ?? Self.string(Self.attr(te, kAXTitleAttribute)) ?? "" }
        if label.isEmpty { label = r.desc ?? "" }
        if label.isEmpty { label = r.placeholder ?? "" }
        if label.isEmpty, r.role != "AXStaticText" { label = r.help ?? "" }
        if label.isEmpty, ["AXRow", "AXCell", "AXOutlineRow", "AXButton", "AXLink", "AXMenuButton", "AXRadioButton", "AXTab"].contains(r.role) {
            label = Self.descendantText(of: e, depth: 3)
        }
        let id = register(e, pid: pid, semantic: Self.semanticKey(pid: pid, role: r.role, identifier: r.identifier, label: label, frame: r.frame))
        let secure = r.subrole == "AXSecureTextField" || r.role == "AXSecureTextField"
        var value: String? = secure ? nil : Self.string(r.value)
        if r.role == "AXStaticText", label.isEmpty, let v = value {
            label = v
            value = nil
        }
        // A date box shows one value, in the form `set` takes.
        let dateBox = ElementSummary.dateRoles.contains(r.role) ? AXDateBox(e, role: r.role) : nil
        if let dateBox { value = dateBox.value.written(dateBox.holds) }
        if let v = value, v == label { value = nil }
        var settable: DarwinBoolean = false
        if ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSlider"].contains(r.role) {
            AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable)
        }
        var actions: [String] = []
        if Self.interactiveRoles.contains(r.role) {
            var names: CFArray?
            if AXUIElementCopyActionNames(e, &names) == .success, let n = names as? [String] {
                actions = n.filter { !$0.hasPrefix("AXScrollToVisible") && !$0.contains("Name:") }
            }
        }
        var scroll: ScrollInfo?
        if r.role == "AXScrollArea", let bar = Self.attr(e, kAXVerticalScrollBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() {
            let pos = (Self.attr(bar as! AXUIElement, kAXValueAttribute) as? NSNumber)?.doubleValue
            if let pos { scroll = ScrollInfo(verticalPosition: pos, moreAbove: pos > 0.005, moreBelow: pos < 0.995) }
        }
        return ElementSummary(id: id, pid: pid, role: r.role, subrole: r.subrole, identifier: r.identifier, label: label,
                              value: value, frame: r.frame, enabled: r.enabled,
                              focused: focusedElement.map { CFEqual($0, e) } ?? r.focused,
                              isDefault: defaultButton.map { CFEqual($0, e) } ?? false, isSecure: secure,
                              valueSettable: settable.boolValue || dateBox != nil, depth: depth, scroll: scroll, actions: actions,
                              takes: dateBox?.holds.form,
                              expanded: r.role == "AXPopUpButton" ? (Self.attr(e, kAXExpandedAttribute) as? NSNumber)?.boolValue : nil)
    }

    private func prepare(_ app: AXUIElement, pid: pid_t) {
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        let first = enabledApps.withLock { $0.insert(pid).inserted }
        guard first else { return }
        // Electron and Chromium build their accessibility tree only when asked (plan 10.5).
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let b = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, Self.chromiumBundles.contains(b) {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    // MARK: AXSource

    /// The window a scope names. The look, the wait for a page and the reading of a page all
    /// find their window here, so they cannot disagree about it (VISUAL_PLAN 3.6).
    private func windowElement(_ app: AXUIElement, _ scope: AXScope) -> AXUIElement? {
        let windows = (Self.attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        switch scope {
        case .focusedWindow:
            for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
                if let w = Self.attr(app, name), CFGetTypeID(w) == AXUIElementGetTypeID() { return (w as! AXUIElement) }
            }
            return windows.first
        case .window(_, let bounds):
            return windows.min { a, b in Self.distance(Self.frame(of: a), bounds) < Self.distance(Self.frame(of: b), bounds) }
        case .app, .menuBar:
            return nil
        }
    }

    public func snapshot(of scope: AXScope, maxElements: Int) async throws -> AXSnapshot {
        let pid = scope.pid
        let running = NSRunningApplication(processIdentifier: pid)
        let appName = running?.localizedName ?? "pid \(pid)"
        let app = AXUIElementCreateApplication(pid)
        prepare(app, pid: pid)
        let start = MonoInstant.now

        var roots: [AXUIElement] = []
        var window = windowElement(app, scope)
        switch scope {
        case .menuBar:
            if let mb = Self.attr(app, kAXMenuBarAttribute), CFGetTypeID(mb) == AXUIElementGetTypeID() { roots = [mb as! AXUIElement] }
        case .app:
            roots = (Self.attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            window = roots.first
        case .focusedWindow, .window:
            if let window { roots = [window] }
        }
        // Popovers and menus open in the app are separate top-level elements; include focused ones.
        if case .focusedWindow = scope, let focused = Self.attr(app, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let f = focused as! AXUIElement
            if let w = Self.attr(f, kAXWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID(), let window, !CFEqual(w, window) {
                roots.append(w as! AXUIElement)
            }
        }

        let windowFrame = window.map(Self.frame(of:))
        let title = window.flatMap { Self.string(Self.attr($0, kAXTitleAttribute)) }
        let defaultButton: AXUIElement? = window.flatMap { w in
            guard let d = Self.attr(w, kAXDefaultButtonAttribute), CFGetTypeID(d) == AXUIElementGetTypeID() else { return nil }
            return (d as! AXUIElement)
        }
        let clip = windowFrame.map { $0.insetBy(dx: -2, dy: -2) }

        var out: [ElementSummary] = []
        var truncated = 0
        var complete = true
        var hasPage = false
        var focusedID: ElementID?
        var appFocused: AXUIElement?
        if let f = Self.attr(app, kAXFocusedUIElementAttribute), CFGetTypeID(f) == AXUIElementGetTypeID() { appFocused = (f as! AXUIElement) }
        var stack: [(AXUIElement, Int, CGRect?)] = roots.reversed().map { ($0, 0, clip) }
        var visited = 0
        var dateParts: Set<AXKey> = []
        let deadline = start.advanced(by: .milliseconds(900))

        while let (e, depth, clip) = stack.popLast() {
            visited += 1
            if visited > maxElements * 6 || MonoInstant.now > deadline {
                truncated += stack.count + 1
                complete = false
                break
            }
            let r = Self.read(e)
            if !r.ok {
                complete = false
                continue
            }
            if r.role == "AXWebArea" { hasPage = true }
            if dateParts.contains(AXKey(element: e)) { continue }
            let onScreen = r.frame.width > 0 && r.frame.height > 0 && (clip == nil || clip!.intersects(r.frame) || r.role == "AXMenu" || r.role == "AXMenuItem" || r.role == "AXMenuBarItem")
            let labelled = !(r.title ?? "").isEmpty || !(r.desc ?? "").isEmpty || Self.string(r.value).map { !$0.isEmpty } == true
            // A date box that can be filled whole is one element: its parts are not listed beside it.
            let box = onScreen && ElementSummary.dateRoles.contains(r.role) ? AXDateBox(e, role: r.role) : nil
            let partFocused = box.map { b in appFocused.map { f in b.fields.contains { CFEqual($0, f) } } ?? false } ?? false
            for p in box?.fields ?? [] { dateParts.insert(AXKey(element: p)) }
            let include = onScreen && (Self.interactiveRoles.contains(r.role) || box != nil || (Self.textRoles.contains(r.role) && labelled)
                                       || r.role == "AXScrollArea" || r.role == "AXWebArea" || r.role == "AXSheet" || r.role == "AXGroup" && labelled && depth < 12)
            if include {
                if out.count < maxElements {
                    var s = summary(of: e, raw: r, pid: pid, depth: depth, defaultButton: defaultButton)
                    s.focused = partFocused || appFocused.map { CFEqual($0, e) } ?? false
                    if s.focused { focusedID = s.id }
                    out.append(s)
                } else {
                    truncated += 1
                }
            }
            if depth >= 40 { continue }
            // Scroll bars are summarised on their scroll area.
            if r.role == "AXScrollBar" { continue }
            // A row or cell already carries its text as its label; its text children are noise.
            if ["AXRow", "AXCell", "AXOutlineRow"].contains(r.role), include {
                var kids = r.children.filter { (Self.string(Self.attr($0, kAXRoleAttribute)) ?? "") != "AXStaticText" }
                // A row with a single cell: the cell would repeat the row.
                if r.role != "AXCell", kids.count == 1, Self.string(Self.attr(kids[0], kAXRoleAttribute)) == "AXCell" {
                    kids = (Self.attr(kids[0], kAXChildrenAttribute) as? [AXUIElement] ?? []).filter {
                        (Self.string(Self.attr($0, kAXRoleAttribute)) ?? "") != "AXStaticText"
                    }
                }
                for k in kids.reversed() { stack.append((k, depth + 1, clip)) }
                continue
            }
            // Do not descend into things that are entirely off screen.
            if clip != nil, r.frame.width > 0, !onScreen, r.role != "AXWindow", r.role != "AXMenuBar", r.role != "AXMenu" { continue }
            // Menus stay closed unless open: skip children of closed menu bar items.
            if r.role == "AXMenuBarItem", case .menuBar = scope {} else if r.role == "AXMenuBarItem" { continue }
            let kids = Self.listRoles.contains(r.role) ? (r.visibleChildren ?? r.children) : r.children
            // Children of a scroll area are visible only inside its frame.
            var childClip = clip
            if r.role == "AXScrollArea", r.frame.width > 0, r.frame.height > 0 {
                childClip = (clip ?? r.frame).intersection(r.frame.insetBy(dx: -1, dy: -1))
            }
            for k in kids.reversed() { stack.append((k, depth + 1, childClip)) }
        }

        if focusedID == nil, let f = Self.attr(app, kAXFocusedUIElementAttribute), CFGetTypeID(f) == AXUIElementGetTypeID() {
            let key = AXKey(element: f as! AXUIElement)
            focusedID = registry.withLock { $0.byKey[key] }
        }
        // Its page is found as the wait and the reading find it (VISUAL_PLAN 3.6).
        let url = hasPage ? webArea(scope, maxNodes: 3000, deadline: .now.advanced(by: .milliseconds(200))).flatMap { Self.string(Self.attr($0.page, "AXURL")) } : nil
        return AXSnapshot(pid: pid, appName: appName, bundleID: running?.bundleIdentifier, windowTitle: title,
                          windowFrame: windowFrame, elements: out, truncatedCount: truncated, focused: focusedID,
                          url: url, capturedAt: start, complete: complete)
    }

    public func pageText(in scope: AXScope, maxCharacters: Int) async -> String? {
        await pageText(in: scope, maxCharacters: maxCharacters, milliseconds: 400, nodes: (find: 3000, read: 6000))
    }

    /// A page read in full. What bounds it is there only so a page that never ends, or an app
    /// that stops answering, cannot hold the reader: 400,000 characters, 8 s, 200,000 nodes.
    public func wholePageText(in scope: AXScope) async -> String? {
        await pageText(in: scope, maxCharacters: 400_000, milliseconds: 8000, nodes: (find: 20_000, read: 200_000))
    }

    /// The page in a window: the first web area under it, and that window.
    private func webArea(_ scope: AXScope, maxNodes: Int, deadline: MonoInstant) -> (page: AXUIElement, window: AXUIElement)? {
        let app = AXUIElementCreateApplication(scope.pid)
        prepare(app, pid: scope.pid)
        guard let w = windowElement(app, scope) else { return nil }
        var stack: [AXUIElement] = [w]
        var visited = 0
        while let e = stack.popLast(), visited < maxNodes, MonoInstant.now < deadline {
            visited += 1
            let role = Self.string(Self.attr(e, kAXRoleAttribute)) ?? ""
            if role == "AXWebArea" { return (e, w) }
            for k in ((Self.attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).reversed() { stack.append(k) }
        }
        return nil
    }

    public func frontTab(in scope: AXScope) async -> WindowTab? {
        let deadline = MonoInstant.now.advanced(by: .milliseconds(200))
        guard let (_, w) = webArea(scope, maxNodes: 3000, deadline: deadline) else { return nil }
        let tabs = Self.tabs(ofWindow: w, deadline: deadline)
        let front = tabs.indices.filter { Self.isFront(tabs[$0]) }
        guard front.count == 1, let i = front.first else { return nil }
        return WindowTab(id: register(tabs[i], pid: scope.pid), index: i)
    }

    /// Unlike `frontTab` it needs no page: a tab just opened has none yet.
    public func tabs(in scope: AXScope) async -> [TabControl] {
        let deadline = MonoInstant.now.advanced(by: .milliseconds(1000))
        let app = AXUIElementCreateApplication(scope.pid)
        prepare(app, pid: scope.pid)
        guard let w = windowElement(app, scope) else { return [] }
        return Self.tabs(ofWindow: w, deadline: deadline).map { control($0, pid: scope.pid) }
    }

    public func tab(_ id: ElementID) async -> TabControl? {
        guard let (e, pid) = axElement(for: id), Self.string(Self.attr(e, kAXRoleAttribute)) != nil else { return nil }
        return control(e, pid: pid)
    }

    public func closeControl(ofTab id: ElementID) async -> ElementID? {
        guard let (e, pid) = axElement(for: id) else { return nil }
        let buttons = ((Self.attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).filter { Self.string(Self.attr($0, kAXRoleAttribute)) == (kAXButtonRole as String) }
        // More than one: which of them closes it is not known (one may mute it).
        guard buttons.count == 1 else { return nil }
        return register(buttons[0], pid: pid)
    }

    public func pageAddress(in scope: AXScope) async -> String? {
        webArea(scope, maxNodes: 3000, deadline: .now.advanced(by: .milliseconds(200))).flatMap { Self.string(Self.attr($0.page, "AXURL")) }
    }

    private func control(_ e: AXUIElement, pid: pid_t) -> TabControl {
        var title = Self.string(Self.attr(e, kAXTitleAttribute)) ?? ""
        if title.isEmpty { title = Self.string(Self.attr(e, kAXDescriptionAttribute)) ?? "" }
        return TabControl(id: register(e, pid: pid), title: title, front: Self.isFront(e))
    }

    private static func isFront(_ tab: AXUIElement) -> Bool {
        (attr(tab, kAXValueAttribute) as? NSNumber)?.boolValue == true || (attr(tab, kAXSelectedAttribute) as? Bool) == true
    }

    /// The tab controls of a window: those of the first group of tabs that has one in front.
    private static func tabs(ofWindow w: AXUIElement, deadline: MonoInstant) -> [AXUIElement] {
        var stack: [AXUIElement] = [w]
        var visited = 0
        while let e = stack.popLast(), visited < 600, MonoInstant.now < deadline {
            visited += 1
            let role = string(attr(e, kAXRoleAttribute)) ?? ""
            // What the page itself holds is not the window's: it may show tabs of its own.
            if role == "AXWebArea" { continue }
            if role == (kAXTabGroupRole as String) {
                let tabs = tabs(in: e, deadline: deadline)
                if tabs.filter(isFront).count == 1 { return tabs }
            }
            for k in ((attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).reversed() { stack.append(k) }
        }
        return []
    }

    /// The tab controls of a tab group, in order; some apps put them in groups of their own.
    private static func tabs(in group: AXUIElement, deadline: MonoInstant) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var stack: [(AXUIElement, Int)] = [(group, 0)]
        while let (e, depth) = stack.popLast(), out.count < 300, MonoInstant.now < deadline {
            let role = string(attr(e, kAXRoleAttribute)) ?? ""
            if role == "AXWebArea" { continue }
            if role == (kAXRadioButtonRole as String) { out.append(e); continue }
            guard depth < 4 else { continue }
            for k in ((attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).reversed() { stack.append((k, depth + 1)) }
        }
        return out
    }

    public func find(_ words: String, in scope: AXScope) async -> FoundWords? {
        let deadline = MonoInstant.now.advanced(by: .milliseconds(1500))
        guard let (page, window) = webArea(scope, maxNodes: 20_000, deadline: deadline) else { return nil }
        let url = Self.string(Self.attr(page, "AXURL"))
        // The part of the page that shows: some apps give the whole length of it as its frame.
        var shown = Self.frame(of: page).intersection(Self.frame(of: window)), above = page
        for _ in 0..<12 {
            guard let up = Self.attr(above, kAXParentAttribute), CFGetTypeID(up) == AXUIElementGetTypeID() else { break }
            above = up as! AXUIElement
            if Self.string(Self.attr(above, kAXRoleAttribute)) == "AXScrollArea" { shown = shown.intersection(Self.frame(of: above)) }
        }
        // Its runs of text in reading order.
        var runs: [(element: AXUIElement, text: String, frame: CGRect)] = [], stack: [AXUIElement] = [page], visited = 0
        while let e = stack.popLast(), visited < 60_000, MonoInstant.now < deadline {
            visited += 1
            let r = Self.read(e)
            guard r.ok else { continue }
            if r.role == "AXStaticText" {
                let t = Self.string(r.value) ?? r.title ?? ""
                if !t.isEmpty { runs.append((e, t, r.frame)) }
                continue
            }
            for k in r.children.reversed() { stack.append(k) }
        }
        let texts = runs.map(\.text)
        guard let pieces = WordsOnPage.find(words, in: texts) else {
            guard let near = WordsOnPage.nearest(words, in: texts) else { return nil }
            return FoundWords(element: register(runs[near].element, pid: scope.pid), frame: runs[near].frame, page: shown, exact: false, url: url)
        }
        var places: [CGRect] = []
        for p in pieces {
            for w in WordsOnPage.words(of: runs[p.run].text, in: p.range) {
                guard let r = Self.bounds(of: w, in: runs[p.run].element) else { continue }
                places.append(r)
            }
        }
        // The app may not know where words stand inside a run: then all of the run is the place,
        // when the words are the whole of it.
        let first = runs[pieces[0].run]
        if places.isEmpty, pieces.allSatisfy({ $0.range.count >= texts[$0.run].utf16.count - 2 }) { places = pieces.map { runs[$0.run].frame } }
        let lines = WordsOnPage.lines(places).map { $0.offsetBy(dx: -first.frame.minX, dy: -first.frame.minY) }
        return FoundWords(element: register(first.element, pid: scope.pid), frame: first.frame, lines: lines, page: shown, url: url)
    }

    /// Where a range of an element's text shows (global points).
    private static func bounds(of range: Range<Int>, in e: AXUIElement) -> CGRect? {
        var r = CFRange(location: range.lowerBound, length: range.count)
        guard let arg = AXValueCreate(.cfRange, &r) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(e, kAXBoundsForRangeParameterizedAttribute as CFString, arg, &out) == .success,
              let out, CFGetTypeID(out) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(out as! AXValue, .cgRect, &rect), rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }

    public func bringIntoView(_ id: ElementID) async -> Bool {
        guard let (e, _) = axElement(for: id) else { return false }
        return AXUIElementPerformAction(e, "AXScrollToVisible" as CFString) == .success
    }

    public func isCovered(_ id: ElementID, at points: [CGPoint]) async -> Bool {
        guard !points.isEmpty, let (e, pid) = axElement(for: id) else { return false }
        /// An element and what it lies in, up to its page. Nil: it is on no page.
        func way(_ e: AXUIElement) -> [AXUIElement]? {
            var out = [e]
            for _ in 0..<80 {
                if Self.string(Self.attr(out[out.count - 1], kAXRoleAttribute)) == "AXWebArea" { return out }
                guard let up = Self.attr(out[out.count - 1], kAXParentAttribute), CFGetTypeID(up) == AXUIElementGetTypeID() else { return nil }
                out.append(up as! AXUIElement)
            }
            return nil
        }
        guard let mine = way(e) else { return false }
        // Its own line of text may be several elements: what shares its paragraph is not over it.
        let near = mine.dropLast().prefix(3)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        var over = 0, asked = 0
        for p in points {
            var found: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &found) == .success, let found, let there = way(found) else { continue }
            asked += 1
            if !mine.contains(where: { CFEqual($0, found) }), !there.contains(where: { a in near.contains { CFEqual($0, a) } }) { over += 1 }
        }
        // One side of the lines is enough: half a mark over a pop-up reads as a mark on the pop-up.
        return over > 0 && over * 3 >= asked
    }

    /// How much of a page `pageState` reads for its digest: enough to tell a page that is still
    /// arriving from one that has settled, small enough to ask several times a second.
    static let pageStateNodes = 400
    static let pageStateMilliseconds = 120

    public func pageState(in scope: AXScope) async -> PageState? {
        let found = MonoInstant.now.advanced(by: .milliseconds(150))
        guard let (page, w) = webArea(scope, maxNodes: 3000, deadline: found) else { return nil }
        let url = Self.string(Self.attr(page, "AXURL"))
        let title = [Self.string(Self.attr(page, kAXTitleAttribute)), Self.string(Self.attr(w, kAXTitleAttribute))].compactMap { $0 }.first { !$0.isEmpty }
        let loaded = Self.attr(page, "AXLoaded") as? Bool
        let deadline = MonoInstant.now.advanced(by: .milliseconds(Self.pageStateMilliseconds))
        var hasher = Hasher()
        var characters = 0
        var visited = 0
        var stack: [AXUIElement] = [page]
        while let e = stack.popLast(), visited < Self.pageStateNodes, MonoInstant.now < deadline {
            visited += 1
            let r = Self.read(e)
            guard r.ok else { continue }
            hasher.combine(r.role)
            // Whatever the element says of itself counts as the page's content: a page of
            // controls and pictures has content too.
            for t in [r.title, Self.string(r.value), r.desc] {
                guard let t, !t.isEmpty else { continue }
                characters += t.count
                hasher.combine(t)
            }
            if r.role == "AXStaticText" { continue }
            for k in r.children.reversed() { stack.append(k) }
        }
        hasher.combine(visited)
        return PageState(url: url, title: title, loading: loaded.map { !$0 }, characters: characters, nodes: visited, digest: hasher.finalize())
    }

    private func pageText(in scope: AXScope, maxCharacters: Int, milliseconds: Int, nodes: (find: Int, read: Int)) async -> String? {
        let deadline = MonoInstant.now.advanced(by: .milliseconds(milliseconds))
        guard let (page, _) = webArea(scope, maxNodes: nodes.find, deadline: deadline) else { return nil }
        var stack: [AXUIElement] = []
        var visited = 0
        // Its text in reading order: headings on their own lines, runs of text joined.
        var lines: [String] = []
        var current = ""
        var count = 0
        func flush() {
            let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { lines.append(t); count += t.count + 1 }
            current = ""
        }
        stack = [page]
        visited = 0
        while let e = stack.popLast(), visited < nodes.read, count + current.count < maxCharacters, MonoInstant.now < deadline {
            visited += 1
            let r = Self.read(e)
            guard r.ok else { continue }
            switch r.role {
            case "AXHeading":
                flush()
                let t = [r.title, Self.string(r.value), r.desc].compactMap { $0 }.first { !$0.isEmpty }
                    ?? Self.descendantText(of: e, depth: 3)
                if !t.isEmpty { current = "# " + t; flush() }
                continue
            case "AXStaticText":
                let t = Self.string(r.value) ?? r.title ?? ""
                if !t.isEmpty { current += (current.isEmpty || current.hasSuffix(" ") ? "" : " ") + t }
                continue
            case "AXGroup", "AXParagraph", "AXList", "AXListItem", "AXRow", "AXCell", "AXTable", "AXSection", "AXArticle":
                flush()
            case "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXPopUpButton", "AXComboBox", "AXImage":
                // Controls are in the element list; their labels are not the page's text.
                continue
            default:
                break
            }
            for k in r.children.reversed() { stack.append(k) }
        }
        flush()
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else { return nil }
        return text.count > maxCharacters ? String(text.prefix(maxCharacters)) + "…" : text
    }

    /// First text found below an element, for rows, cells and icon buttons without a label.
    static func descendantText(of e: AXUIElement, depth: Int) -> String {
        guard depth > 0, let kids = attr(e, kAXChildrenAttribute) as? [AXUIElement] else { return "" }
        for k in kids.prefix(8) {
            if string(attr(k, kAXSubroleAttribute)) == "AXSecureTextField" { continue }
            let role = string(attr(k, kAXRoleAttribute)) ?? ""
            if role == "AXStaticText" || role == "AXTextField" {
                if let v = string(attr(k, kAXValueAttribute)), !v.isEmpty { return v }
                if let d = string(attr(k, kAXDescriptionAttribute)), !d.isEmpty { return d }
            }
            if role == "AXImage", let d = string(attr(k, kAXDescriptionAttribute)), !d.isEmpty { return d }
        }
        for k in kids.prefix(8) {
            let t = descendantText(of: k, depth: depth - 1)
            if !t.isEmpty { return t }
        }
        return ""
    }

    static func frame(of e: AXUIElement) -> CGRect {
        CGRect(origin: point(attr(e, kAXPositionAttribute)) ?? .zero, size: size(attr(e, kAXSizeAttribute)) ?? .zero)
    }

    static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }

    public func events() -> AsyncStream<AXEvent> { broadcaster.stream() }

    /// How far above an element its link is looked for: the text or picture inside a link is
    /// what a look lists as often as the link itself.
    static let linkAncestors = 4

    public func linkAddress(_ id: ElementID) async -> String? {
        guard let (found, _) = axElement(for: id) else { return nil }
        var e = found
        for _ in 0...Self.linkAncestors {
            if let url = Self.string(Self.attr(e, "AXURL")), !url.isEmpty { return url }
            guard let parent = Self.attr(e, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            e = parent as! AXUIElement
            // The page itself has an address too: it is not the link's.
            if Self.string(Self.attr(e, kAXRoleAttribute)) == "AXWebArea" { return nil }
        }
        return nil
    }

    public func resolve(_ id: ElementID) async -> ElementSummary? {
        guard let (e, pid) = axElement(for: id) else { return nil }
        let r = Self.read(e)
        guard r.ok, !r.role.isEmpty else { return nil }
        return summary(of: e, raw: r, pid: pid, depth: 0, defaultButton: nil)
    }

    public func element(at point: CGPoint) async -> ElementSummary? {
        var found: AXUIElement?
        AXUIElementSetMessagingTimeout(systemWide, messagingTimeout)
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &found) == .success, var e = found else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(e, &pid)
        // Fasty's own windows (its marks, its ring, the island) are never what a point means: the
        // answer is what lies beneath them (SMART_DESIGN_PLAN 5.3).
        if pid == ProcessInfo.processInfo.processIdentifier {
            guard let under = Self.pidBeneathFasty(at: point) else { return nil }
            let app = AXUIElementCreateApplication(under)
            AXUIElementSetMessagingTimeout(app, messagingTimeout)
            var below: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &below) == .success, let b = below else { return nil }
            e = b
            pid = under
        }
        let r = Self.read(e)
        guard r.ok else { return nil }
        var s = summary(of: e, raw: r, pid: pid, depth: 0, defaultButton: nil)
        // Static text inside a button: report the button.
        if !Self.interactiveRoles.contains(s.role), let parent = Self.attr(e, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() {
            let pr = Self.read(parent as! AXUIElement)
            if pr.ok, Self.interactiveRoles.contains(pr.role) {
                let ps = summary(of: parent as! AXUIElement, raw: pr, pid: pid, depth: 0, defaultButton: nil)
                s = ps.label.isEmpty ? ElementSummary(id: ps.id, pid: pid, role: ps.role, label: s.label, frame: ps.frame) : ps
            }
        }
        return s
    }

    /// The app whose window is frontmost at a point once Fasty's own windows are left out.
    static func pidBeneathFasty(at point: CGPoint) -> pid_t? {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            guard let pid = (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init), pid != own,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  (w[kCGWindowOwnerName as String] as? String) != "Window Server",
                  let dict = w[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.contains(point) else { continue }
            return pid
        }
        return nil
    }

    public func focusedElement(pid: pid_t) async -> ElementSummary? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        guard let f = Self.attr(app, kAXFocusedUIElementAttribute), CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
        let e = f as! AXUIElement
        let r = Self.read(e)
        guard r.ok else { return nil }
        return summary(of: e, raw: r, pid: pid, depth: 0, defaultButton: nil)
    }

    public func textCursor(pid: pid_t) async -> TextCursor? {
        guard let f = await focusedElement(pid: pid), ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(f.role), !f.isSecure,
              let (e, _) = axElement(for: f.id),
              let v = Self.attr(e, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(v as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0 else { return nil }
        let lines = f.role == "AXTextArea"
        // A long text is not fetched for the few characters around its cursor.
        if let n = Self.attr(e, kAXNumberOfCharactersAttribute) as? Int, r.location + r.length <= n {
            let start = max(0, r.location - TextCursor.reach), end = r.location + r.length
            let before = Self.text(CFRange(location: start, length: r.location - start), in: e)
            let after = Self.text(CFRange(location: end, length: min(TextCursor.reach, n - end)), in: e)
            if let before, let after {
                return TextCursor(element: f.id, hasLines: lines, at: r.location, selected: r.length, length: n, before: before, after: after)
            }
        }
        // `f.value` may be cut short: the text itself.
        guard let text = Self.string(Self.attr(e, kAXValueAttribute)), r.location + r.length <= (text as NSString).length else { return nil }
        return TextCursor(element: f.id, hasLines: lines, at: r.location, selected: r.length, in: text)
    }

    private static func text(_ range: CFRange, in e: AXUIElement) -> String? {
        if range.length == 0 { return "" }
        var r = range
        guard let arg = AXValueCreate(.cfRange, &r) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(e, kAXStringForRangeParameterizedAttribute as CFString, arg, &out) == .success else { return nil }
        return out as? String
    }

    // MARK: Observers

    static let notifications: [(String, AXEventKind)] = [
        (kAXFocusedUIElementChangedNotification, .focusChanged),
        (kAXValueChangedNotification, .valueChanged),
        (kAXWindowCreatedNotification, .windowCreated),
        (kAXUIElementDestroyedNotification, .windowDestroyed),
        (kAXMenuOpenedNotification, .menuOpened),
        (kAXMenuClosedNotification, .menuClosed),
        (kAXSheetCreatedNotification, .sheetShown),
        (kAXLayoutChangedNotification, .layoutChanged),
        (kAXTitleChangedNotification, .titleChanged),
        (kAXFocusedWindowChangedNotification, .focusChanged),
        (kAXApplicationActivatedNotification, .appActivated),
        (kAXSelectedChildrenChangedNotification, .valueChanged),
        (kAXSelectedTextChangedNotification, .valueChanged),
    ]

    final class ObserverContext {
        let pid: pid_t
        let broadcaster: Broadcaster<AXEvent>
        init(pid: pid_t, broadcaster: Broadcaster<AXEvent>) {
            self.pid = pid
            self.broadcaster = broadcaster
        }
    }

    private let contexts = Locked([pid_t: ObserverContext]())

    public func watch(pid: pid_t) async {
        if observers.current[pid] != nil { return }
        let ctx = ObserverContext(pid: pid, broadcaster: broadcaster)
        contexts.withLock { $0[pid] = ctx }
        let refcon = Unmanaged.passUnretained(ctx).toOpaque()
        let observer: AXObserver? = observerThread.sync {
            var obs: AXObserver?
            let callback: AXObserverCallback = { _, _, name, refcon in
                guard let refcon else { return }
                let c = Unmanaged<AXReader.ObserverContext>.fromOpaque(refcon).takeUnretainedValue()
                let n = name as String
                guard let kind = AXReader.notifications.first(where: { $0.0 == n })?.1 else { return }
                c.broadcaster.yield(AXEvent(kind: kind, pid: c.pid))
            }
            guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return nil }
            let app = AXUIElementCreateApplication(pid)
            for (n, _) in AXReader.notifications {
                AXObserverAddNotification(obs, app, n as CFString, refcon)
            }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(obs), .defaultMode)
            return obs
        }
        if let observer { observers.withLock { $0[pid] = observer } }
        // Forget observers of apps that quit.
        let alive = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        let dead = observers.withLock { o -> [AXObserver] in
            let gone = o.keys.filter { !alive.contains($0) }
            return gone.compactMap { o.removeValue(forKey: $0) }
        }
        if !dead.isEmpty {
            observerThread.sync {
                for obs in dead { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(obs), .defaultMode) }
            }
            contexts.withLock { c in for k in c.keys where !alive.contains(k) { c.removeValue(forKey: k) } }
        }
    }
}
