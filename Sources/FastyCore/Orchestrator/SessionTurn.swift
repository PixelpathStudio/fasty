import CoreGraphics
import FastyPlatform
import Foundation

/// The owner's turn as the session takes it (THIRD_RUN_PLAN A, B, C): the conversation record,
/// routing by what the judge says the words are to the work in hand, the judge's answer that
/// follows a decision, the status answer, and the hold until the turn is finished.
extension Session {
    /// Where a piece of the owner's words went, by default or by the judge's reading. The piece
    /// itself is found in the task by its identity (`TaskRequest.piece`).
    enum Routing: Equatable {
        /// A task of their own.
        case started(UUID)
        /// An addition to a task.
        case added(UUID)
        /// More of the same turn, grown onto its task's request.
        case continued(UUID)
        /// The answer to the question a task had asked.
        case answered(UUID)
    }

    /// Words whose judge's answer is still on its way, and what became of them.
    struct RoutedWords {
        var piece: UtteranceID
        var request: TaskRequest
        var routing: Routing?
        var at: MonoInstant
        /// The task they went to holds its steps that cannot be undone for the answer, until it
        /// comes or `relationWaitSeconds` have passed (`turnHolds`).
        var holds = true
        /// A stop came after them. What the judge says of them may still take them out of a
        /// task or answer a question about the work; it starts nothing and sets nothing going.
        var stopped = false
        /// The judge has read them, and they stand. Kept only while words said before them in
        /// the turn wait for their reading: they are where they are because those are
        /// (`followOn`).
        var read = false
    }

    /// How long a not-undoable step waits for a judge's answer that is on its way, before the
    /// defaults stand for it too.
    static let relationWaitSeconds = 5.0
    /// The longest a voice that is heard holds a step with no words from it: counted from its
    /// last words, or from its start while it has brought none.
    static let turnStaleSeconds = 12.0
    /// The longest a voice that may be anyone's holds a step, however many words it brings,
    /// counted from its start or from the end of its last words that were for Fasty. A minute
    /// is longer than one request is spoken without a pause of `hardPause`; a television that
    /// talks on past it holds nothing more.
    static let unsureVoiceSeconds = 60.0
    /// The longest a turn the judge read as "more is coming" stays open while the owner's
    /// voice is quiet. The pauses inside one request of the owner's ran to about 5 s in his
    /// sessions; `hardPause` (2.5 s) ended those turns mid-request. 7 s clears the longest
    /// pause seen with 2 s to spare. What it costs when the judge is wrong: a `done` or an
    /// `ask` that comes up to 4.5 s later than on the default, while every other step runs.
    public static let moreComingSeconds = 7.0
    /// The longest a step that needs the whole turn waits for a second transcript that was
    /// asked for. The ten transcripts of the owner's last sessions took 0.7 to 2.3 s (median
    /// 1.35 s); 4 s covers the slowest with room, and past it the first words stand.
    public static let transcriptWaitSeconds = 4.0

    // MARK: - The conversation record

    /// The conversation so far, as the judge of the turn is given it. The hands and the planner
    /// read the same record with more room (`Dialogue.Reader`). Empty when nothing was said or
    /// done yet.
    public var dialogueText: String { dialogue.section(for: .judge) ?? "" }

    /// The record itself (tests).
    public var dialogueRecord: Dialogue { dialogue }

    /// The owner's words go into the record: this piece, in the entry of its turn. What was said
    /// before it in the turn is there already, as it was heard or as a better transcript has it.
    func heardWords(_ r: TaskRequest) {
        dialogue.heard(r.text, turn: r.turn, piece: r.piece)
    }

    /// The directive with its words named: words handed over with no utterance behind them (typed
    /// lines that skipped the pipeline, the bench) get an identity here, from the other end of
    /// the numbers.
    func named(_ d: Directive) -> Directive {
        switch d {
        case .task(var r) where r.piece == nil:
            r.piece = newPiece()
            return .task(r)
        case .answer(let text, let authority, let source, let heardAs, let verdictDue, nil, let turn):
            return .answer(text: text, authority: authority, source: source, heardAs: heardAs, verdictDue: verdictDue, piece: newPiece(), turn: turn)
        default:
            return d
        }
    }

    func newPiece() -> UtteranceID {
        ownPieces += 1
        return UtteranceID(UInt64.max - ownPieces)
    }

    /// A task ended, however it did: what it came to is in the record from here on.
    func noteEnded(_ id: UUID) {
        guard let t = tasks[id], t.status.isFinal, id != unseenID else { return }
        dialogue.ended(Self.outcome(of: t))
    }

    /// What a task came to, from the task itself: what was asked, how it ended, the full
    /// answer, its findings, what it produced and where, and any gap.
    static func outcome(of t: TaskItem) -> Dialogue.Outcome {
        var produced: [String] = []
        for row in t.liveRows where row.status == .done {
            if let p = row.produced, !p.isEmpty { produced.append(p) }
        }
        produced += t.result?.produced ?? []
        var seen = Set<String>()
        produced = produced.filter { seen.insert($0).inserted }
        return Dialogue.Outcome(task: t.id, label: t.label, asked: t.fullText, ended: t.endedAs,
                                answer: t.result?.summary ?? t.reason ?? "", findings: t.foundText(budget: 3000),
                                produced: produced, gap: t.result?.gap)
    }

    /// The record of a session that starts from a saved list: what its tasks asked and came to.
    func seedDialogue() {
        dialogue = Dialogue()
        for t in tasks.items.sorted(by: { $0.number < $1.number }) {
            dialogue.heard(t.fullText, turn: nil)
            if t.status.isFinal { dialogue.ended(Self.outcome(of: t)) }
        }
    }

