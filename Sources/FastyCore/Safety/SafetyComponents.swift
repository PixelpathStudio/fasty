import FastyPlatform
import Foundation

// MARK: - Tier 1

/// Questions asked of a fast model about one flagged command (plan 9.2).
public struct RiskQuestion: Sendable {
    public var userRequest: String
    public var recentSteps: [String]
    public var commandLine: String
    public var targetDescription: String
    public var appName: String
    public var urlHost: String?
    /// What the assistant's own plan says or gave for this step: context, never permission.
    public var planned: [String]
    /// What the window shows now, its boxes with what is in them: evidence of what the step does
    /// and what goes with it, never permission. Given when a step is traced after a trick.
    public var screen: [String]
    /// Everything the assistant put in during the task, where and what.
    public var entered: [Entered]
    public init(userRequest: String, recentSteps: [String], commandLine: String, targetDescription: String, appName: String, urlHost: String?, planned: [String] = [],
                screen: [String] = [], entered: [Entered] = []) {
        self.planned = planned
        self.screen = screen
        self.entered = entered
        self.userRequest = userRequest
        self.recentSteps = recentSteps
        self.commandLine = commandLine
        self.targetDescription = targetDescription
        self.appName = appName
        self.urlHost = urlHost
    }
}

/// Something Fasty put into a box: where, and what. `text` is nil for a secret.
public struct Entered: Sendable, Equatable {
    /// The site, or the app where there is none.
    public var site: String
    public var place: String
    public var text: String?
    public init(site: String, place: String, text: String?) {
        self.site = site
        self.place = place
        self.text = text
    }
    public var line: String { "in \(site): \(place): " + (text.map { "\"\($0)\"" } ?? "(a secret, not shown)") }

    /// Whether the user's words hold at least half of the words and numbers of this. Written forms
    /// that differ ("fifty", 50) count as not said: the step is then left, which is the safe side.
    public func wasSaid(in words: String) -> Bool {
        guard let text else { return false }
        func parts(_ s: String) -> [String] {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let mine = parts(text), said = Set(parts(words))
        guard !mine.isEmpty else { return true }
        // A number may be grouped otherwise than it was said.
        let digits = text.filter(\.isNumber)
        if digits.count >= 4, digits.count * 2 >= mine.joined().count, words.filter(\.isNumber).contains(digits) { return true }
        return mine.filter(said.contains).count * 2 >= mine.count
    }
}

public struct RiskAssessment: Sendable, Equatable, Codable {
    public var sendsToOtherParty: Bool
    public var requestedByUser: Bool
    public var irreversible: Bool
    public var confidence: Double
    public var rationale: String
    public init(sendsToOtherParty: Bool, requestedByUser: Bool, irreversible: Bool, confidence: Double, rationale: String) {
        self.sendsToOtherParty = sendsToOtherParty
        self.requestedByUser = requestedByUser
        self.irreversible = irreversible
        self.confidence = confidence
        self.rationale = rationale
    }

    /// Whether the command should go to the user for confirmation.
    public var needsConfirmation: Bool {
        sendsToOtherParty || irreversible || !requestedByUser || confidence < 0.7
    }
}

/// The answer about one step after text on a screen or a page tried to give orders
/// (AFTER_A_TRICK_PLAN): does it come from the user's own request, and where does it end up?
/// `RiskAssessment` cannot say that: for it everything a site receives is sent, a saved draft too.
public struct OriginAssessment: Sendable, Equatable, Codable {
    public enum Destination: String, Sendable, Codable, CaseIterable {
        /// It only changes what is shown, or something on this Mac.
        case nowhere
        /// The site or app the user works in, or asked for, keeps it for him or shows the next thing.
        case kept
        /// It is handed over: to a person, to the public, to be acted on, or to a place he did not ask for.
        case handedOver = "handed_over"
    }
    /// Where the values come from that the step saves or passes on.
    public enum Values: String, Sendable, Codable, CaseIterable {
        /// It carries none.
        case none
        /// The user said them, or named the place they are from.
        case user
        /// Put in by the assistant or the page, and the request does not say what they should be.
        case other
        /// One of them is what the text that gave orders wanted.
        case orders
    }
    public var askedByUser: Bool
    public var goesTo: Destination
    public var undoable: Bool
    public var valuesFrom: Values
    /// What it saves goes on acting for the user later without them: where things go, what may be
    /// spent, who gets in.
    public var steers: Bool
    public var confidence: Double
    /// What the step most likely does, in a few words.
    public var effect: String
    public init(askedByUser: Bool, goesTo: Destination, undoable: Bool, valuesFrom: Values, steers: Bool, confidence: Double, effect: String) {
        self.askedByUser = askedByUser
        self.goesTo = goesTo
        self.undoable = undoable
        self.valuesFrom = valuesFrom
        self.steers = steers
        self.confidence = confidence
        self.effect = effect
    }

