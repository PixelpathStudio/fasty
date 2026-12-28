import CoreGraphics
import FastyPlatform
import Foundation

/// One parsed line of the Fasty Command Language (plan 6.2).
public enum ParsedLine: Sendable, Equatable {
    case empty
    case header(ObservationID)
    case command(Verb)
    /// A line that does not parse. The message is written as a remediation instruction for the model.
    case error(String)
}

public struct ParsedItem: Sendable, Equatable {
    public let lineNumber: Int
    public let text: String
    public let kind: ParsedLine
}

/// Parses single lines. Total: every input produces a `ParsedLine`, never a partial command.
public enum FCLLineParser {
    public static let verbs = [
        "say", "click", "dclick", "rclick", "type", "key", "scroll", "reveal", "drag", "path", "hold", "clicks", "set", "menu",
        "window", "open", "read", "wait", "look", "spot", "circle", "box", "underline", "highlight", "cross", "write", "arrow", "pen", "picture", "axis", "node", "link", "value", "beat", "clear", "note", "ask", "done",
        "tick", "drop", "queue", "remember", "forget", "later", "remind", "notforme",
        "think", "readpage", "closetabs", "step", "skipstep",
    ]

    public static func parse(_ rawLine: String) -> ParsedLine {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { return .empty }
        let tokens: [Token]
        do {
            tokens = try tokenize(line)
        } catch let e as TokenizeError {
            return .error(e.message)
        } catch {
            return .error("could not read this line")
        }
        if tokens.isEmpty { return .empty }
        guard case .word(let first) = tokens[0] else {
            return .error("a line must start with a verb; valid verbs are \(verbs.joined(separator: ", "))")
        }
        let verb = first.lowercased()
        let args = Array(tokens.dropFirst())
        if verb == "on" {
            guard args.count == 1, case .word(let w) = args[0], let id = ObservationID(token: w) else {
                return .error("the header must be `on <observation id>`, for example `on o12`")
            }
            return .header(id)
        }
        do {
            return .command(try parseVerb(verb, args, rawRest: restAfterVerb(line)))
        } catch let e as ParseError {
            return .error(e.message)
        } catch {
            return .error("could not read this line")
        }
    }

    // MARK: - Tokens

    enum Token: Equatable {
        case word(String)
        case string(String)
    }

    struct TokenizeError: Error { let message: String }
    struct ParseError: Error { let message: String }

    static func tokenize(_ line: String) throws -> [Token] {
        var tokens: [Token] = []
        var i = line.startIndex
        while i < line.endIndex {
            let ch = line[i]
            if ch.isWhitespace { i = line.index(after: i); continue }
            if ch == "#" { break }
            if ch == "\"" || ch == "“" || ch == "”" {
                var s = ""
                var j = line.index(after: i)
                var closed = false
                while j < line.endIndex {
                    let c = line[j]
                    if c == "\\" {
                        let k = line.index(after: j)
                        guard k < line.endIndex else { break }
                        switch line[k] {
                        case "n": s.append("\n")
                        case "t": s.append("\t")
                        case "\"": s.append("\"")
                        case "\\": s.append("\\")
                        default: s.append("\\"); s.append(line[k])
                        }
                        j = line.index(after: k)
                        continue
                    }
                    if c == "\"" || c == "”" || c == "“" { closed = true; j = line.index(after: j); break }
                    s.append(c)
                    j = line.index(after: j)
                }
                guard closed else { throw TokenizeError(message: "unterminated string; close it with \"") }
                tokens.append(.string(s))
                i = j
                continue
            }
            var w = ""
            var j = i
            while j < line.endIndex, !line[j].isWhitespace, line[j] != "\"" {
                w.append(line[j])
                j = line.index(after: j)
            }
            tokens.append(.word(w))
            i = j
        }
        return tokens
    }