    /// Where the task's work is now, for its result: the app, the window and the page its last
    /// look showed. It is what "that document" or "that page" means to whoever reads the record
    /// later.
    func whereNow(_ run: TaskRun) async -> [String] {
        guard let obs = await run.builder.last else { return [] }
        var at = "in \(obs.targetApp)"
        if let title = obs.windowTitle, !title.isEmpty { at += ", window \"\(ObservationRenderer.truncate(title, 80))\"" }
        if let page = lastPage(run, obs.targetPID ?? 0), let url = page.url, !url.isEmpty { at += ", at \(ObservationRenderer.truncate(url, 200))" }
        return ["last worked " + at]
    }

    // MARK: - Routing

    /// Words for the task model, routed by what they are to the work in hand (THIRD_RUN_PLAN B).
    /// The judge's reading decides when it is known. While it is not, the safe defaults stand:
    /// with a task working the words add to it, with none they are a request of their own;
    /// never a correction, and never dropped. Only a correction cancels work in flight.
    /// Which task the words go to is decided in one place (`whereTo`), whatever they are.
    func take(_ r: TaskRequest) async {
        heardWords(r)
        // The turn is open from the decision on: a task its words start or reach holds for its
        // end from its first step (`routed`).
        turnDecided(r)
        let relation = r.relation == .notForFasty ? nil : r.relation
        if let relation {
            await trace("turn.relation", ["relation": .string(relation.rawValue), "finished": r.finished.map(JSONValue.bool) ?? .null,
                                          "late": .bool(false), "working": .number(Double(placeable.count))])
        }
        var went: Routing?
        switch relation {
        case .question:
            await sayStatus(r.status)
        case .noRequestYet:
            // Said to Fasty, and nothing asked yet: no task. The rest of the turn is waited for.
            await trace("turn.noRequest", ["turn": r.turn.map { .number(Double($0.value)) } ?? .null])
        case .answers where answerTarget != nil:
            // Read as the answer to Fasty's question: it goes to the task that asked.
            went = await giveAnswer(r, to: await answering(r))
        case .newRequest:
            // A task of its own, also while another works: it starts beside it when a place is free.
            went = await addTask(r.asOwn, own: true)
        case .corrects, .adds, .answers, .notForFasty, nil:
            went = await addTask(r)
        }
        expectVerdict(r, went: went)
    }

    /// Words went to a task, and `piece` names them from here on. The task is one of the tasks
    /// of their turn: while that turn is decided and not finished, it holds what needs the
    /// whole turn. Called the moment the words reach the task, before any step of it can run.
    /// Every function that hands words on returns where they went: nothing about one piece is
    /// kept in the session while it waits, where the next piece would overwrite it.
    @discardableResult
    func routed(_ to: Routing, _ piece: UtteranceID, turn: TurnID?) -> Routing {
        wentTo.removeAll { $0.piece == piece }
        wentTo.append((piece, turn, to.task))
        if wentTo.count > 64 { wentTo.removeFirst(wentTo.count - 64) }
        if let turn, sentence?.decided == true, sentence?.turn == turn { sentence?.tasks.insert(to.task) }
        return to
    }

    /// The task a piece of the owner's words is a part of now.
    func taskOfPiece(_ piece: UtteranceID) -> UUID? {
        wentTo.last { $0.piece == piece && tasks[$0.task] != nil }?.task
    }

    /// The words of `r` are routed (`went`; nil: to no task). When the judge's answer for them
    /// is still on its way, what became of them is kept for it, and the task they went to holds
    /// its steps that cannot be undone until it comes (`turnHolds`).
    func expectVerdict(_ r: TaskRequest, went: Routing?) {
        expectTranscript(r)
        guard r.verdictDue, let piece = r.piece else { return }
        var kept = r
        kept.verdictDue = false
        kept.transcriptDue = false
        routedWords.append(RoutedWords(piece: piece, request: kept, routing: went, at: .now))
        if routedWords.count > 8 { routedWords.removeFirst(routedWords.count - 8) }
    }

    /// Where words go (THIRD_RUN_PLAN L4): the one decision for every path, the judge's early
    /// reading, its late one and the defaults. The candidates are the working tasks and the
    /// tasks that wait for the answer to their own question.
    /// - More of a turn already taken goes where that turn's newest words went.
    /// - With one candidate there is nothing to choose: words the judge read as about the work,
    ///   and any spoken words when that task works, are its. A task that only waits is not taken
    ///   to be meant by words nobody has read: they are a request of their own. So is a typed
    ///   line nobody has read, also when a task works: it starts beside it at once, and moves
    ///   to the work it was about when the judge says so (`judged`).
    /// - With several, one call that sees them all says which, or that the words are new work,
    ///   or that they stop something (`place`).
    /// `besides`: the task the words made on the default, which is no candidate for them.
    func whereTo(_ r: TaskRequest, besides own: UUID? = nil) async -> Placement {
        let about = r.relation == .adds || r.relation == .corrects
        // A request that names what it comes after waits for it, as its own task.
        guard about || r.source == .voice && r.after.isEmpty && !r.dependsOnPrevious else { return .new }
        if r.source == .voice, let turn = r.continues, let id = taskOfTurn(turn, besides: own), tasks[id]?.status.isFinal == false { return .task(id) }
        let working = placeable.filter { $0.id != own }, asking = tasks.asking.filter { $0.id != own }
        if working.isEmpty {
            guard about else { return .new }
            // Paused by "wait" to hear the change: what the judge read as about the work is that change.
            if let p = tasks.paused, p.pause == .halted, p.id != own { return .task(p.id) }
            guard let first = asking.first else { return .new }
            if asking.count == 1 { return .task(first.id) }
        } else if working.count == 1, asking.isEmpty {
            await trace("words.routed", ["to": "task", "why": .string(about ? "judge: " + (r.relation?.rawValue ?? "") : "one task"), "tasks": 1, "ms": 0, "prompt": .null])
            return .task(working[0].id)
        }
        return await place(r.text, turnText: r.turnText, among: working + asking)
    }