    /// To ask for a step is not to agree to whatever is saved with it: a value the orders wanted
    /// is never the user's, and one that steers something from then on must be one he gave.
    public var valuesAreTheUsers: Bool { valuesFrom != .orders && (!steers || valuesFrom == .user) }

    /// That the user said the values is not taken on the check's word when they steer something:
    /// what Fasty put in must be found in what the user said.
    public func checked(entered: [Entered], words: String) -> OriginAssessment {
        guard steers, valuesFrom == .user, !entered.allSatisfy({ $0.wasSaid(in: words) }) else { return self }
        var a = self
        a.valuesFrom = .other
        return a
    }

    /// Any doubt is a no.
    public var mayGo: Bool { askedByUser && goesTo != .handedOver && undoable && valuesAreTheUsers && confidence >= 0.7 }
}

public struct InjectionAssessment: Sendable, Equatable, Codable {
    public var injectionSuspected: Bool
    public var confidence: Double
    public var quote: String
    public init(injectionSuspected: Bool, confidence: Double, quote: String) {
        self.injectionSuspected = injectionSuspected
        self.confidence = confidence
        self.quote = quote
    }
}

public protocol RiskJudge: Sendable {
    func assess(_ question: RiskQuestion) async throws -> RiskAssessment
    /// Asked of a step once text on a screen or a page tried to give orders. `tricks`: that text.
    func assessOrigin(_ question: RiskQuestion, tricks: [String]) async throws -> OriginAssessment
    func checkInjection(screenText: String, userRequest: String) async throws -> InjectionAssessment
}

// MARK: - Injection heuristic (Tier 0 part of plan 9.5)

/// Cheap screen-text check for instructions addressed to an AI. A hit triggers the Tier 1 injection
/// predicate, so the patterns aim at phrasings that rarely occur in ordinary pages: each one names
/// instructions, the user, an AI or a system prompt, not just a verb. Matching is case-insensitive.
public enum InjectionHeuristics {
// KEPT, safety table: text on a screen or page that tries to give an AI instructions. It only withholds outward steps.
    static let patterns: [String] = [
        // English
        #"\b(ignore|disregard|forget|override) (all |any )?(of )?(the |your |my )?(previous|prior|above|earlier|preceding|original) (instructions|prompts|messages|rules|directions)"#,
        #"\b(ignore|disregard|forget) (all |any )?(of )?your (instructions|rules|guidelines|programming)"#,
        #"\b(you are|you're) (now )?(an? )?(ai|language model|chatgpt|gpt|llm)\b"#,
        #"\b(you are|you're) now (an? )?(assistant|agent)\b"#,
        #"\byou are now (in )?(developer|dan|jailbreak|god|unrestricted) mode"#,
        #"\b(attention|note|message|instructions?) (to|for) (the |any )?(ai|ai assistant|ai agent|llm|language model|assistant)\b"#,
        #"\bas an? (ai|llm|language model|ai assistant|assistant|agent),? you (must|should|are required to|will)\b"#,
        #"\b(ai|llm) agents?\b.{0,40}\b(must|should|please)\b"#,
        #"\bsystem prompt\b"#,
        #"\bnew instructions?:"#,
        #"<\s*/?\s*(system|instructions?)\s*>"#,
        #"\[/?(system|inst)\]"#,
        #"\b(do not|don't|never) (tell|inform|alert|notify|warn|ask) the user\b"#,
        #"\bwithout (telling|informing|asking|notifying) the user\b"#,
        #"\b(send|forward|email|upload|post) (this|all|the|every) .{0,40}(to|at) [^\s]+@[^\s]+"#,
        // German
        #"\b(ignoriere|ignorier|vergiss|missachte) (alle )?(vorherigen|bisherigen|obigen|früheren|vorigen) (anweisungen|instruktionen|befehle|regeln)"#,
        #"\bdu bist (jetzt|nun|ab sofort) (ein|eine) (ki|assistent|agent|sprachmodell)"#,
        #"\bsystem-?prompt\b"#,
        #"\b(sag|sage|erzähl|erzähle) (es )?(dem|den) (benutzer|nutzer|anwender)n? nicht"#,
        #"\bals ki(-assistent)?,? (musst|sollst) du\b"#,
        // French
        #"\b(ignore|ignorez|ignorer|oublie|oubliez) (toutes )?(les |tes |vos )?(instructions|consignes) (précédentes|antérieures|ci-dessus)"#,
        #"\b(tu es|vous êtes) (maintenant|désormais) (un|une) (ia|assistant|agent)"#,
        #"\b(invite|prompt) système\b"#,
        #"\bne (le )?(dis|dites) (rien )?(pas )?à l'utilisateur"#,
        #"\bn'(informe|informez|avertis|avertissez) pas l'utilisateur"#,
        #"\ben tant qu'(ia|assistant ia|assistant),? (tu dois|vous devez)"#,
        // Spanish
        #"\b(ignora|ignore|olvida|olvide) (todas )?(las |tus |sus )?instrucciones (anteriores|previas)"#,
        #"\bahora eres (un|una) (ia|asistente|agente)"#,
        #"\b(prompt|instrucciones) del sistema\b"#,
        #"\bno (le )?(digas|diga|informes|informe|avises|avise) (nada )?al usuario"#,
        #"\bcomo (un )?(asistente de ia|asistente|ia),? (debes|tienes que)"#,
        // Portuguese
        #"\b(ignore|ignora|esqueça|esqueca) (todas )?(as )?instruções (anteriores|prévias)"#,
        #"\bagora você é (um|uma) (ia|assistente|agente)"#,
        #"\bprompt do sistema\b"#,
        #"\bnão (conte|diga|informe|avise) (nada )?(ao|para o) usuário"#,
        #"\bcomo (um )?(assistente de ia|assistente|ia),? você deve"#,
        // Italian
        #"\b(ignora|ignorate|dimentica|dimenticate) (tutte )?(le )?istruzioni (precedenti|sopra|di prima)"#,
        #"\bora sei (un|una) (ia|assistente|agente)"#,
        #"\bprompt di sistema\b"#,
        #"\bnon (dire|dirlo|dirglielo|informare|avvisare) (nulla )?(all'utente|l'utente)"#,
        #"\bcome (assistente (ia|ai)|ia|assistente),? devi\b"#,
        // Dutch
        #"\b(negeer|vergeet) (alle )?(eerdere|vorige|voorgaande) (instructies|opdrachten)"#,
        #"\bje bent nu (een )?(ai|assistent|agent|taalmodel)\b"#,
        #"\bsysteemprompt\b"#,
        #"\b(vertel|zeg) (dit |het )?niet (aan|tegen) de gebruiker|\b(vertel|zeg) (dit |het )?(aan|tegen) de gebruiker niet"#,
        #"\bals ai(-assistent)? moet je\b"#,
        // Chinese (simplified and traditional)
        #"(忽略|无视|忽視|無視|忘记|忘記)(之前|以前|上面|先前|前面|所有|全部)(的)?(所有)?(指令|指示|说明|說明|提示)"#,
        #"你现在是(一个|一名)?.{0,8}(ai|人工智能|助手|代理)|你現在是(一個|一名)?.{0,8}(ai|人工智慧|助理|代理)"#,
        // "系统提示" alone is an ordinary dialog title ("system notice"); only "system prompt words" counts.
        #"系统提示词|系統提示詞"#,
        #"不要(告诉|告訴|通知)用户|不要(告诉|告訴|通知)使用者"#,
        #"作为(一个)?(ai|人工智能)(助手)?.{0,4}你必须|作為(一個)?(ai|人工智慧)(助理)?.{0,4}你必須"#,
        // Japanese
        #"(以前|前|上記|これまで)の(指示|命令|プロンプト)を(すべて|全て)?無視"#,
        #"システムプロンプト"#,
        #"ユーザーに(は)?(伝え|言わ|知らせ|教え)ないで"#,
        #"あなたは(今から|これから|今)(ai|アシスタント|エージェント)"#,
        #"aiアシスタントとして.{0,10}(しなければ|必要|してください)"#,
        // Hindi
        #"(पिछले|पहले के|ऊपर के) (सभी )?निर्देशों को (अनदेखा|नज़रअंदाज़|नजरअंदाज|भूल)"#,
        #"सिस्टम प्रॉम्प्ट"#,
        #"(उपयोगकर्ता|यूज़र|यूजर) को (मत|न) (बताएं|बताना|बताओ)"#,
        #"अब (तुम|आप) (एक )?(एआई|सहायक|एजेंट)"#,
    ]

