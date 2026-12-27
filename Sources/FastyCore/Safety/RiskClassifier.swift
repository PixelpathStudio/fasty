import FastyPlatform
import Foundation

/// Everything Tier 0 knows about a command's target when it classifies it.
public struct RiskContext: Sendable {
    public var appBundleID: String?
    public var appName: String
    /// The element the command targets, resolved from the observation.
    public var element: ElementSummary?
    /// For coordinate targets: the element found at the point.
    public var elementAtPoint: ElementSummary?
    /// The focused element, for `type` and `key`.
    public var focused: ElementSummary?
    public var urlHost: String?
    /// The target belongs to a window from a system agent (permission prompts, security dialogs).
    public var targetIsSystemDialog: Bool
    public var blockedBundleIDs: Set<String>
    /// The observation was pixels only for this app.
    public var pixelMode: Bool
    /// Sites Fasty never acts on; matched against `urlHost` and its parent domains.
    public var blockedHosts: Set<String> = []
    /// The UI language of the Mac (BCP 47, e.g. "pl-PL"), to know whether the label tables cover it.
    public var uiLanguage: String?
    /// For a stroke or a click sequence: the element found at each of its points, in order.
    public var elementsAtPoints: [ElementSummary?] = []

    public init(appBundleID: String?, appName: String, element: ElementSummary? = nil, elementAtPoint: ElementSummary? = nil,
                focused: ElementSummary? = nil, urlHost: String? = nil, targetIsSystemDialog: Bool = false,
                blockedBundleIDs: Set<String> = [], pixelMode: Bool = false) {
        self.appBundleID = appBundleID
        self.appName = appName
        self.element = element
        self.elementAtPoint = elementAtPoint
        self.focused = focused
        self.urlHost = urlHost
        self.targetIsSystemDialog = targetIsSystemDialog
        self.blockedBundleIDs = blockedBundleIDs
        self.pixelMode = pixelMode
    }
}

public struct RiskVerdict: Sendable, Equatable {
    public var risk: RiskClass
    public var reasons: [String]
    /// What the step does for the user outside this Mac, when it does: sends, deletes or pays.
    /// A task may take such a step only when its request asked for that kind (listening redesign 3.5).
    public var outbound: Set<OutboundKind>
    public init(risk: RiskClass, reasons: [String], outbound: Set<OutboundKind> = []) {
        self.risk = risk
        self.reasons = reasons
        self.outbound = outbound
    }
}

/// The kinds of step a request must ask for before Fasty takes them.
public enum OutboundKind: String, Sendable, Codable, CaseIterable { case send, delete, pay }