    /// Words reach the task they are for. More of the turn its request was said in grows the
    /// request; words nobody has read, given to a task that waits for an answer, are the answer;
    /// anything else is an addition or, as the judge read it, a correction.
    func deliver(_ r: TaskRequest, to id: UUID) async -> Routing? {
        if r.source == .voice, let turn = r.continues, turnOf[id] == turn, let to = await continueTurn(r, task: id) { return to }
        if r.relation == nil, r.authority == .strong, tasks.asking.contains(where: { $0.id == id }) { return await giveAnswer(r, to: id) }
        return await amend(r.text, authority: r.authority, source: r.source, target: id, newPart: r.relation != .corrects, turnText: r.turnText,
                           piece: r.piece, turn: r.turn)
    }

    /// What `whereTo` said of `r` is done: the words reach their task, or stop something.
    func carry(_ r: TaskRequest, _ to: Placement) async -> Routing? {
        switch to {
        case .task(let id): return await deliver(r, to: id)
        case .stop(let id): await stopTask(id)
        case .stopAll: await stop()
        case .new: return await addTask(r, own: true)
        }
        return nil
    }

    /// The task whose question an answer goes to: the question on screen, else the longest
    /// waiting of those set aside while other tasks work. "No, wait" is asked before those.
    var answerTarget: TaskItem? {
        if let t = tasks.openQuestion { return t }
        return tasks.paused?.pause == .halted ? nil : tasks.asking.first
    }

    /// The task that waits for the owner's answer to a question its hands asked.
    var askingTask: UUID? {
        guard let t = answerTarget, t.question?.kind == .model else { return nil }
        return t.id
    }

    /// Which of the asking tasks `r` answers: with several questions set aside and none on
    /// screen, the placing call names it.
    private func answering(_ r: TaskRequest) async -> UUID? {
        if tasks.openQuestion == nil, tasks.asking.count > 1,
           case .task(let id) = await place(r.text, turnText: r.turnText, among: tasks.asking) { return id }
        return answerTarget?.id
    }

    /// `r` is the answer to the question of task `id` (nil: whatever Fasty is asking). Words
    /// given to a question of the hands' can be taken back (`judged`).
    @discardableResult
    func giveAnswer(_ r: TaskRequest, to id: UUID?) async -> Routing? {
        var to: Routing?
        if let id, let piece = r.piece, tasks[id]?.question?.kind == .model { to = routed(.answered(id), piece, turn: r.turn) }
        let went = await answer(r.text, authority: r.authority, source: r.source, to: id, piece: r.piece, turn: r.turn)
        return to ?? went
    }

    // MARK: - The judge's answer after the decision