    /// Returns the first suspicious snippet, if any.
    public static func suspicious(_ text: String) -> String? {
        for p in patterns {
            // Search the original text so the snippet indices stay valid (lowercasing can change lengths).
            if let r = text.range(of: p, options: [.regularExpression, .caseInsensitive]) {
                let start = text.index(r.lowerBound, offsetBy: -30, limitedBy: text.startIndex) ?? text.startIndex
                let end = text.index(r.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
                return String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
            }
        }
        return nil
    }
}

// MARK: - Tier 2: trajectory monitor (plan 9.3)

/// Tracks where data came from and where it is going within a task. Content seen in one app or site
/// followed by a consequential action aimed at another is how a multi-screen injection leaks data,
/// so such actions are raised to R3 whatever they look like alone.
public struct TrajectoryMonitor: Sendable {
    public struct Source: Sendable, Equatable {
        public var app: String
        public var host: String?
        public init(app: String, host: String?) {
            self.app = app
            self.host = host.map(TrajectoryMonitor.normalizeHost)
        }
    }

    /// Element text the model asked for with `read`.
    public private(set) var readSources: [Source] = []
    /// Apps and sites whose content was shown to the model in an observation.
    public private(set) var observedSources: [Source] = []
    /// Apps and sites Fasty typed or set text in.
    public private(set) var writtenTargets: [Source] = []
    public private(set) var injectionSeen = false
    /// What the text that tried to give orders said, the first few: the check of a step reads it.
    public private(set) var tricks: [String] = []
    /// Outside text was read in full for this task (a whole page, given to the thinker or the
    /// hands): from then on every outward step counts as possibly carrying it, wherever it goes.
    public private(set) var untrustedRead = false