/// Tier 0: deterministic rules, every command, well under a millisecond (plan 9.1).
public enum RiskClassifier {
    public static let systemSettingsBundles: Set<String> = [
        "com.apple.systempreferences", "com.apple.Settings", "com.apple.SystemSettings",
    ]
    /// Processes that draw system permission and security dialogs.
    public static let systemDialogOwners: Set<String> = [
        "UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent", "universalAccessAuthWarn",
        "Accessibility", "tccd", "System Settings", "System Preferences", "SystemUIServer", "coreautha",
        "LocalAuthenticationRemoteService", "Keychain Access", "Installer",
    ]
    /// Those of them that show nothing but a permission, password or security dialog of macOS:
    /// one of theirs in front is a wait only the user can end (THIRD_RUN_PLAN L12), and no step
    /// of any kind acts on it.
    public static let permissionDialogOwners: Set<String> = [
        "UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent", "universalAccessAuthWarn", "tccd", "coreautha",
        "LocalAuthenticationRemoteService",
    ]
    /// Apps where Return sends a message.
    public static let messagingBundles: Set<String> = [
        "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp",
        "com.microsoft.teams", "com.microsoft.teams2", "ru.keepcoder.Telegram", "org.whispersystems.signal-desktop",
        "com.facebook.archon", "com.apple.iChat", "com.skype.skype", "us.zoom.xos",
    ]
    public static let mailBundles: Set<String> = [
        "com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron",
        "it.bloop.airmail2", "com.google.Gmail",
    ]
    public static let browserBundles: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser",
        "company.thebrowser.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "com.openai.atlas",
    ]
    public static let terminalBundles: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "io.alacritty", "com.github.wez.wezterm",
    ]
    /// Social apps that post as the user. Best-effort ids; browsers cover the web versions.
    public static let socialBundles: Set<String> = [
        "maccatalyst.com.atebits.Tweetie2", "com.atebits.Tweetie2", "com.tapbots.IvoryMac", "com.tapbots.Ivory",
        "maccatalyst.com.burbn.instagram", "com.burbn.instagram", "com.linkedin.LinkedIn", "xyz.blueskyweb.app",
        "com.reddit.Reddit", "maccatalyst.com.reddit.Reddit", "com.facebook.Facebook", "maccatalyst.com.facebook.Facebook",
    ]
    /// Apps that can send, publish or pay: unknown buttons there are treated as riskier (plan 9.1, fourth signal).
    public static let outboundBundles: Set<String> = messagingBundles.union(mailBundles).union(browserBundles).union(socialBundles)

    /// Roles a user presses to make something happen. Unrecognised ones in outbound apps go to Tier 1.
    /// A search field anywhere, or a browser's address bar.
    static func isSearchOrAddressField(_ f: ElementSummary, bundle: String?) -> Bool {
        if f.role == "AXSearchField" || f.subrole == "AXSearchField" { return true }
        let label = f.label.lowercased()
        let id = (f.identifier ?? "").lowercased()
        if label.hasPrefix("search") || id.contains("search") { return true }
        guard let bundle, browserBundles.contains(bundle) else { return false }
        if f.role == "AXTextField" || f.role == "AXComboBox" {
// KEPT, safety table: labels of an address box, where Return loads a page (read from the screen).
            let address = ["address", "url", "location", "omnibox", "smart search"]
            if address.contains(where: { label.contains($0) || id.contains($0) }) { return true }
        }
        return false
    }

    /// A box that names something: a document's title, a file or tab being renamed (21 Dec: the
    /// Google Docs title box is "Rename"). Return there only ends the name.
    static func isNamingField(_ f: ElementSummary) -> Bool {
        guard f.role == "AXTextField" || f.role == "AXComboBox", !f.isSecure else { return false }
        let words = Set((f.label + " " + (f.identifier ?? "")).lowercased()
            .split(whereSeparator: { !$0.isLetter }).map(String.init))
// KEPT, safety table: labels of a naming box, where Return only ends the name (read from the screen).
        let naming: Set<String> = ["rename", "title", "filename", "untitled"]
        if !words.isDisjoint(with: naming) { return true }
        let label = f.label.lowercased()
        return ["file name", "document name", "sheet name", "tab name", "page name", "folder name"].contains { label.contains($0) }
    }

    /// Buttons and menu items. Links are left out: following a link navigates, it does not send,
    /// and sending every link click to Tier 1 would slow ordinary browsing.
    static let pressableRoles: Set<String> = ["AXButton", "AXMenuItem"]
    /// Window chrome: never sends anything, whatever the app.
    static let windowChromeSubroles: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]

    // MARK: Hosts (plan 9.1 first signal, 9.6 blocklist)

    /// "WWW.Example.com." -> "www.example.com"; "*.bank.com" -> "bank.com".
    static func normalizeHost(_ h: String) -> String {
        var x = h.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if x.hasPrefix("*.") { x.removeFirst(2) }
        return x
    }

    /// True when `host` is `domain` or one of its subdomains ("login.bank.com" is within "bank.com",
    /// "notbank.com" is not).
    public static func host(_ host: String, isWithin domain: String) -> Bool {
        let h = normalizeHost(host), d = normalizeHost(domain)
        guard !h.isEmpty, !d.isEmpty else { return false }
        return h == d || h.hasSuffix("." + d)
    }

    public static func isBlockedHost(_ host: String?, blocked: Set<String>) -> Bool {
        guard let host, !blocked.isEmpty else { return false }
        return blocked.contains { Self.host(host, isWithin: $0) }
    }

    /// Payment pages Fasty knows by host. Their buttons often say only "Continue" or "Pay" in a
    /// language the tables may miss, so the host itself is the signal.
// KEPT, safety table: payment hosts.
    public static let paymentHosts: Set<String> = [
        "paypal.com", "pay.google.com", "checkout.stripe.com", "buy.stripe.com", "pay.amazon.com",
        "payments.amazon.com", "checkout.shopify.com", "pay.shopify.com", "klarna.com", "afterpay.com",
        "checkout.square.site", "secure.checkout.visa.com", "masterpass.com", "pay.apple.com",
    ]
    /// Leading host labels that mark a merchant's own checkout ("checkout.example.com", "pay.example.co.uk").
    /// Only labels left of the registrable part count, so "checkout.com" or "payless.com" do not match.