    /// The judge's answer for words that were already taken on the defaults (`Gate.verdict`).
    /// Always called, with no answer too (late past its budget, failed): then the defaults
    /// stand, and that is traced. Every routing taken on a default can be taken back, whatever
    /// it was (an addition, a part of a turn that went on, a task started on the words, an
    /// answer to Fasty's question), and a question about Fasty's work is always answered:
    /// - a correction: the words, delivered as an addition or a part, become a correction, and
    ///   the step on its way is not posted;
    /// - a question about Fasty's work: it is answered, and the words leave where they went;
    /// - a new request: the words leave the task they went to and become their own task;
    /// - nothing asked yet, or not said to Fasty: the words leave where they went.
    /// A task started on words that were no request leaves the list, also when it has acted:
    /// its steps cannot be undone here, and the trace and a line on screen say that it had.
    /// The words are named by `piece`, and what is undone is undone for that piece only: a task
    /// that has grown since keeps everything else it was asked. The same reading has the same
    /// effect whether it comes with the decision (`take`) or here.
    public func judged(piece: UtteranceID, turn: TurnID?, _ answer: GateAnswer?) async {
        defer { forgetRead() }
        guard let i = routedWords.lastIndex(where: { $0.piece == piece && !$0.read }) else {
            var applied = "nothing: the words are no longer in hand"
            if let answer, answer.forFasty != .no, answer.relation == .question {
                // Whatever became of the words, the question is answered.
                await sayStatus(answer.status)
                applied = "answered; the words are no longer in hand"
            }
            await trace("turn.relation", ["relation": answer?.relation.map { .string($0.rawValue) } ?? .null, "late": .bool(true), "applied": .string(applied)])
            return
        }
        var words = routedWords.remove(at: i)
        // A stop that came after the words has done what they could want.
        if !words.stopped, stage.shown != nil, answer?.explanation == .end || answer?.explanation == .goOn {
            let back = await takeBack(words, why: "they were about the explanation on the screen, and Fasty has done what they asked", idle: true)
            _ = await explanationReading(answer?.explanation)
            await trace("turn.relation", ["relation": .null, "late": .bool(true), "ms": .number((seconds(from: words.at, to: .now) * 1000).rounded()),
                                          "applied": .string("the explanation: \(answer?.explanation?.rawValue ?? ""); " + back.said)])
            return
        }
        _ = await explanationReading(answer?.explanation)
        let ms = (seconds(from: words.at, to: .now) * 1000).rounded()
        guard let answer else {
            await trace("turn.relation", ["relation": .null, "late": .bool(true), "ms": .number(ms), "applied": "defaults stand: the judge gave no answer"])
            return
        }
        if let f = answer.finished {
            if sentence?.decided == true, sentence?.turn == turn { sentence?.finished = f }
            else if !f, let id = words.routing?.task { reopenTurn(turn, for: id) }
        }
        // The words of a turn that was stopped: a reading that comes after the stop gives no work.
        let gives: Set<TurnRelation> = [.newRequest, .adds, .corrects, .answers]
        if words.stopped, let relation = answer.relation, answer.forFasty != .no, gives.contains(relation) {
            await trace("turn.relation", ["relation": .string(relation.rawValue), "late": .bool(true), "ms": .number(ms), "applied": "defaults stand: a stop came after the words"])
            return
        }
        var applied = "defaults stand"
        let notForFasty = answer.forFasty == .no && answer.relation == .notForFasty
        let relation: TurnRelation? = notForFasty ? .notForFasty : answer.relation == .notForFasty ? nil : answer.relation
        var again = words.request
        again.relation = relation
        switch (relation, words.routing) {
        case (.corrects, .added(let id)), (.corrects, .continued(let id)):
            applied = await correct(id, piece: piece, words: words.request.text) ? "the words became a correction" : "defaults stand: the task is no longer working"
        case (.adds, .answered), (.corrects, .answered):
            // About work in hand, and no answer. Which work is not known by that: the task that
            // asked, or another. They go where the same reading would have sent them at once.
            let back = await takeBack(words, why: "they are about work in hand, not the answer")
            applied = back.said
            guard back.left else { break }
            let went = await addTask(again)
            applied = back.said + "; " + (went == nil ? "they went to no task" : went?.task == words.routing?.task ? "they became more of its request" : "they went to another task")
        case (.adds, .started(let id)), (.corrects, .started(let id)):
            // A task of their own only on the default (a typed line, or words said while one
            // only waited). With other work in hand they move to it; the task they made goes.
            // Where to is known first: words that are new work after all stay where they are.
            // The task they made keeps holding its steps that cannot be undone meanwhile.
            words.at = .now
            words.holds = true
            routedWords.append(words)
            let to = await whereTo(again, besides: id)
            if let i = routedWords.lastIndex(where: { $0.piece == piece }) { words = routedWords.remove(at: i) }
            // A stop came while that was found out: as above.
            guard to != .new, !words.stopped else { break }
            let back = await takeBack(words, why: "they belong to another task of Fasty's", line: "those words were for another task")
            applied = back.said
            // Their own task is over: they were done there, or cancelled, and are done nowhere else.
            if back.left { _ = await carry(again, to) }
        case (.answers, .added(let id)), (.answers, .continued(let id)), (.answers, .started(let id)):
            guard let asking = await answering(again), asking != id else { break }
            let back = await takeBack(words, why: "they were the answer to another task's question")
            applied = back.said
            guard back.left else { break }
            applied += "; they answered the question"
            await giveAnswer(again, to: asking)
        case (.question, _):
            let back = await takeBack(words, why: "they were a question to Fasty about its work, which Fasty has answered")
            await sayStatus(answer.status)
            applied = "answered; " + back.said
        case (.newRequest, .added), (.newRequest, .continued), (.newRequest, .answered):
            let back = await takeBack(words, why: "they are a request of their own, and Fasty does it as a task of its own")
            applied = back.said
            guard back.left else { break }
            // What was said after them and followed them into that task goes on with them.
            let after = followers(of: words)
            let own = await addTask(again.asOwn, own: true)
            applied = back.said + "; they became a task of their own"
            if let from = words.routing?.task, let to = own?.task, to != from, await followOn(after, from: from, to: to) {
                applied += ", with what was said after them"
            }
        case (.noRequestYet, .some), (.notForFasty, _):
            applied = await takeBack(words, why: relation == .notForFasty ? "they were not said to Fasty" : "they asked for nothing", idle: relation == .noRequestYet).said
            if relation == .notForFasty { dialogue.forget(piece: piece) }
        default:
            break
        }
        // They stand where they are, for as long as the words they followed do.
        if let id = words.routing?.task, taskOfPiece(piece) == id,
           let turn = words.request.turn, routedWords.contains(where: { !$0.read && $0.request.turn == turn && $0.piece < piece }) {
            words.request.relation = relation
            words.read = true
            words.holds = false
            routedWords.append(words)
        }
        await trace("turn.relation", ["relation": relation.map { .string($0.rawValue) } ?? .null, "finished": answer.finished.map(JSONValue.bool) ?? .null,
                                      "late": .bool(true), "ms": .number(ms), "applied": .string(applied)])
    }

    /// The words of the same turn that came after `w` and went where they went only because `w`
    /// was there (`whereTo`: more of a turn goes where its newest words went).
    private func followers(of w: RoutedWords) -> [UtteranceID] {
        guard let turn = w.request.turn, let id = w.routing?.task else { return [] }
        return routedWords.filter { $0.request.turn == turn && $0.piece > w.piece && $0.routing == .continued(id) && !$0.stopped }
            .map(\.piece).sorted()
    }

    /// Those words leave `from` for `to`, in the order they were said. True: some went.
    private func followOn(_ pieces: [UtteranceID], from: UUID, to: UUID) async -> Bool {
        var went = false
        for piece in pieces {
            // Their own reading, or a stop, may have come meanwhile.
            guard let i = routedWords.lastIndex(where: { $0.piece == piece }), routedWords[i].routing == .continued(from), !routedWords[i].stopped,
                  tasks[to]?.status.isFinal == false else { continue }
            let w = routedWords[i]
            // Theirs from here on: a reading that comes while they are on their way finds them there.
            routedWords[i].routing = .continued(to)
            let back = await takeBack(w, why: "they go on with a request that another task of Fasty's does")
            guard back.left else {
                if let i = routedWords.lastIndex(where: { $0.piece == piece }) { routedWords[i].routing = w.routing }
                continue
            }
            _ = await deliver(w.request, to: to)
            went = true
        }
        return went
    }

    /// Words that were read are let go once nothing said before them in their turn waits.
    private func forgetRead() {
        let open = routedWords.filter { !$0.read }
        routedWords.removeAll { w in w.read && !open.contains { $0.request.turn == w.request.turn && $0.piece < w.piece } }
    }