    static func restAfterVerb(_ line: String) -> String {
        guard let space = line.firstIndex(where: { $0.isWhitespace }) else { return "" }
        return String(line[space...]).trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Verbs

    static func parseVerb(_ verb: String, _ args: [Token], rawRest: String) throws -> Verb {
        switch verb {
        case "say": return .say(try text(args, rawRest, verb))
        case "ask":
            // ask "Which Alex?" "Alex Moreno" "Alex Chen": the first string is the question.
            let strings = args.compactMap { t -> String? in if case .string(let s) = t { return s } else { return nil } }
            if strings.count > 1, strings.count == args.count {
                return .ask(strings[0], options: Array(strings.dropFirst().prefix(6)))
            }
            return .ask(try text(args, rawRest, verb))
        case "done":
            // done "summary" · done gaps "summary" "what is missing" · done notmet "why".
            // The state is a word followed by a quoted text (or standing alone). A summary
            // written without quotes that merely begins with one of these words is a summary.
            var quotedNext = args.count == 1
            if args.count > 1, case .string = args[1] { quotedNext = true }
            guard quotedNext, let first = args.first, case .word(let w) = first, ["gaps", "notmet"].contains(w.lowercased()) else {
                return .done((try? text(args, rawRest, verb)) ?? "")
            }
            let strings = args.dropFirst().compactMap { t -> String? in if case .string(let s) = t { return s } else { return nil } }
            let rest = strings.isEmpty ? restAfterVerb(rawRest) : strings[0]
            if w.lowercased() == "notmet" {
                guard !rest.isEmpty else { throw ParseError(message: "`done notmet` says why: `done notmet \"the page would not open\"`") }
                return .done(rest, state: .notMet)
            }
            guard !rest.isEmpty else { throw ParseError(message: "`done gaps` says what was done and what is missing: `done gaps \"Wrote the summary.\" \"the third source would not open\"`") }
            return .done(rest, state: .gaps, gap: strings.count > 1 ? strings[1] : rest)
        case "notforme": return .notForMe
        case "think": return .think
        case "readpage":
            return try parseReadPage(args)
        case "closetabs":
            return try parseCloseTabs(args)
        case "step", "skipstep":
            guard let first = args.first, case .word(let w) = first, let n = Int(w), n > 0 else {
                throw ParseError(message: "`\(verb)` starts with the row's number: `\(verb) 2`")
            }
            let rest = args.dropFirst().map { tok -> String in
                switch tok { case .word(let w): w; case .string(let s): s }
            }.joined(separator: " ")
            if verb == "skipstep" {
                guard !rest.isEmpty else { throw ParseError(message: "`skipstep` needs the reason: `skipstep 2 \"the tool has no such shape\"`") }
                return .skipStep(n, rest)
            }
            guard rest.isEmpty else { throw ParseError(message: "`step 2` says the step in hand of row 2 is done, and nothing else: keep what you saw with `note`") }
            return .step(n)
        case "tick":
            // tick 2 · tick 2 f1 f3 · tick 2 f1 "totals.csv": the findings that show it, then what it made.
            guard let first = args.first, case .word(let w) = first, let n = Int(w), n > 0 else {
                throw ParseError(message: "`tick` starts with the row's number: `tick 2 f1`")
            }
            var evidence: [Int] = []
            var made: String?
            for tok in args.dropFirst() {
                switch tok {
                case .word(let w):
                    guard made == nil, w.lowercased().hasPrefix("f"), let k = Int(w.dropFirst()), k > 0 else {
                        throw ParseError(message: "`tick 2 f1 f3` names the findings that show the row is done; what the row made goes last, in quotes. Keep what you saw with `note` first")
                    }
                    evidence.append(k)
                case .string(let s):
                    guard made == nil else { throw ParseError(message: "`tick` takes one text: what the row made, by name. Keep what you saw with `note`, then name it: `tick 2 f4`") }
                    made = s
                }
            }
            return .tick(n, evidence: evidence, made: made)
        case "drop":
            guard let first = args.first, case .word(let w) = first, let n = Int(w), n > 0 else {
                throw ParseError(message: "`drop` starts with the row's number: `drop 2 \"…\"`")
            }
            let rest = args.dropFirst().map { tok -> String in
                switch tok { case .word(let w): w; case .string(let s): s }
            }.joined(separator: " ")
            if rest.isEmpty { throw ParseError(message: "`drop` needs the reason: `drop 2 \"the site was down\"`") }
            return .drop(n, rest)
        case "queue":
            guard args.count == 1, case .word(let w) = args[0], let n = Int(w), n > 0 else {
                throw ParseError(message: "`queue` takes the number of the user's addition: `queue 1`")
            }
            return .queue(n)
        case "type":
            return .type(try text(args, rawRest, verb))
        case "click", "dclick", "rclick":
            let (target, rest) = try targetWithLabel(args, verb)
            guard rest.isEmpty else { throw ParseError(message: "`\(verb)` takes one target, e.g. `\(verb) e12` or `\(verb) 640,312 \"Label\"`") }
            switch verb {
            case "click": return .click(target)
            case "dclick": return .doubleClick(target)
            default: return .rightClick(target)
            }
        case "key":
            guard !args.isEmpty else { throw ParseError(message: "`key` needs at least one chord, e.g. `key cmd+s` or `key tab`") }
            return .key(try args.map { tok -> KeyChord in
                guard case .word(let w) = tok else { throw ParseError(message: "write key chords without quotes, e.g. `key cmd+shift+t`") }
                return try chord(w)
            })
        case "scroll":
            let (target, rest) = try target(args, verb)
            guard let dirTok = rest.first, case .word(let d) = dirTok, let dir = ScrollDirection(rawValue: d.lowercased()) else {
                throw ParseError(message: "`scroll` needs a direction: `scroll e12 down 3`; directions are up, down, left, right")
            }
            var amount = 3
            if rest.count > 1 {
                guard case .word(let n) = rest[1], let v = Int(n), v > 0, v <= 50 else {
                    throw ParseError(message: "scroll amount must be a whole number from 1 to 50")
                }
                amount = v
            }
            return .scroll(target, dir, amount)
        case "reveal":
            return .reveal(try elementOnly(args, verb))
        case "read":
            // A finding of the task's own, by its number.
            if args.count == 1, case .word(let w) = args[0], w.lowercased().hasPrefix("f"), let n = Int(w.dropFirst()), n > 0 { return .readFound(n) }
            return .read(try elementOnly(args, verb))
        case "drag":
            guard let arrow = args.firstIndex(of: .word("->")) else {
                throw ParseError(message: "`drag` is written `drag <from> -> <to>`, e.g. `drag e3 -> 500,400`")
            }
            let (from, r1) = try target(Array(args[..<arrow]), verb)
            let (to, r2) = try target(Array(args[(arrow + 1)...]), verb)
            guard r1.isEmpty, r2.isEmpty else { throw ParseError(message: "`drag` takes exactly two targets") }
            return .drag(from, to)
        case "path":
            let points = try self.points(args, verb)
            guard points.count >= 2 else {
                throw ParseError(message: "`path` takes two or more points: `path 300,200 420,200 420,310`")
            }
            return .path(points)
        case "clicks":
            let points = try self.points(args, verb)
            guard points.count >= 2 else {
                throw ParseError(message: "`clicks` takes two or more points: `clicks 300,200 420,200`; one point is `click`")
            }
            return .clicks(points)
        case "hold":
            guard case .word(let keys)? = args.first, point(keys) == nil, !keys.hasSuffix(",") else {
                throw ParseError(message: "`hold` starts with the keys to hold, then the points: `hold shift 300,200 420,310`; with no keys use `path`")
            }
            var mods = Set<Modifier>()
            for k in keys.split(separator: "+") {
                guard let m = modifier(String(k)) else {
                    throw ParseError(message: "`hold` holds modifier keys only (cmd, ctrl, opt, shift, fn joined by +), not `\(k)`")
                }
                mods.insert(m)
            }
            guard !mods.isEmpty else { throw ParseError(message: "`hold` needs a key to hold: `hold shift 300,200 420,310`") }
            let points = try self.points(Array(args.dropFirst()), verb)
            guard !points.isEmpty else { throw ParseError(message: "`hold` needs a point: `hold shift 300,200 420,310`") }
            return .hold(mods, points)
        case "set":
            guard args.count == 2, case .word(let w) = args[0], let id = ElementID(token: w), case .string(let v) = args[1] else {
                throw ParseError(message: "`set` is written `set e7 \"new value\"`")
            }
            return .set(id, v)
        case "menu":
            let parts = splitMenuPath(args)
            guard !parts.isEmpty else { throw ParseError(message: "`menu` is written `menu \"File\" > \"Export…\"`") }
            return .menu(parts)
        case "window":
            return try parseWindow(args)
        case "open":
            guard args.count >= 2, case .word(let k) = args[0], let kind = OpenKind(rawValue: k.lowercased()) else {
                throw ParseError(message: "`open` is written `open app \"Notes\"`, `open url \"https://…\"` or `open file \"~/Documents/x.txt\"`")
            }
            let value = args.dropFirst().map { tok -> String in
                switch tok { case .word(let w): w; case .string(let s): s }
            }.joined(separator: " ")
            return .open(kind, value)
        case "wait":
            return try parseWait(args)
        case "look":
            return .look(try parseLook(args))
        case "spot":
            var parts: [StageTarget] = [], rest = args
            // Quoted words in the first place are words of the page; after a part they are its text.
            while parts.isEmpty ? !rest.isEmpty : isWord(rest.first) {
                let (t, more) = try stageTarget(rest, verb)
                parts.append(t)
                rest = more
            }
            guard !parts.isEmpty else { throw ParseError(message: "`spot` needs what stays clear: `spot e12 \"text\"`, several: `spot e12 e15`, or words of the page: `spot \"the words\"`") }
            return .stage(.spot(parts, try optionalText(rest)))
        case "circle", "box", "underline", "highlight", "cross", "write":
            let (t, more) = try stageTarget(args, verb)
            let (rest, tone) = try toned(more)
            let text = try optionalText(rest)
            if verb == "write", (text ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                throw ParseError(message: "`write` takes what it is written beside, then a few words: `write e12 \"text\"`")
            }
            return .stage(.mark(StageCommand.Mark(rawValue: verb)!, t, text, tone))
        case "arrow":
            let (from, more) = try stageTarget(args, verb)
            guard !more.isEmpty else { throw ParseError(message: "`arrow` goes from one part to another: `arrow e3 e9 \"text\"`") }
            let (to, last) = try stageTarget(more, verb)
            let (rest, tone) = try toned(last)
            return .stage(.arrow(from, to, try optionalText(rest), tone))
        case "picture":
            guard case .word(let w)? = args.first, let kind = StageIdea.Kind(rawValue: w.lowercased()) else {
                throw ParseError(message: "`picture` takes its kind, then its name: `picture flow \"name\"`; the kinds are " + StageIdea.Kind.allCases.map(\.rawValue).joined(separator: ", "))
            }
            return .stage(.picture(kind, try optionalText(Array(args.dropFirst()))))
        case "axis":
            guard (3...4).contains(args.count), case .word(let w) = args[0], let way = StageIdea.Axis.Way(rawValue: w.lowercased()) else {
                throw ParseError(message: "`axis` takes x or y, what its low and high ends are, then what it asks: `axis x \"low\" \"high\" \"name\"`")
            }
            let words = args.dropFirst().map { t in switch t { case .word(let s), .string(let s): s } }
            return .stage(.axis(.init(way, low: words[0], high: words[1], name: words.count > 2 ? words[2] : nil)))
        case "value":
            guard args.count >= 2, case .word(let name) = args[0], let number = number(args[1]) else {
                throw ParseError(message: "`value` takes a part's name, a number, its unit in quotes and the finding it is from: `value N1 12.5 \"unit\" f2`")
            }
            var unit: String?, finding: Int?
            for t in args.dropFirst(2) {
                switch t {
                case .string(let u): unit = u
                case .word(let w):
                    guard w.lowercased().hasPrefix("f"), let n = Int(w.dropFirst()) else { throw ParseError(message: "a value's source is a finding's number, like f2") }
                    finding = n
                }
            }
            return .stage(.value(name, number, unit: unit, finding: finding))
        case "pen":
            let p = try points(args, verb)
            guard p.count > 1 else { throw ParseError(message: "`pen` needs at least two points: `pen 100,200 140,230 180,210`") }
            return .stage(.pen(p))
        case "node":
            guard args.count >= 2, case .word(let name) = args[0], case .string(let text) = args[1],
                  !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ParseError(message: "`node` takes a short name of one word, then what the part says: `node N1 \"text\"`, with `in GROUP` after it when it belongs to a group")
            }
            var node = StageIdea.Node(name: name, text: text), rest = Array(args.dropFirst(2))
            while !rest.isEmpty {
                guard rest.count >= 2, case .word(let what) = rest[0] else {
                    throw ParseError(message: "after its text a `node` takes `in PLACE`, `as TONE` and `icon \"name\"`: `node N1 \"text\" in \"group\" as one`")
                }
                let said = switch rest[1] { case .word(let g), .string(let g): g }
                switch what.lowercased() {
                case "in": node.place = said
                case "as": node.tone = try tone(said)
                case "icon": node.icon = said
                default: throw ParseError(message: "after its text a `node` takes `in PLACE`, `as TONE` and `icon \"name\"`, not `\(what)`")
                }
                rest.removeFirst(2)
            }
            return .stage(.node(node))
        case "link":
            guard args.count >= 2, case .word(let from) = args[0], case .word(let to) = args[1] else {
                throw ParseError(message: "`link` takes the names of two parts: `link N1 N2 \"text\"`")
            }
            guard from != to else { throw ParseError(message: "`link` connects two different parts") }
            let (rest, tone) = try toned(Array(args.dropFirst(2)))
            return .stage(.link(.init(from: from, to: to, text: try optionalText(rest), tone: tone ?? .plain)))
        case "beat":
            guard let line = try optionalText(args), !line.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ParseError(message: "`beat` needs its line, in quotes: `beat \"…\"`")
            }
            return .stage(.beat(line))
        case "clear":
            return .stage(.clear)
        case "remember":
            guard args.count == 2, case .string(let k) = args[0], case .string(let v) = args[1],
                  !k.trimmingCharacters(in: .whitespaces).isEmpty, !v.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ParseError(message: "`remember` takes who or what, then what it means, both in quotes: `remember \"Sam\" \"Samira Khan\"`")
            }
            return .remember(key: k, value: v)
        case "forget":
            guard args.count == 1, case .string(let k) = args[0], !k.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ParseError(message: "`forget` takes what to forget in quotes: `forget \"Sam\"`")
            }
            return .forget(k)
        case "later", "remind":
            guard args.count == 2, case .string(let at) = args[0], case .string(let t) = args[1], Later.date(at) != nil,
                  !t.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ParseError(message: "`\(verb)` takes the time as \"YYYY-MM-DD HH:MM\" (local, 24-hour), then the text, both in quotes: `\(verb) \"2031-05-04 17:30\" \"…\"`")
            }
            return .later(at: at, text: t, remind: verb == "remind")
        case "note":
            guard args.count >= 2, case .word(let k) = args[0] else {
                throw ParseError(message: "`note` is written `note key \"value\"`")
            }
            let v = args.dropFirst().map { tok -> String in
                switch tok { case .word(let w): w; case .string(let s): s }
            }.joined(separator: " ")
            return .note(key: k, value: v)
        default:
            throw ParseError(message: "unknown verb `\(verb)`; valid verbs are \(verbs.joined(separator: ", "))")
        }
    }

    static func text(_ args: [Token], _ rawRest: String, _ verb: String) throws -> String {
        if args.count == 1, case .string(let s) = args[0] { return s }
        if case .string(let s)? = args.first, args.count > 1 {
            // Quoted text followed by more tokens: keep the quoted part only.
            return s
        }
        let rest = rawRest.trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { throw ParseError(message: "`\(verb)` needs text in quotes, e.g. `\(verb) \"…\"`") }
        return rest
    }

    static func optionalText(_ rest: [Token]) throws -> String? {
        if rest.isEmpty { return nil }
        if rest.count == 1, case .string(let s) = rest[0] { return s }
        throw ParseError(message: "put the text in quotes")
    }

    static func elementOnly(_ args: [Token], _ verb: String) throws -> ElementID {
        guard args.count == 1, case .word(let w) = args[0], let id = ElementID(token: w) else {
            throw ParseError(message: "`\(verb)` takes one element id, e.g. `\(verb) e12`")
        }
        return id
    }

    /// Parses a target at the start of `args`; returns it and the remaining tokens.
    static func target(_ args: [Token], _ verb: String) throws -> (Target, [Token]) {
        guard let first = args.first, case .word(let w) = first else {
            throw ParseError(message: "`\(verb)` needs a target: an element id like e12, or x,y coordinates")
        }
        if let id = ElementID(token: w) { return (.element(id), Array(args.dropFirst())) }
        if let p = point(w) { return (.point(p, expectedLabel: nil), Array(args.dropFirst())) }
        // "640," "312"
        if w.hasSuffix(","), args.count > 1, case .word(let y) = args[1], let p = point(w + y) {
            return (.point(p, expectedLabel: nil), Array(args.dropFirst(2)))
        }
        throw ParseError(message: "`\(w)` is not a target; use an element id like e12 or coordinates like 640,312")
    }

    /// What a mark is on: a target of the look, or the name of a part of the drawn idea.
    static func stageTarget(_ args: [Token], _ verb: String) throws -> (StageTarget, [Token]) {
        if case .string(let words)? = args.first, !words.trimmingCharacters(in: .whitespaces).isEmpty { return (.words(words), Array(args.dropFirst())) }
        if case .word(let w)? = args.first, ElementID(token: w) == nil, !w.contains(",") { return (.node(w), Array(args.dropFirst())) }
        let (t, rest) = try target(args, verb)
        return (.screen(t), rest)
    }

    private static func isWord(_ t: Token?) -> Bool {
        if case .word? = t { true } else { false }
    }

    private static func number(_ t: Token) -> Double? {
        let s = switch t { case .word(let w), .string(let w): w }
        return Double(s.replacingOccurrences(of: ",", with: ""))
    }

    private static func tone(_ s: String) throws -> StageTone {
        guard let t = StageTone(rawValue: s.lowercased()) else {
            throw ParseError(message: "a tone is one of " + StageTone.allCases.map(\.rawValue).joined(separator: ", "))
        }
        return t
    }

    /// `as TONE` at the end of a mark, and what stands before it.
    private static func toned(_ args: [Token]) throws -> ([Token], StageTone?) {
        guard args.count >= 2, case .word(let a) = args[args.count - 2], a.lowercased() == "as" else { return (args, nil) }
        let said = switch args[args.count - 1] { case .word(let w), .string(let w): w }
        return (Array(args.dropLast(2)), try tone(said))
    }

    static func targetWithLabel(_ args: [Token], _ verb: String, labelRequired: Bool = false) throws -> (Target, [Token]) {
        let (t, rest) = try target(args, verb)
        if case .point(let p, _) = t, case .string(let label)? = rest.first {
            return (.point(p, expectedLabel: label), Array(rest.dropFirst()))
        }
        return (t, rest)
    }

    static func point(_ s: String) -> CGPoint? {
        let parts = s.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]), x >= 0, y >= 0 else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// The most points one `path`, `hold` or `clicks` takes: a longer drawing is several strokes.
    public static let maxStrokePoints = 48

    /// The points of a stroke or a click sequence: coordinates only, each `x,y`.
    static func points(_ args: [Token], _ verb: String) throws -> [CGPoint] {
        var out: [CGPoint] = []
        var rest = args
        while !rest.isEmpty {
            let (t, more) = try target(rest, verb)
            guard case .point(let p, _) = t else {
                throw ParseError(message: "`\(verb)` takes points like 640,312, not element ids")
            }
            out.append(p)
            rest = more
        }
        guard out.count <= maxStrokePoints else {
            throw ParseError(message: "`\(verb)` takes at most \(maxStrokePoints) points; draw the rest as another `\(verb)`")
        }
        return out
    }

    static func modifier(_ m: String) -> Modifier? {
        switch m.lowercased() {
        case "cmd", "command", "⌘", "meta", "super": .command
        case "ctrl", "control", "⌃": .control
        case "opt", "option", "alt", "⌥": .option
        case "shift", "⇧": .shift
        case "fn", "function": .function
        default: nil
        }
    }

    static func chord(_ w: String) throws -> KeyChord {
        let parts = w.split(separator: "+").map { String($0) }
        guard let keyPart = parts.last, !keyPart.isEmpty else { throw ParseError(message: "empty key chord") }
        var mods = Set<Modifier>()
        for m in parts.dropLast() {
            guard let mod = modifier(m) else { throw ParseError(message: "unknown modifier `\(m)`; use cmd, ctrl, opt, shift or fn") }
            mods.insert(mod)
        }
        let key = try normalizeKey(keyPart)
        return KeyChord(modifiers: mods, key: key)
    }

    public static let namedKeys: Set<String> = [
        "return", "tab", "space", "delete", "forwarddelete", "esc", "left", "right", "up", "down",
        "home", "end", "pageup", "pagedown", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10",
        "f11", "f12", "help", "capslock",
    ]

    static func normalizeKey(_ raw: String) throws -> String {
        let k = raw.lowercased()
        let aliases: [String: String] = [
            "enter": "return", "ret": "return", "escape": "esc", "backspace": "delete", "del": "delete",
            "bksp": "delete", "fwddelete": "forwarddelete", "arrowleft": "left", "arrowright": "right",
            "arrowup": "up", "arrowdown": "down", "pgup": "pageup", "pgdn": "pagedown", "pgdown": "pagedown",
            "spacebar": "space", "←": "left", "→": "right", "↑": "up", "↓": "down",
        ]
        if let a = aliases[k] { return a }
        if namedKeys.contains(k) { return k }
        if raw.count == 1 { return raw.lowercased() }
        throw ParseError(message: "unknown key `\(raw)`; use a single character or one of \(namedKeys.sorted().joined(separator: ", "))")
    }

    static func splitMenuPath(_ args: [Token]) -> [String] {
        var parts: [String] = []
        var current: [String] = []
        for tok in args {
            switch tok {
            case .word(">"):
                if !current.isEmpty { parts.append(current.joined(separator: " ")); current = [] }
            case .word(let w):
                // Allow "File>Export" written without spaces.
                if w.contains(">") {
                    let pieces = w.split(separator: ">", omittingEmptySubsequences: false).map(String.init)
                    for (i, p) in pieces.enumerated() {
                        if !p.isEmpty { current.append(p) }
                        if i < pieces.count - 1, !current.isEmpty { parts.append(current.joined(separator: " ")); current = [] }
                    }
                } else {
                    current.append(w)
                }
            case .string(let s):
                current.append(s)
            }
        }
        if !current.isEmpty { parts.append(current.joined(separator: " ")) }
        return parts
    }

    /// The most pages one `readpage` opens and reads.
    public static let maxReadTargets = 6

    /// `readpage` · `readpage e12 e15 "https://…"` · `readpage 3` · `readpage p2 3`.
    /// With nothing: the page in the window. With links (element ids of this look) and
    /// addresses (in quotes): each is opened in a tab and read. A number alone: that piece of
    /// the page read last; `pK N`: piece N of page K of the reading done last.
    static func parseReadPage(_ args: [Token]) throws -> Verb {
        let shape = "`readpage` reads the page in the window; `readpage e12 e15 \"https://…\"` opens each link or address in a tab and reads them all; `readpage 3` gives piece 3 of the page read last, `readpage p2 3` piece 3 of page 2"
        if args.isEmpty { return .readPage([]) }
        func number(_ t: Token) -> Int? {
            if case .word(let w) = t, let n = Int(w), n > 0 { return n }
            return nil
        }
        func page(_ t: Token) -> Int? {
            if case .word(let w) = t, w.lowercased().hasPrefix("p"), let n = Int(w.dropFirst()), n > 0 { return n }
            return nil
        }
        if args.count == 1, let n = number(args[0]) { return .readPiece(page: 1, piece: n) }
        if args.count == 2, let k = page(args[0]), let n = number(args[1]) { return .readPiece(page: k, piece: n) }
        var targets: [ReadTarget] = []
        for tok in args {
            switch tok {
            case .word(let w):
                if let id = ElementID(token: w) {
                    targets.append(.link(id))
                } else if w.contains("://") {
                    targets.append(.address(w))
                } else {
                    throw ParseError(message: shape)
                }
            case .string(let s):
                let a = s.trimmingCharacters(in: .whitespaces)
                guard !a.isEmpty else { throw ParseError(message: shape) }
                targets.append(.address(a))
            }
        }
        guard targets.count <= maxReadTargets else {
            throw ParseError(message: "`readpage` reads at most \(maxReadTargets) pages at once; read the rest with another `readpage`")
        }
        return .readPage(targets)
    }

    /// `closetabs` · `closetabs t3` · `closetabs except "https://…" "a title"`.
    static func parseCloseTabs(_ args: [Token]) throws -> Verb {
        let shape = "`closetabs` closes the tabs Fasty opened: all of them, one task's with `closetabs t3`, and without some with `closetabs except \"https://…\"`"
        var rest = args[...]
        var task: Int?
        if case .word(let w)? = rest.first, w.lowercased().hasPrefix("t"), let n = Int(w.dropFirst()), n > 0 {
            task = n
            rest = rest.dropFirst()
        }
        guard !rest.isEmpty else { return .closeTabs(task: task, except: []) }
        guard case .word(let w)? = rest.first, w.lowercased() == "except" else { throw ParseError(message: shape) }
        let kept = rest.dropFirst().map { t in switch t { case .word(let s), .string(let s): s.trimmingCharacters(in: .whitespaces) } }
        guard !kept.isEmpty, !kept.contains("") else { throw ParseError(message: shape) }
        return .closeTabs(task: task, except: kept)
    }

    /// `window fullscreen [T]` · `window exitfullscreen [T]` · `window minimise` · `window restore`
    /// · `window zoom` · `window move X1,Y1 X2,Y2`: the one command that changes how the task's
    /// window is arranged (THIRD_RUN_PLAN L10).
    static func parseWindow(_ args: [Token]) throws -> Verb {
        let shape = "`window` says what the task's window does: `window fullscreen`, `window exitfullscreen`, `window minimise`, `window restore`, `window zoom` or `window move 0,30 720,900` (its top-left and bottom-right corners); a page's own full-screen control is named after it: `window fullscreen e12`"
        guard case .word(let w)? = args.first else { throw ParseError(message: shape) }
        let rest = Array(args.dropFirst())
        switch w.lowercased() {
        case "fullscreen", "exitfullscreen":
            let act: WindowAct = w.lowercased() == "fullscreen" ? .fullScreen : .exitFullScreen
            if rest.isEmpty { return .window(act, nil) }
            let (t, more) = try targetWithLabel(rest, "window")
            guard more.isEmpty else { throw ParseError(message: shape) }
            return .window(act, t)
        case "minimise" where rest.isEmpty, "minimize" where rest.isEmpty: return .window(.minimise, nil)
        case "restore" where rest.isEmpty: return .window(.restore, nil)
        case "zoom" where rest.isEmpty: return .window(.zoom, nil)
        case "move":
            let corners = try points(rest, "window move")
            guard corners.count == 2, corners[1].x - corners[0].x >= 100, corners[1].y - corners[0].y >= 80 else { throw ParseError(message: shape) }
            return .window(.move(CGRect(x: corners[0].x, y: corners[0].y, width: corners[1].x - corners[0].x, height: corners[1].y - corners[0].y)), nil)
        default:
            throw ParseError(message: shape)
        }
    }

    static func parseWait(_ args: [Token]) throws -> Verb {
        if args.count == 1, case .word(let w) = args[0], w.lowercased() == "change" { return .waitForChange }
        guard args.isEmpty else {
            throw ParseError(message: "`wait` returns when the window has gone still, `wait change` as soon as something in it changes (10 s at most); it takes nothing else")
        }
        return .wait
    }

    static func parseLook(_ args: [Token]) throws -> LookScope {
        if args.isEmpty { return .normal }
        guard case .word(let w) = args[0] else { throw ParseError(message: "`look` options are full, pixels, menubar, all, app \"Name\"") }
        switch w.lowercased() {
        case "full" where args.count == 1: return .full
        case "pixels" where args.count == 1: return .pixels
        case "menubar" where args.count == 1: return .menubar
        case "all" where args.count == 1: return .all
        case "app":
            guard args.count == 2 else { throw ParseError(message: "`look app \"Name\"`") }
            switch args[1] {
            case .string(let s), .word(let s): return .app(s)
            }
        default:
            throw ParseError(message: "`look` options are full, pixels, menubar, all, app \"Name\"")
        }
    }
}