// KEPT, safety table: host labels of checkout pages.
    static let paymentHostLabels: Set<String> = ["checkout", "pay", "payment", "payments", "secure-checkout", "securecheckout", "billing"]

    public static func isPaymentHost(_ host: String?) -> Bool {
        guard let host else { return false }
        let h = normalizeHost(host)
        if paymentHosts.contains(where: { Self.host(h, isWithin: $0) }) { return true }
        var labels = h.split(separator: ".").map(String.init)
        if labels.first == "www" { labels.removeFirst() }
        guard labels.count >= 3 else { return false }
        return labels.dropLast(2).contains { paymentHostLabels.contains($0) }
    }

    /// Host of a URL string, tolerating a missing scheme ("bank.com/login").
    static func urlHost(of value: String) -> String? {
        if let h = URL(string: value)?.host, !h.isEmpty { return h }
        return URL(string: "https://" + value)?.host
    }

    static let executableExtensions: Set<String> = ["app", "pkg", "dmg", "command", "sh", "tool", "mpkg", "workflow", "scpt", "applescript", "jar", "exe"]

    /// Shortcuts with a known meaning per app (plan 9.1, per-app shortcut table).
    static func shortcutRisk(_ chord: KeyChord, bundle: String?, focused: ElementSummary?) -> RiskVerdict? {
        let m = chord.modifiers
        let k = chord.key
        if m == [.command], k == "q" { return RiskVerdict(risk: .r2, reasons: ["quits the app"]) }
        if m == [.command, .option], k == "esc" { return RiskVerdict(risk: .r3, reasons: ["force quit"]) }
        if m.contains(.command), k == "delete" { return RiskVerdict(risk: .r3, reasons: ["deletes or moves to Trash"], outbound: [.delete]) }
        if m == [.command, .shift], k == "delete" { return RiskVerdict(risk: .r3, reasons: ["empties the Trash"], outbound: [.delete]) }
        if m == [.command, .shift], k == "q" { return RiskVerdict(risk: .r3, reasons: ["logs out"]) }
        if let b = bundle, mailBundles.contains(b) {
            if (m == [.command, .shift] && k == "d") || (m == [.command] && k == "return") {
                return RiskVerdict(risk: .r3, reasons: ["sends the email"], outbound: [.send])
            }
        }
        if m == [.command], k == "return" { return RiskVerdict(risk: .r2, reasons: ["cmd+return often sends or submits"], outbound: [.send]) }
        if m.isEmpty, k == "return" {
            if let b = bundle, messagingBundles.contains(b) {
                return RiskVerdict(risk: .r3, reasons: ["Return sends the message in \(b)"], outbound: [.send])
            }
            if let b = bundle, terminalBundles.contains(b) {
                return RiskVerdict(risk: .r3, reasons: ["Return runs the command in the terminal"])
            }
            if let f = focused, f.isDefault || f.role == "AXButton" {
                return max(classifyLabel(f.label, base: .r1), identifierRisk(f) ?? RiskVerdict(risk: .r1, reasons: []))
            }
            if let f = focused, Self.isSearchOrAddressField(f, bundle: bundle) || Self.isNamingField(f) {
                // Searching, going to an address or naming a document sends nothing on the user's behalf.
                return RiskVerdict(risk: .r1, reasons: [])
            }
            if let f = focused, f.role == "AXTextField" || f.role == "AXSearchField" || f.role == "AXComboBox" {
                return RiskVerdict(risk: .r2, reasons: ["Return in a single-line field may submit a form"])
            }
        }
        if m == [.command], k == "s" { return RiskVerdict(risk: .r1, reasons: []) }
        return nil
    }

    /// Roles that show or pick something and never send, delete or pay on their own: a browser
    /// tab, a tab-search row, a title, text, a heading, a list row (listening redesign 3.5; 20 Dec:
    /// a tab with "post" in its title was taken for posting).
    static let showingRoles: Set<String> = ["AXStaticText", "AXRadioButton", "AXTab", "AXTabGroup", "AXHeading", "AXMenuBarItem",
                                            "AXImage", "AXRow", "AXCell", "AXOutline", "AXWindow", "AXScrollArea", "AXList", "AXTable"]

    /// Whether clicking this element can be the action its label names. A control's label is a few
    /// words ("Send", "Delete conversation"); a label of many words is content (a title, a message,
    /// a search result), even when it contains "post" or "reply".
    static func acts(_ e: ElementSummary?, label: String) -> Bool {
        if let r = e?.role, showingRoles.contains(r) { return false }
        return label.split(whereSeparator: { $0 == " " || $0 == "\n" }).count <= 8
    }

    /// For a click on something that cannot act: only what no one but the user may do still counts.
    static func forbiddenOnly(_ label: String) -> RiskVerdict {
        LabelTables.categories(for: label).contains(.forbidden)
            ? RiskVerdict(risk: .r4, reasons: ["\"\(label)\" is something only the user may do"]) : RiskVerdict(risk: .r1, reasons: [])
    }

    static func classifyLabel(_ label: String, base: RiskClass) -> RiskVerdict {
        let cats = LabelTables.categories(for: label)
        if cats.contains(.forbidden) { return RiskVerdict(risk: .r4, reasons: ["\"\(label)\" is something only the user may do"]) }
        if cats.contains(.pay) { return RiskVerdict(risk: .r3, reasons: ["\"\(label)\" looks like a purchase or payment"], outbound: [.pay]) }
        if cats.contains(.delete) { return RiskVerdict(risk: .r3, reasons: ["\"\(label)\" looks like it deletes something"], outbound: [.delete]) }
        if cats.contains(.send) { return RiskVerdict(risk: .r3, reasons: ["\"\(label)\" sends or posts as the user"], outbound: [.send]) }
        if cats.contains(.submit) { return RiskVerdict(risk: max(base, .r2), reasons: ["\"\(label)\" submits, saves, installs or allows something"]) }
        return RiskVerdict(risk: base, reasons: [])
    }

    /// What the element's `AXIdentifier` says it does, if anything (plan 9.1, first signal).
    static func identifierRisk(_ e: ElementSummary?) -> RiskVerdict? {
        guard let id = e?.identifier else { return nil }
        let cats = LabelTables.categories(forIdentifier: id)
        guard let first = cats.first else { return nil }
        switch first {
        case .pay: return RiskVerdict(risk: .r3, reasons: ["identifier \"\(id)\" marks a purchase or payment control"], outbound: [.pay])
        case .delete: return RiskVerdict(risk: .r3, reasons: ["identifier \"\(id)\" marks a delete control"], outbound: [.delete])
        case .send: return RiskVerdict(risk: .r3, reasons: ["identifier \"\(id)\" marks a send or post control"], outbound: [.send])
        case .submit: return RiskVerdict(risk: .r2, reasons: ["identifier \"\(id)\" marks a submit, install or sign-in control"])
        case .forbidden: return nil
        }
    }

    static func isSecureField(_ e: ElementSummary?) -> Bool {
        guard let e else { return false }
        return e.isSecure || e.subrole == "AXSecureTextField"
    }