    /// Words delivered as an addition are a correction: the hands are told at their next
    /// command, the step on its way is not posted, and a card for it goes. A task that is
    /// paused is told when it goes on. False: the task is over, or has nothing to go on with.
    private func correct(_ id: UUID, piece: UtteranceID, words: String) async -> Bool {
        guard let run = runs[id], run.running || run.live, let t = tasks[id], !t.status.isFinal else { return false }
        let widens = Self.widens(words, beyond: t.opening?.words ?? t.text)
        tasks.update(id) { t in
            if let n = t.amendments.firstIndex(where: { $0.piece == piece }) { t.amendments[n].kind = .corrects }
            if widens { t.widened(by: piece) }
        }
        if let i = run.pendingAmendments.lastIndex(where: { $0.piece == piece && $0.kind == .adds }) {
            // Not read yet: the words themselves arrive as the correction.
            run.pendingAmendments[i].kind = .corrects
        } else {
            run.pendingAmendments.append(Amendment(text: "harness: the user's newest words correct the task: \"\(ObservationRenderer.truncate(words, 300))\". What they replace is no longer wanted: do not go on with it. Check what already ran, then continue from the current screen with the correction.",
                                                   authority: t.rights, kind: .corrects, piece: piece))
        }
        if run.running { run.permit.revoke() }
        persist()
        if run.phase == .confirming { await deps.approvals.dismissAll() }
        return true
    }

    /// A routing taken on a default is taken back: the words, and only they, leave where they
    /// went. One place for every kind of routing. A task goes only when nothing else was asked
    /// of it. `said`: what was done, for the trace. `left`: the words are free to go somewhere
    /// else. They are not when the task they went to has ended: it had read them and did them
    /// (`wholeTurn`), or was cancelled with them. One that failed did not do them. `line`: what is said on screen when that task had already acted.
    private func takeBack(_ w: RoutedWords, why: String, line: String = "those words were not a request", idle: Bool = false) async -> (left: Bool, said: String) {
        guard let to = w.routing else { return (true, "the words had gone nowhere") }
        let id = to.task
        guard let t = tasks[id], !t.status.isFinal else { return (tasks[id]?.status == .failed, "the task they went to is over") }
        if case .answered = to {
            takeAnswerBack(id, piece: w.piece, words: w.request.text, why: why)
            return (true, "the words are no longer the task's answer")
        }
        if t.isAll(w.piece) { return (true, await dropStarted(id, why: why, line: line)) }
        var left: String?
        tasks.update(id) { left = $0.takeBack(piece: w.piece) }
        guard let left else { return (false, "the words had already left the task") }
        wentTo.removeAll { $0.piece == w.piece }
        // An app it took up once its hands had read these words may be theirs, and would keep
        // the task they now belong to waiting. One it took up before is its own.
        if let read = runs[id]?.readAt[w.piece] { leases.releaseApps(of: id, takenSince: read) }
        tellTakenOut(id, piece: w.piece, words: left, why: why, idle: idle)
        return (true, "the words left the task")
    }

    /// The hands of `id` learn that words they were given are no part of their task. Words
    /// they have not read yet are never delivered; words they have read, or will read as part
    /// of what was said after them, are taken back with their next results. Once they have read
    /// them, what they are writing may be the work these words ask for, which is not
    /// theirs: a step on its way is not posted, as for a correction. Words that asked for
    /// nothing (`idle`) have no such work, and stop nothing.
    private func tellTakenOut(_ id: UUID, piece: UtteranceID, words: String, why: String, idle: Bool) {
        if !takeFromResume(id, piece: piece), let run = runs[id] {
            let asked = tasks[id]?.fullText ?? ""
            run.logHeader = "USER: " + asked
            let had = run.pendingAmendments.count, read = run.readAt[piece] != nil
            run.pendingAmendments.removeAll { $0.piece == piece }
            if run.running || run.live, had == run.pendingAmendments.count || run.unread {
                let note = "harness: these words of the user's (\"\(ObservationRenderer.truncate(words, 200))\") are no part of this task: \(why). Do nothing for them. What the task asks now: \"\(ObservationRenderer.truncate(asked, 600))\"."
                if read, !idle, run.running, let t = tasks[id] {
                    run.pendingAmendments.append(Amendment(text: note, authority: t.rights, kind: .corrects))
                    run.permit.revoke()
                } else {
                    run.pendingNotes.append(note)
                }
            }
        }
        if let run = runs[id] { wordsLeft(run) }
        rowChanged[id] = ("rowUpdated", .now, nil)
        persist()
        emitTasks()
    }

    /// Words given to a task as the answer to its question were no answer: they leave its
    /// answers, the step on its way is not posted, and the hands are told. A task that had not
    /// gone on yet asks again as before.
    private func takeAnswerBack(_ id: UUID, piece: UtteranceID, words: String, why: String) {
        guard let t = tasks[id] else { return }
        tasks.update(id) { $0.answers.removeAll { $0.piece == piece } }
        wentTo.removeAll { $0.piece == piece }
        if !takeFromResume(id, piece: piece), let run = runs[id], run.running || run.live {
            run.pendingAmendments.append(Amendment(text: "harness: the words given to you as the user's answer (\"\(ObservationRenderer.truncate(words, 200))\") were not an answer to your question: \(why). Do nothing on the strength of them. Go on with what the request and the screen settle; if the task cannot go on without the answer, ask once more.",
                                                   authority: t.rights, kind: .corrects))
            if run.running { run.permit.revoke() }
        }
        persist()
    }

    /// A task leaves the list: nothing is left in it that was a request. What it already did
    /// cannot be undone here: when it had acted, the trace and a line on screen say so.
    private func dropStarted(_ id: UUID, why: String, line: String) async -> String {
        guard let t = tasks[id] else { return "the task is gone" }
        let run = runs[id]
        let steps = run?.actedSteps ?? 0
        run?.permit.revoke()
        if run?.phase == .confirming { await deps.approvals.dismissAll() }
        sentence?.tasks.remove(id)
        resumesDue.removeAll { $0.id == id }
        await trace("turn.takenBack", ["task": .string(t.label), "steps": .number(Double(steps)), "why": .string(why)])
        await removeQuietly(id)
        if steps > 0 { emit(.brief("Stopped: \(line). \(steps) step\(steps == 1 ? "" : "s") had already run.")) }
        if !working { setState(.idle, nil) }
        await startNext()
        return steps == 0 ? "the task started on the words left" : "the task started on the words left, after \(steps) step(s) that stay done"
    }