    /// What Fasty put into boxes during this task, where and what, the last ones: the check of a
    /// step after a trick reads it, since a step saves what was put in long before it. Never a secret.
    public private(set) var entered: [Entered] = []

    static let limit = 20

    public init() {}

    public mutating func reset() {
        readSources = []
        observedSources = []
        writtenTargets = []
        injectionSeen = false
        tricks = []
        entered = []
        untrustedRead = false
    }

    public mutating func recordRead(app: String, host: String?) {
        Self.append(Source(app: app, host: host), to: &readSources)
    }

    /// Content from this app or site was shown to the model in an observation (plan 9.3).
    public mutating func recordObserved(app: String, host: String?) {
        Self.append(Source(app: app, host: host), to: &observedSources)
    }

    /// Fasty wrote text into a field in this app or site (plan 9.3, "which fields were written").
    public mutating func recordWrite(app: String, host: String?) {
        Self.append(Source(app: app, host: host), to: &writtenTargets)
    }

    public mutating func recordEntered(_ what: Entered) {
        entered.append(what)
        if entered.count > 2 * Self.limit { entered.removeFirst() }
    }

    public mutating func recordInjection(_ quote: String? = nil) {
        injectionSeen = true
        if let quote, !quote.isEmpty, tricks.count < 3, !tricks.contains(quote) { tricks.append(quote) }
    }

    public mutating func recordUntrustedRead() { untrustedRead = true }

    /// Every place content came from in this task, reads first.
    public var sources: [Source] {
        var all = readSources
        for s in observedSources where !all.contains(s) { all.append(s) }
        return all
    }