/// Turns streamed `run` arguments into parsed lines as soon as each line is complete.
public struct FCLStreamParser: Sendable {
    private var decoder = ArgumentStreamDecoder()
    private var buffer = ""
    private var lineNumber = 0
    public private(set) var script = ""

    public init() {}

    /// Feed a raw arguments fragment (JSON). Returns the lines completed by it.
    public mutating func feedArguments(_ fragment: String) throws -> [ParsedItem] {
        let decoded = try decoder.feed(fragment)
        return feedText(decoded)
    }

    /// Feed already-decoded script text.
    public mutating func feedText(_ text: String) -> [ParsedItem] {
        guard !text.isEmpty else { return [] }
        script += text
        buffer += text
        var items: [ParsedItem] = []
        // "\r\n" is a single Character in Swift, so look for both.
        while let nl = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
            let line = String(buffer[..<nl])
            buffer = String(buffer[buffer.index(after: nl)...])
            items += make(line)
        }
        return items
    }

    /// Flush the final line once the arguments are complete.
    public mutating func finish() -> [ParsedItem] {
        guard !buffer.isEmpty else { return [] }
        let line = buffer
        buffer = ""
        return make(line)
    }

    public var argumentsComplete: Bool { decoder.isComplete }

    private mutating func make(_ line: String) -> [ParsedItem] {
        lineNumber += 1
        let clean = line.replacingOccurrences(of: "\r", with: "")
        let kind = FCLLineParser.parse(clean)
        guard case .command(.key(let chords)) = kind else { return [ParsedItem(lineNumber: lineNumber, text: clean, kind: kind)] }
        let steps = Self.keySteps(chords)
        guard steps.count > 1 else { return [ParsedItem(lineNumber: lineNumber, text: clean, kind: kind)] }
        return steps.map { ParsedItem(lineNumber: lineNumber, text: "key " + $0.map(\.description).joined(separator: " "), kind: .command(.key($0))) }
    }

    /// `key tab return` is two steps: Tab moves the focus, and what Return or Space then presses
    /// is read, and judged, only once it has the focus.
    static func keySteps(_ chords: [KeyChord]) -> [[KeyChord]] {
        var steps: [[KeyChord]] = [[]]
        var moved = false
        for c in chords {
            if moved, c.modifiers.isEmpty, ["return", "space"].contains(c.key) {
                steps.append([])
                moved = false
            }
            steps[steps.count - 1].append(c)
            if c.key == "tab", c.modifiers.isSubset(of: [.shift]) { moved = true }
        }
        return steps
    }

    /// Parse a whole script at once (tests, replay, bench).
    public static func parseScript(_ script: String) -> [ParsedItem] {
        var p = FCLStreamParser()
        return p.feedText(script) + p.finish()
    }
}