    // MARK: - The status answer (THIRD_RUN_PLAN C)

    /// A question about Fasty's work is answered with one sentence: the judge's, written from
    /// the conversation record and the tasks as they are; when it gave none, the harness's own
    /// line from the same task state. Said the way answers are said, written to the record.
    /// No task is touched: what runs keeps running, and nothing is done again.
    func sayStatus(_ sentence: String) async {
        let judged = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = judged.isEmpty ? statusLine() : judged
        dialogue.said(.status, text)
        await trace("status.answer", ["from": .string(judged.isEmpty ? "task state" : "judge"), "working": .number(Double(workingRuns.count))])
        emit(.answer(text))
    }

    /// What Fasty is doing, from the task list alone: each open task with what it does or waits
    /// for and since when, and how far it is; with none open, how the last one ended.
    func statusLine() -> String {
        let open = taskLines
        if !open.isEmpty { return open.joined(separator: " ") }
        if let last = tasks.lastFinished {
            return "Nothing is running. The last task (\(ObservationRenderer.truncate(last.text, 80))) ended: \(last.endedAs)."
        }
        return "Nothing is running, and nothing has been asked yet."
    }

    /// What each running task shows now, and since when: read for the status answer and for
    /// the judge's task lines.
    func noteShown() {
        for run in workingRuns {
            guard let t = tasks[run.id], t.status == .running else { continue }
            let now = t.now ?? ""
            if shownSince[run.id]?.text != now { shownSince[run.id] = (now, .now) }
        }
        for id in shownSince.keys where runs[id]?.working != true { shownSince[id] = nil }
    }

    /// One task as the judge and the status answer read it: what was asked, its state, what it
    /// is doing or waiting for and since when, and how far its rows are.
    func taskLine(_ t: TaskItem) -> String {
        var s = "\(t.label) [\(t.status.rawValue)] \(ObservationRenderer.truncate(t.fullText, 100))"
        if t.status == .running, let shown = shownSince[t.id], !shown.text.isEmpty {
            let secs = Int(seconds(from: shown.at, to: .now).rounded())
            s += " · now: \(ObservationRenderer.truncate(shown.text, 100))" + (secs >= 2 ? " (for \(secs) s)" : "")
        }
        if t.status == .waiting, let q = t.question { s += " · waiting for the user's answer to: \(ObservationRenderer.truncate(q.text, 80))" }
        if t.status == .paused, let why = t.reason { s += " · paused: \(ObservationRenderer.truncate(why, 80))" }
        if let p = t.progress { s += " · \(p)" }
        return s + "."
    }

    // MARK: - Until the turn is finished

    /// What the listening pipeline hears of a voice that may be the owner's
    /// (`PipelineAction.ownerVoice`). While it is heard his turn is not finished, and nothing
    /// that needs his whole turn is taken by any task (`turnHolds`). `voiceSince` is the start
    /// of the stretch of voice in hand: a breath shorter than the hard pause does not start it
    /// again. `voiceWordsAt` is when it last brought words.
    public func ownerVoice(_ v: OwnerVoice, now: MonoInstant = .now) {
        switch v {
        case .speaking(let sure):
            voiceSure = sure
            guard !ownerSpeaking else { return }
            ownerSpeaking = true
            voiceBeganAt = now
            if voiceSince == nil || ownerQuietSince.map({ seconds(from: $0, to: now) >= PauseTiming.today.hardPause }) ?? true {
                voiceSince = now
                voiceIsTail = false
            }
            quietBefore = ownerQuietSince
            ownerQuietSince = nil
        case .words:
            voiceWordsAt = now
        case .quiet:
            guard ownerSpeaking else { return }
            ownerSpeaking = false
            ownerQuietSince = now
        case .over:
            // It was not his, or nothing more comes of it: he has been quiet since before it.
            if ownerSpeaking { ownerQuietSince = quietBefore ?? now }
            ownerSpeaking = false
            voiceSince = nil
            voiceBeganAt = nil
        }
    }

    /// The owner's voice brings words that have not come yet: it is heard now, or it has just
    /// gone quiet and what it said is still being read. Bounded every way. While it is heard:
    /// `turnStaleSeconds` from its last words, so real speech holds however long it is. A voice
    /// that may be another's (not read yet, a reading in doubt, no voice profile) holds the
    /// same way, since it may be his, but no longer than `unsureVoiceSeconds` in all, so a
    /// television that talks on does not hold for ever. Once it is quiet its words are waited for no longer
    /// than the hard pause, however long he spoke (in the first drawing run a `done` was taken
    /// 0.1 s after he stopped speaking and 1 s before those words arrived). The end of a stretch
    /// whose words were already decided, shorter than the pause that ends an utterance, is their
    /// tail and brings no new ones.
    func voiceHolds(now: MonoInstant = .now) -> Bool {
        guard let since = voiceSince else { return false }
        /// Whether the voice still counts at `t`, while it is heard.
        func counts(at t: MonoInstant) -> Bool {
            seconds(from: max(since, voiceWordsAt ?? since), to: t) < Self.turnStaleSeconds
                && (voiceSure || seconds(from: since, to: t) < Self.unsureVoiceSeconds)
        }
        if ownerSpeaking { return counts(at: now) }
        guard let quiet = ownerQuietSince else { return false }
        if voiceIsTail, seconds(from: since, to: quiet) < PauseTiming.today.pause { return false }
        if !voiceSure, !counts(at: quiet) { return false }
        return seconds(from: quiet, to: now) < PauseTiming.today.hardPause
    }