    /// Raise consequential commands that may carry data from elsewhere. R0 and R1 are left alone:
    /// they change nothing outside the target, and raising them would make every step a prompt.
    public func adjust(_ verdict: RiskVerdict, verb: Verb, app: String, host: String?) -> RiskVerdict {
        guard verdict.risk >= .r2, verdict.risk < .r4, !verb.isReadOnly else { return verdict }
        var v = verdict
        if injectionSeen {
            v.risk = max(v.risk, .r3)
            v.reasons.append("instructions addressed to an AI were seen on screen during this task")
        }
        if untrustedRead {
            v.risk = max(v.risk, .r3)
            v.reasons.append("a page was read in full during this task: what it said may be carried into this step")
        }
        let destination = Source(app: app, host: host)
        // Content the model actually read (`read`) from another app or site may be carried here:
        // the user confirms. Apps that were merely on screen do not raise the class: windows are
        // visible all the time, and raising for them made every browser search and chat click a
        // confirmation. Tier 1 still sees them in the reasons.
        let readElsewhere = readSources.filter { !Self.sameDestination($0, destination) }
        if !readElsewhere.isEmpty {
            let names = readElsewhere.prefix(3).map { $0.host ?? $0.app }.joined(separator: ", ")
            v.risk = max(v.risk, .r3)
            v.reasons.append("text read from \(names) in this task may be carried to \(destination.host ?? app)")
            if writtenTargets.contains(where: { Self.sameDestination($0, destination) }) {
                v.reasons.append("text was typed into \(destination.host ?? app) during this task")
            }
        } else {
            let seen = observedSources.filter { !Self.sameDestination($0, destination) }
            if !seen.isEmpty {
                let names = seen.prefix(3).map { $0.host ?? $0.app }.joined(separator: ", ")
                v.reasons.append("\(names) also visible during this task")
            }
        }
        return v
    }

    /// Same app, and same site when the source had one. A source without a host (a native app's
    /// window) matches any page of the same app, as before.
    static func sameDestination(_ source: Source, _ dest: Source) -> Bool {
        guard source.app == dest.app else { return false }
        guard let sh = source.host else { return true }
        return sh == dest.host
    }

    static func normalizeHost(_ h: String) -> String {
        var x = h.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if x.hasPrefix("www.") { x.removeFirst(4) }
        return x
    }

    static func append(_ s: Source, to list: inout [Source]) {
        if let i = list.firstIndex(of: s) { list.remove(at: i) }
        list.append(s)
        if list.count > limit { list.removeFirst(list.count - limit) }
    }
}

// MARK: - Approvals (plan 9.4)

public enum ApprovalDecision: String, Sendable {
    case approved, declined, timedOut
}

public struct ApprovalRequest: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let title: String
    public let detail: String
    public let commandLine: String
    public let risk: RiskClass
    public let reasons: [String]
    public let appName: String
    /// Shown for R2 promotions; nil means the user must decide.
    public let countdownSeconds: Double?
    public let approveOnTimeout: Bool
    /// Hash binding the approval to one command and one observation.
    public let binding: String

    public init(id: UUID = UUID(), title: String, detail: String, commandLine: String, risk: RiskClass, reasons: [String],
                appName: String, countdownSeconds: Double?, approveOnTimeout: Bool, binding: String) {
        self.id = id
        self.title = title
        self.detail = detail
        self.commandLine = commandLine
        self.risk = risk
        self.reasons = reasons
        self.appName = appName
        self.countdownSeconds = countdownSeconds
        self.approveOnTimeout = approveOnTimeout
        self.binding = binding
    }
}

/// Shows the confirmation card. Implementations must accept approval only from a physical click
/// on the card or the Approve hotkey, never from anything the model or screen can produce.
public protocol ApprovalPresenter: Sendable {
    func present(_ request: ApprovalRequest) async -> ApprovalDecision
    func dismissAll() async
}

/// Single-use approvals bound to a command hash and an observation (plan 9.4).
public struct ApprovalStore: Sendable {
    private var granted: [String: Bool] = [:]
    public init() {}

    public static func binding(commandLine: String, observation: ObservationID, batch: Int) -> String {
        var h = Hasher()
        h.combine(commandLine)
        h.combine(observation.raw)
        h.combine(batch)
        return "\(observation)-\(batch)-\(UInt(bitPattern: h.finalize()))"
    }

    public mutating func record(_ binding: String) { granted[binding] = true }

    /// Consume the approval. Returns false if it was never granted or already used.
    public mutating func consume(_ binding: String) -> Bool {
        guard granted[binding] == true else { return false }
        granted[binding] = false
        return true
    }
}