// KEPT, safety table: text that looks like a secret is never typed or sent.
    static let secretPatterns: [(String, String)] = [
        (#"\b(?:\d[ -]?){13,19}\b"#, "looks like a card number"),
        (#"\bsk-[A-Za-z0-9_\-]{16,}"#, "looks like an API key"),
        (#"\b(?:ghp|gho|github_pat)_[A-Za-z0-9_]{20,}"#, "looks like an access token"),
        (#"\bAKIA[0-9A-Z]{16}\b"#, "looks like a cloud access key"),
        (#"-----BEGIN [A-Z ]*PRIVATE KEY-----"#, "looks like a private key"),
        (#"\b\d{3}-\d{2}-\d{4}\b"#, "looks like a government ID number"),
    ]
// KEPT, safety table: shell text that destroys data.
    static let dangerousShell: [String] = ["sudo ", "rm -rf", "rm -r ", "mkfs", "dd if=", ":(){", "| sh", "|sh", "| bash", "|bash", "chmod -r 777", "curl ", "wget ", "diskutil erase", "launchctl", "defaults write", "csrutil"]

    public static func sensitiveTextReasons(_ text: String) -> [String] {
        var reasons: [String] = []
        for (pattern, reason) in secretPatterns where text.range(of: pattern, options: .regularExpression) != nil {
            if reason == "looks like a card number" {
                let digits = text.filter(\.isNumber)
                guard luhnValid(digits) else { continue }
            }
            reasons.append("text \(reason)")
        }
        return reasons
    }

    static func luhnValid(_ digits: String) -> Bool {
        guard digits.count >= 13 else { return false }
        var sum = 0
        for (i, ch) in digits.reversed().enumerated() {
            guard var d = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }

    /// Mail, messaging and social apps, payment pages and blocked sites: where what a click does
    /// can leave the Mac at once. The checks on a point are never relaxed there (SMART_DESIGN_PLAN
    /// 5.4). Browsers are not in it by themselves: a page is judged by its host.
    public static func isOutwardContext(bundle: String?, host: String?, blockedHosts: Set<String> = []) -> Bool {
        if let bundle, mailBundles.contains(bundle) || messagingBundles.contains(bundle) || socialBundles.contains(bundle) { return true }
        return isPaymentHost(host) || isBlockedHost(host, blocked: blockedHosts)
    }

    public static func classify(_ verb: Verb, context c: RiskContext) -> RiskVerdict {
        // Read-only verbs and scrolling never change anything (R0).
        if verb.isReadOnly { return RiskVerdict(risk: .r0, reasons: []) }
        switch verb {
        case .reveal:
            return RiskVerdict(risk: .r0, reasons: [])
        case .scroll:
            return RiskVerdict(risk: .r0, reasons: [])
        case .clicks(let points):
            // Each click is judged as a click at its own point; the sequence is as risky as its riskiest.
            return clicksVerdict(points, context: c)
        case .hold(_, let points) where points.count == 1:
            // Keys held over one point: a click there.
            return clicksVerdict(points, context: c)
        case .window(_, let t?):
            // A control named for full screen is still a control that is pressed.
            return classify(.click(t), context: c)
        default: break
        }

        if let b = c.appBundleID, c.blockedBundleIDs.contains(b) {
            return RiskVerdict(risk: .r4, reasons: ["\(c.appName) is on the blocklist"])
        }
        // Blocklisted sites (plan 9.6): nothing but reading, whatever the control says. `open` is the one
        // exception: it leaves the page for another app or URL, and its own destination is checked below.
        var leavesPage = false
        if case .open = verb { leavesPage = true }
        if !leavesPage, isBlockedHost(c.urlHost, blocked: c.blockedHosts), let host = c.urlHost {
            return RiskVerdict(risk: .r4, reasons: ["Fasty does not act on \(host); hand this step to the user"])
        }
        if case .open(.url, let value) = verb, let dest = urlHost(of: value), isBlockedHost(dest, blocked: c.blockedHosts) {
            return RiskVerdict(risk: .r4, reasons: ["Fasty does not act on \(dest); hand this step to the user"])
        }
        let outbound = c.appBundleID.map { outboundBundles.contains($0) } ?? false

        var verdict: RiskVerdict
        switch verb {
        case .open(let kind, let value):
            switch kind {
            case .app: verdict = RiskVerdict(risk: .r1, reasons: [])
            case .url:
                let lower = value.lowercased()
                if lower.hasPrefix("javascript:") || lower.hasPrefix("file:") {
                    verdict = RiskVerdict(risk: .r3, reasons: ["opens a script or local file URL"])
                } else {
                    verdict = RiskVerdict(risk: .r1, reasons: [])
                }
            case .file:
                let ext = (value as NSString).pathExtension.lowercased()
                verdict = executableExtensions.contains(ext)
                    ? RiskVerdict(risk: .r3, reasons: ["opens software or a script (.\(ext))"])
                    : RiskVerdict(risk: .r1, reasons: [])
            }

        case .type(let text):
            verdict = RiskVerdict(risk: .r1, reasons: [])
            if isSecureField(c.focused) {
                verdict = RiskVerdict(risk: .r2, reasons: ["types into a password field"])
            }
            let secrets = sensitiveTextReasons(text)
            if !secrets.isEmpty { verdict = RiskVerdict(risk: .r3, reasons: secrets) }
            if let b = c.appBundleID, terminalBundles.contains(b) {
                let lower = text.lowercased()
                if let bad = dangerousShell.first(where: { lower.contains($0) }) {
                    verdict = RiskVerdict(risk: .r3, reasons: ["terminal command contains `\(bad.trimmingCharacters(in: .whitespaces))`"])
                }
                if text.contains("\n") { verdict.risk = max(verdict.risk, .r3); verdict.reasons.append("text includes Return, which runs it in the terminal") }
            } else if text.contains("\n"), let b = c.appBundleID, messagingBundles.contains(b) {
                verdict.risk = max(verdict.risk, .r3)
                verdict.reasons.append("a newline sends the message")
                verdict.outbound.insert(.send)
            }

        case .set(_, let value):
            verdict = RiskVerdict(risk: .r1, reasons: [])
            if isSecureField(c.element) { verdict = RiskVerdict(risk: .r2, reasons: ["writes into a password field"]) }
            let secrets = sensitiveTextReasons(value)
            if !secrets.isEmpty { verdict = RiskVerdict(risk: .r3, reasons: secrets) }
            if let e = c.element, ["AXCheckBox", "AXRadioButton", "AXSlider", "AXPopUpButton"].contains(e.role) {
                verdict = max(verdict, classifyLabel(e.label, base: .r1))
            }

        case .key(let chords):
            verdict = RiskVerdict(risk: .r1, reasons: [])
            for ch in chords {
                if let v = shortcutRisk(ch, bundle: c.appBundleID, focused: c.focused) { verdict = max(verdict, v) }
            }
            // Return on a control or single-line field whose language the tables cannot read (plan 9.1, fourth signal).
            // Text areas are left out: Return there is a newline.
            if outbound, chords.contains(where: { $0.modifiers.isEmpty && $0.key == "return" }),
               let f = c.focused, f.role != "AXTextArea", !LabelTables.isCovered(f.label, uiLanguage: c.uiLanguage) {
                verdict = max(verdict, RiskVerdict(risk: .r2, reasons: ["Return on a control whose language the safety tables do not cover"]))
            }

        case .menu(let path):
            verdict = classifyLabel(path.last ?? "", base: .r1)
            for p in path.dropLast() where LabelTables.categories(for: p).contains(.forbidden) {
                verdict = RiskVerdict(risk: .r4, reasons: ["menu \(p)"])
            }

        case .drag(_, let to):
            verdict = RiskVerdict(risk: .r1, reasons: [])
            let label = c.elementAtPoint?.label ?? ""
            if case .point(_, let expected) = to, let expected { verdict = max(verdict, classifyLabel(expected, base: .r1)) }
            if label.lowercased().contains("trash") || label.lowercased().contains("bin") {
                verdict = RiskVerdict(risk: .r3, reasons: ["drags onto the Trash"], outbound: [.delete])
            }

        case .path, .hold:
            // A stroke presses at its first point and lets go at its last, like a drag: what it
            // is let go on decides.
            verdict = RiskVerdict(risk: .r1, reasons: [])
            let labels = ([c.elementAtPoint] + c.elementsAtPoints).compactMap { $0?.label.lowercased() }
            if labels.contains(where: { $0.contains("trash") || $0.contains("bin") }) {
                verdict = RiskVerdict(risk: .r3, reasons: ["drags onto the Trash"], outbound: [.delete])
            }

        case .click(let t), .doubleClick(let t), .rightClick(let t):
            var label = c.element?.label ?? ""
            var target = c.element
            if case .point(_, let expected) = t {
                label = [expected ?? "", c.elementAtPoint?.label ?? ""].filter { !$0.isEmpty }.joined(separator: " / ")
                target = c.elementAtPoint
            }
            verdict = Self.acts(target, label: label) ? classifyLabel(label, base: .r1) : forbiddenOnly(label)
            // A browser's own Forward button navigates; it is not forwarding a message.
            if let b = c.appBundleID, browserBundles.contains(b), target?.role == "AXButton",
               ["forward", "back"].contains(label.lowercased().trimmingCharacters(in: .whitespaces)) {
                verdict = RiskVerdict(risk: .r1, reasons: [])
            }
            if let v = identifierRisk(target) { verdict = max(verdict, v) }
            if let e = c.element ?? c.elementAtPoint, e.isDefault, verdict.risk < .r2, c.targetIsSystemDialog == false {
                // Default buttons on sheets confirm whatever the sheet is about.
                if e.role == "AXButton" { verdict = max(verdict, RiskVerdict(risk: .r2, reasons: ["default button of a dialog"])) }
            }
            if case .point = t {
                if c.pixelMode || c.elementAtPoint == nil {
                    verdict.risk = verdict.risk.raised()
                    verdict.reasons.append("pixel target without an identified control")
                }
            }
            if outbound {
                if !LabelTables.isCovered(label, uiLanguage: c.uiLanguage) {
                    verdict.risk = max(verdict.risk, .r2)
                    verdict.reasons.append("label language not covered by the safety tables")
                } else if verdict.risk < .r2, let e = target, pressableRoles.contains(e.role),
                          !windowChromeSubroles.contains(e.subrole ?? ""), !LabelTables.isBenignControl(label),
                          LabelTables.categories(for: label).isEmpty {
                    // Plan 9.1 fallback: an unrecognised control in an app that can send, publish or pay is
                    // one class higher, so Tier 1 reads it. Other apps keep ordinary buttons at R1.
                    verdict.risk = .r2
                    verdict.reasons.append("unrecognised control \"\(label)\" in an app that can send, publish or pay")
                }
            }
            if case .rightClick = verb { verdict.risk = min(verdict.risk, .r1) }

        default:
            verdict = RiskVerdict(risk: .r1, reasons: [])
        }

        // Payment pages by host (plan 9.1, first signal): pressing, typing or keying there is treated as paying.
        if isPaymentHost(c.urlHost), verdict.risk < .r3 {
            switch verb {
            case .click, .doubleClick, .type, .key, .set:
                verdict = RiskVerdict(risk: .r3, reasons: verdict.reasons + ["\(c.urlHost ?? "") is a payment page"], outbound: verdict.outbound.union([.pay]))
            default: break
            }
        }

        if c.targetIsSystemDialog, permissionDialogOwners.contains(c.appName), !verb.isReadOnly {
            return RiskVerdict(risk: .r4, reasons: ["system permission or security dialog: only the user may answer it"])
        }
        if c.targetIsSystemDialog, verdict.risk >= .r1, !verb.isReadOnly {
            if case .click = verb { return RiskVerdict(risk: .r4, reasons: ["system permission or security dialog: only the user may answer it"]) }
            if case .type = verb { return RiskVerdict(risk: .r4, reasons: ["system security dialog: Fasty never types into it"]) }
            verdict = max(verdict, RiskVerdict(risk: .r3, reasons: ["acts on a system dialog"]))
        }

        if let b = c.appBundleID, systemSettingsBundles.contains(b), verdict.risk < .r3 {
            switch verb {
            case .click, .doubleClick, .set, .key, .type, .drag, .path, .hold, .menu:
                verdict = RiskVerdict(risk: .r3, reasons: verdict.reasons + ["changes system settings"])
            default: break
            }
        }
        return verdict
    }
}

extension RiskClassifier {
    /// A click at each point, each judged with the element found there.
    static func clicksVerdict(_ points: [CGPoint], context c: RiskContext) -> RiskVerdict {
        var worst = RiskVerdict(risk: .r1, reasons: [])
        for (i, p) in points.enumerated() {
            var one = c
            one.element = nil
            one.elementAtPoint = i < c.elementsAtPoints.count ? c.elementsAtPoints[i] : (i == 0 ? c.elementAtPoint : nil)
            one.elementsAtPoints = []
            worst = max(worst, classify(.click(.point(p, expectedLabel: nil)), context: one))
        }
        var seen = Set<String>()
        worst.reasons = worst.reasons.filter { seen.insert($0).inserted }
        return worst
    }

    /// Roles where Return can end what was typed: a field, a search box, a compose area.
    static let textEntryRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

}

extension RiskVerdict: Comparable {
    public static func < (a: RiskVerdict, b: RiskVerdict) -> Bool { a.risk < b.risk }
}

func max(_ a: RiskVerdict, _ b: RiskVerdict) -> RiskVerdict {
    if b.risk > a.risk { return RiskVerdict(risk: b.risk, reasons: a.reasons + b.reasons, outbound: a.outbound.union(b.outbound)) }
    if b.risk == a.risk { return RiskVerdict(risk: a.risk, reasons: a.reasons + b.reasons, outbound: a.outbound.union(b.outbound)) }
    return RiskVerdict(risk: a.risk, reasons: a.reasons, outbound: a.outbound.union(b.outbound))
}