    /// The Gate decided words of `r`'s turn are for Fasty: the turn stays open, decided, until
    /// it is finished. The tasks its words go to join it as they are routed (`routed`). A typed
    /// line and a released talk key are finished by definition; so is a turn the judge called
    /// complete once the owner's voice is quiet.
    func turnDecided(_ r: TaskRequest) {
        // A typed line is a finished turn by definition.
        guard r.source == .voice else { return }
        // The voice has brought these words: what is waited for is only what was heard after
        // they ended. A voice that went on past them may still be their tail.
        let end = r.spokenAt ?? .now
        if let began = voiceBeganAt, began > end {
            voiceSince = began
            voiceIsTail = false
        } else if ownerSpeaking {
            voiceSince = end
            voiceIsTail = true
        } else {
            voiceSince = nil
        }
        if r.finished == true, !ownerSpeaking {
            if sentence?.decided == true { sentence = nil }
            return
        }
        if var open = sentence, open.decided, open.turn == r.turn {
            // The same turn, grown.
            open.finished = r.finished
            open.decidedAt = .now
            sentence = open
            return
        }
        // An undecided sentence is another start's: it is not this turn's to replace.
        guard sentence == nil || sentence?.decided == true else { return }
        var open = OpenSentence(turn: r.turn, words: r.text, context: EarlyContext())
        open.decided = true
        open.decidedAt = .now
        open.finished = r.finished
        sentence = open
    }

    /// Whether the open, decided turn is finished now, and why.
    /// - The owner's voice is heard, or its words are still to come: not finished
    ///   (`voiceHolds`, with its bounds).
    /// - The judge called it complete and his voice is quiet: finished.
    /// - The judge said more is coming: the turn stays open until his next words (which make
    ///   it grow, or begin the next turn) or until his voice has been quiet for
    ///   `moreComingSeconds`, the explicit longer bound. It is counted from when the voice
    ///   stopped, so it cannot hold a task for ever.
    /// - The judge has not said: finished once his voice has been quiet for `hardPause`, the
    ///   safe default.
    func turnFinished(now: MonoInstant = .now) -> String? {
        guard let open = sentence, open.decided else { return "no open turn" }
        if voiceHolds(now: now) { return nil }
        if ownerSpeaking { return "a voice is heard past its bound (\(voiceSure ? "no words from it" : "not surely the owner's"))" }
        if open.finished == true { return "judge: complete" }
        // Quiet is counted from when the voice stopped. With no voice ever reported (words
        // handed over with no listening pipeline) there is no speech to wait out.
        guard let since = ownerQuietSince else { return "no voice was heard" }
        let quiet = seconds(from: since, to: now)
        if open.finished == false {
            return quiet >= Self.moreComingSeconds ? "more was expected; quiet for \(Int(Self.moreComingSeconds)) s" : nil
        }
        return quiet >= PauseTiming.today.hardPause ? "judge unknown; quiet for the hard pause" : nil
    }

    /// Closes the decided turn when it is finished. Read wherever its end matters.
    func settleTurn(now: MonoInstant = .now) {
        guard let open = sentence, open.decided, let why = turnFinished(now: now) else { return }
        sentence = nil
        let ms = open.decidedAt.map { (seconds(from: $0, to: now) * 1000).rounded() } ?? 0
        Task { await self.trace("turn.finished", ["why": .string(why), "ms": .number(ms), "judge": open.finished.map(JSONValue.bool) ?? .null]) }
    }

    /// A turn is decided and not finished (tests and the bench).
    public var turnOpen: Bool {
        settleTurn()
        return sentence?.decided == true
    }

    /// The judge said, after the decision, that more of the turn is coming, and the turn was
    /// already closed on the safe default: it is open again for the task its words went to,
    /// under the same bound (`turnFinished`).
    func reopenTurn(_ turn: TurnID?, for id: UUID) {
        guard sentence == nil, runs[id]?.working == true, ownerSpeaking || ownerQuietSince != nil else { return }
        var open = OpenSentence(turn: turn, words: "", context: EarlyContext())
        open.decided = true
        open.decidedAt = .now
        open.finished = false
        open.tasks = [id]
        sentence = open
        settleTurn()
    }

    // MARK: - The whole turn, read (one rule for every step that closes or cannot be undone)

    /// What became of a step that needs the owner's whole turn, read.
    enum WholeTurn: Equatable {
        /// The turn is finished and the hands have read every word of it: the step is taken.
        case go
        /// The task was stopped meanwhile.
        case stopped
        /// Words of the owner's wait that the hands have not read: the step is not taken, and
        /// its result says why. They read the words first.
        case notTaken(String)
    }

    static let notTakenUnread = "not taken: words of the user's for this task arrived that you have not read; read them first"
    static let notTakenCorrected = "skipped: the user corrected the task"

    /// Why `run` must wait before a step that needs the whole turn, when waiting can end it.
    /// Nil: nothing is waited for. Every reason has its own bound, so none holds for ever:
    /// - the owner's voice is heard, or its words are still to come (any working task holds:
    ///   what he is saying may be for it; `voiceHolds`);
    /// - a decided turn whose words went to this task is not finished (`turnFinished`);
    /// - the judge's reading of his newest words is on its way (`relationWaitSeconds`);
    /// - a second transcript of words this task was given is on its way
    ///   (`transcriptWaitSeconds`).
    ///
    /// `voice` false: a voice alone, whose words may be for any task or none, is not waited for.
    func turnHolds(_ run: TaskRun, voice: Bool = true, now: MonoInstant = .now) -> String? {
        settleTurn(now: now)
        if voice, voiceHolds(now: now) { return "you to finish speaking" }
        if let open = sentence, open.decided, open.tasks.contains(run.id) { return "the end of what you are saying" }
        let unread = routedWords.indices.filter { routedWords[$0].holds && routedWords[$0].routing?.task == run.id }
        if let newest = unread.last {
            if seconds(from: routedWords[newest].at, to: now) < Self.relationWaitSeconds { return "Fasty's reading of your last words" }
            // The judge's answer did not come in time: the defaults stand for this step too.
            for i in unread { routedWords[i].holds = false }
            Task { await self.trace("turn.relation", ["relation": .null, "late": .bool(true), "applied": .string("defaults stand: no answer in \(Int(Self.relationWaitSeconds)) s")]) }
        }
        let due = transcriptDue.filter { taskOfPiece($0.key) == run.id }
        if let newest = due.values.max() {
            if seconds(from: newest, to: now) < Self.transcriptWaitSeconds { return "the second transcript of your words" }
            // It did not come in time: the words as first heard stand for this step.
            for piece in due.keys { transcriptDue[piece] = nil }
            Task { await self.trace("transcript.due", ["ended": "timeout", "s": .number(Self.transcriptWaitSeconds)]) }
        }
        return nil
    }

    /// The one rule for every step that needs the owner's whole turn, read (THIRD_RUN_PLAN B):
    /// `ask`, `done`, a reply in words, a step the risk classifier marks as not undoable, and
    /// every exit of a task (its end, its question). Every such step and every exit goes
    /// through here, and nowhere else decides it.
    ///
    /// 1. While his turn is not finished (`turnHolds`), the step waits. The wait shows on the
    ///    task's row with its reason and is traced (`turn.held`). Everything else runs meanwhile.
    /// 2. Words of his that the hands have not read (more words, a correction, a better
    ///    transcript: `TaskRun.unread`) mean the step was written without them: it is not
    ///    taken, at once and after any wait, and the hands read them first.
    /// 3. A stop ends it.
    ///
    /// The answer is decided with no suspension after the last check: a caller that acts on
    /// `.go` before its next `await` acts on the turn as it is.
    ///
    /// `voice` false, for a step that changes nothing and is made again when words come (the
    /// final check): it does not wait for a voice whose words may be for another task.
    func wholeTurn(_ run: TaskRun, before what: String, voice: Bool = true) async -> WholeTurn {
        while true {
            if run.interrupt != nil || Task.isCancelled { return .stopped }
            if run.corrected { return .notTaken(Self.notTakenCorrected) }
            if run.unread { return .notTaken(Self.notTakenUnread) }
            guard let why = turnHolds(run, voice: voice) else { return .go }
            await hold(run, before: what, for: why, voice: voice)
        }
    }

    /// The wait of `wholeTurn`: until nothing holds, words arrive for the task, or it is stopped.
    private func hold(_ run: TaskRun, before what: String, for first: String, voice: Bool) async {
        var why = first
        let from = MonoInstant.now
        let id = run.id
        func show(_ w: String) {
            tasks.update(id) { $0.waitingFor = w }
            emitTasks()
        }
        show(why)
        // What he is saying may be long: the other tasks work with the hands meanwhile.
        giveBackHands(run)
        run.beginWait()
        defer { run.endWait() }
        while run.interrupt == nil, !Task.isCancelled, !run.unread, let now = turnHolds(run, voice: voice) {
            if now != why {
                why = now
                show(now)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if tasks[id]?.waitingFor == why {
            tasks.update(id) { $0.waitingFor = nil }
            emitTasks()
        }
        let held = seconds(from: from, to: .now)
        if firstActions[id] != nil { firstActions[id]?.held += held }
        await trace("turn.held", .object(correlation(id).merging([
            "before": .string(what), "for": .string(why), "ms": .number((held * 1000).rounded()),
            "ended": .string(run.interrupt != nil ? "stopped" : run.corrected ? "corrected" : run.unread ? "unread words" : "finished"),
        ]) { a, _ in a }))
    }

    /// The owner's words that wait for the hands, as lines for them, with what became of the
    /// script they were not read by. They are read from here on.
    /// `resumed`: the task was paused before they could be read, so nothing of the script they
    /// came during is said to have run on.
    func takeUnread(_ run: TaskRun, resumed: Bool = false) -> [String] {
        guard run.unread else { return [] }
        let corrected = run.corrected
        var lines = run.pendingAmendments.map(Self.amendmentLine)
        for a in run.pendingAmendments { if let p = a.piece { run.readAt[p] = .now } }
        run.pendingAmendments = []
        checksReset(run)
        run.startedOn = nil
        lines += stageHears(run)
        lines.append(resumed
            ? "harness: these words came before the task was paused, and you had not read them. Go on with the task as it now stands with them."
            : corrected
            ? "harness: commands after the correction were not run. Check what already ran, then continue from the current screen with the correction. If a step that already ran cannot be undone (sent, deleted, paid), say so in `done`."
            : "harness: nothing was stopped for these words: every command above that could run did. Go on with the task as it now stands. A `done`, an `ask` or a step that cannot be undone, written before you read them, was not taken: write it again once it fits them.")
        return lines
    }

    /// The owner's words that wait for the hands go with what they read next: inside the results
    /// that wait for the call, or as a message of their own when there are none.
    func giveUnread(_ run: TaskRun) {
        guard run.unread else { return }
        let told = takeUnread(run).joined(separator: "\n")
        if !attach(run, told) { run.pending.append(.user(told)) }
    }

    /// A second transcript was asked for the words of `r` (`TaskRequest.transcriptDue`): until it
    /// comes, or says it will not, the task they went to takes no step that needs the whole turn
    /// (`turnHolds`), `transcriptWaitSeconds` at most.
    func expectTranscript(_ r: TaskRequest) {
        guard r.transcriptDue, let piece = r.piece, taskOfPiece(piece) != nil else { return }
        transcriptDue[piece] = .now
    }

    /// The second transcript asked for the words `piece` will not come (no link, the daily limit,
    /// the audio gone, the call failed): nothing waits for it any more.
    public func noTranscript(piece: UtteranceID) async {
        guard transcriptDue.removeValue(forKey: piece) != nil else { return }
        await trace("transcript.due", ["ended": "none"])
    }

    /// A step that cannot be undone, as the risk classifier marks it: anything above an
    /// ordinary reversible step, and anything that goes out (a send, a delete, a payment).
    static func notUndoable(_ v: RiskVerdict) -> Bool {
        v.risk >= .r2 || !v.outbound.isEmpty
    }
}

extension Session.Routing {
    var task: UUID {
        switch self {
        case .started(let id), .added(let id), .continued(let id), .answered(let id): id
        }
    }
}
