import CoreGraphics
import FastyPlatform
import Foundation

/// The state of a conversation on its lane of the model link.
struct Chain {
    /// The lane holds the prefix of a conversation.
    var prefixReady = false {
        didSet { if !prefixReady { bareSince = nil } }
    }

    /// The lane holds the prefix and nothing else: set up while the user spoke (`prewarm`) and
    /// not used by a task since. A new task takes it as it is, warm, instead of building it
    /// again (SMART_DESIGN_PLAN 5.12: nothing left to set up between the yes and the first request).
    var bareSince: MonoInstant?

    /// Its facts (the date, the running apps, the mode) are at most a minute old.
    var bare: Bool { bareSince.map { seconds(from: $0, to: .now) < 60 } ?? false }

    /// The input and output of the lane's last call, in tokens: what the conversation holds.
    var contextTokens = 0
    /// The changes-only looks sent since the last full look, and their size in characters:
    /// past their room the next look is a full one (`MemoryPolicy`).
    var changesLooks = 0
    var changesCharacters = 0
    /// Scripts since the conversation was last renewed. Nil: it never was.
    var turnsSinceRenewal: Int?
    /// The service tier the lane's last response ran on.
    var lastServiceTier: String?
}

/// What a run leaves for the conversation that starts after it: the log and its notes, what was
/// read where, and what is still to be said to the model.
struct RunLegacy {
    var log = TaskLog()
    var trajectory = TrajectoryMonitor()
    var interruptRecord: [String] = []
}

/// Everything that belongs to one task while it works (SMART_DESIGN_PLAN 5.10): its conversation
/// and lane, its look, its grant to post input, its safety history, what it typed, the changes
/// waiting for it, its windows, its counters and its loop. The session keeps the runs by task
/// and only what tasks share.
///
/// Owned by the session actor and read or changed only on it. It is marked sendable, unchecked,
/// so that the session's own closures and child tasks can hand a run back to the session; nothing
/// else may touch one.
final class TaskRun: @unchecked Sendable {
    let id: UUID

    // MARK: Conversation

    /// Its lane of the model link: one conversation per task run, on its own connection.
    let lane: Lane
    var chain = Chain()
    /// Its conversation can go on: a resume continues it. False: the next start is a fresh one.
    var live = false
    /// What the next model call sends.
    var pending: [InputEntry] = []
    /// What is waiting to be said to the model with its next unasked look.
    var interruptRecord: [String] = []
    var currentTurn: ModelTurn?
    var consecutiveTransportFailures = 0

    // MARK: Looking

    /// Builds its looks and holds the last one, its target and the element baseline. Its own:
    /// no other run looks through it.
    let builder: ObservationBuilder
    /// The window its last look was of.
    var lastTargetWindow: Int?
    /// Every window it worked in.
    var usedWindows: Set<Int> = []
    /// What the run does before its first model turn (`takeFirstLook`).
    var firstLook: Session.FirstLook?

    // MARK: Its loop

    /// It is the task whose loop runs, from its start until the loop ends.
    var running = false
    /// Being started: marked running, but its loop does not exist yet (review P0.5). Stop and
    /// new tasks treat it as running.
    var starting = false
    var loop: Task<Void, Never>?
    /// Identifies its current loop, so a finished loop never clears a newer one's state.
    var generation = 0
    /// What it is doing now, as the session's state would say it for one task (planning, acting,
    /// settling, watching, confirming, paused); idle when it is doing none of these. The session
    /// shows the busiest of its runs (`Session.setState`).
    var phase: SessionState = .idle
    /// Which run of the session this is (each start or resume is a new run), for the grant and
    /// the trace.
    var number = 0
    /// When the current run began (a resume starts a new run).
    var runStartedAt: MonoInstant?
    var interrupt: InterruptReason?
    /// "Continue" during a takeover pause.
    var resumeRequested = false

    /// The task while it is the running one.
    var runningID: UUID? { running ? id : nil }
    /// Running or starting.
    var working: Bool { loop != nil || starting }
    /// Stop or "no" was asked for (not a takeover, which the loop handles from the screen).
    var stopRequested: Bool {
        switch interrupt {
        case .stop?, .halt?, .cancelTask?: true
        default: false
        }
    }

    // MARK: The user's changes

    /// Amendments to the task, delivered at the next command boundary.
    var pendingAmendments: [Amendment] = []
    /// When the hands were given each piece of the owner's words.
    var readAt: [UtteranceID: MonoInstant] = [:]
    /// Words that correct the task are waiting to be delivered (THIRD_RUN_PLAN B, D): the step
    /// on its way is not posted and every wait ends at once. Words that only add stop nothing.
    var corrected: Bool { pendingAmendments.contains { $0.kind == .corrects } }
    /// Words of the owner's (more words, a correction, a better transcript of what he said)
    /// are waiting that the hands have not read. A step that needs the whole turn (`ask`,
    /// `done`, one that cannot be undone) is never taken over them (`Session.wholeTurn`).
    var unread: Bool { !pendingAmendments.isEmpty }
    /// The task was started on a sentence still being said, and the sentence has grown since
    /// (`Session.sentenceWords`): the sentence as it was at the start. Until the hands have
    /// read the whole turn (`Session.takeUnread`), what they wrote was written on a part of
    /// the request, and only the steps that may run while a sentence is being said run
    /// (`outgrown`).
    var startedOn: Session.OpenSentence?
    /// The sentence the script in flight was written on, when the request has outgrown it and
    /// the hands have not read the rest. Nil: they have the whole request.
    var outgrown: Session.OpenSentence? { unread ? startedOn : nil }
    /// The harness is putting the task's window back where a reading started (THIRD_RUN_PLAN J):
    /// that one step runs even after a correction, so the user's page is never left behind.
    var puttingBack = false
    /// Harness lines that change nothing it was asked and nothing of what the owner said:
    /// given with its next results; no command is skipped for them.
    var pendingNotes: [String] = []
    /// What of the task's record this conversation was already given (SECOND_RUN_PLAN 3.B):
    /// each finding and the brief are told once, when they are kept or change, never with
    /// every result. A new conversation starts from the record whole, and these start again.
    var toldFound: [Int: FoundSource] = [:]
    var toldBrief: TaskBrief?

    // MARK: Hands

    /// Its grant to post input (final plan 5.4): given to a step right before it posts, taken
    /// away on stop, cancel or a change that replaces the step.
    let permit = InputPermit()
    /// The command being executed: when the hands were its to post with, when it posted, whether
    /// it posted input to the Mac (for the `command` trace record), and whether it pressed at a
    /// place with no element that can be pressed (the script draws).
    var commandGrantAt: MonoInstant?
    var commandPostedAt: MonoInstant?
    /// When the post had returned.
    var commandActedAt: MonoInstant?
    var commandPosted = false
    /// How the window the command acts in was arranged right before the command posted.
    var arrangedBefore: WindowArrangement?
    var commandDrew = false
    /// The cursor as last seen, once a key that was to move it left it where it was: a step that changes
    /// the text there is not taken on the strength of that key, nor of those after it. Only within the script (`look`): a later one was
    /// written knowing it.
    var cursorHeld: (look: ObservationID, pid: pid_t, key: KeyChord, cursor: TextCursor)?
    /// Its last script acted and ended to look; the next step says what the look was for.
    var stopped: StopToLook?
    /// When it last posted an action.
    var lastActionAt: MonoInstant?
    /// When it last wrote something for the stage.
    var explainedAt: MonoInstant?
    /// Its explanation is written, and is being told to its end (`Session.explained`).
    var explainedAll = false
    /// The pictures it drew that were looked at, by their first beat, as they were then.
    var picturesChecked: [Int: StageBeat] = [:]
    /// What was found wrong in them, until the hands are told (`Session.pictureFaults`), and how
    /// often they were.
    var picturesWrong: [PictureFault] = []
    var pictureFixes = 0
    /// It was told that something on the page lies over what it explains.
    var coverTold = false
    /// Its last confirmation card ran out unanswered.
    var cardExpired = false
    /// The app its keys or typing are on their way to, while they are: another app coming to
    /// the front takes the step's grant (`Session.onScene`), and `frontLost` says so.
    var keysTo: pid_t?
    /// The list its last step pressed open, until a step picks from it or goes elsewhere: a
    /// Return that finds it closed was meant for it, and would go to the form behind it.
    var pressedList: ElementID?
    var frontLost = false
    /// The window it works in (global points): your mouse inside it takes this task over.
    var workArea: CGRect?
    /// It took the hands in the script being run, and gives them back at the script's end or
    /// at its next wait (`Session.takeHands`, `giveBackHands`).
    var tookHands = false
    /// End of the last settle, for dirty-region freshness of later commands in a batch (plan 5.5).
    var lastSettledAt: MonoInstant?
    /// Pointer commands (a coordinate target) checked in the script being read, for the trace of
    /// a refused one: whether it was the script's first.
    var pointerCommandsInScript = 0
    /// The boxes of Fasty's own strokes, clicks and typing in the script being run (global
    /// points): a bare place inside them is expected to look different from the look, since
    /// Fasty drew there itself (SMART_DESIGN_PLAN 5.4, SECOND_RUN_PLAN A3).
    var ownedBoxes: [CGRect] = []
    /// The boxes of the script before, kept while the look between showed them in a picture: what
    /// Fasty drew may still be settling while the model answers, which is the time the first
    /// pointer command of a script is compared across.
    var carriedOwned: [CGRect] = []
    /// Where each row's work landed on screen (global points), by row number: the boxes of what
    /// Fasty drew or typed while the row was in hand. A lesson's section is pointed at with it.
    var sectionBoxes: [Int: CGRect] = [:]
    /// What the hands typed, picked or set in this task that came from the plan and not from the
    /// user (`Session.planGave`): a step that sends is judged with it.
    var planGiven: [String] = []
    /// The step (the look and the line) the risk judge last let go on, and what it found of it.
    var judged: (step: String, answer: Session.OutsideCheck)?
    /// The step last traced to the user's request after a trick, and the answer (`originOf`).
    var traced: (step: String, answer: Session.Origin)?
    /// The look a step of this task last acted on: the page may be another one since.
    var actedSinceLook: ObservationID?

    /// The marks Fasty made for each row (global points), by row number, and the script that
    /// last touched any of them: a stroke for another row that lands on one touches it too.
    /// What a judgement says of a finished section holds as long as it was not touched since
    /// the look that was judged (L13). Presses on a tool or a button are no marks.
    private var made: [Int: [CGRect]] = [:]
    private var touched: [Int: Int] = [:]

    /// A mark was drawn or typed for `row` by the script being run.
    func noteMade(_ box: CGRect, row: Int?) {
        // `notePosted` counts the script when its first posting command has ended.
        let script = postedInScript ? postedBatches : postedBatches + 1
        for (n, boxes) in made where boxes.contains(where: { $0.intersects(box) }) { touched[n] = script }
        guard let row else { return }
        made[row, default: []].append(box)
        touched[row] = script
    }

    /// Whether row `n` is as it was when `batch` scripts had posted input.
    func untouched(_ n: Int, since batch: Int) -> Bool { (touched[n] ?? 0) <= batch }

    /// Long texts typed in the task, so one is never typed twice (plan review #D).
    var typedInTask: [Session.TypedText] = []

    // MARK: Windows

    /// The apps this task opened or acted in, newest last (VISIBLE_MULTITASK_PLAN 4): the look
    /// shows a short section for each one's window, and their windows are placed side by side
    /// on screen (section 9), so the parts of a request overlap with no second worker.
    var taskApps: [pid_t] = []
    /// The windows as last placed side by side, by number.
    var placedWindows: Set<Int> = []

    // MARK: Pages

    /// The page in the task's window as the harness last read it, the app it was in, and
    /// whether it had arrived then (SECOND_RUN_PLAN A2). Not settled: the next look or
    /// `readpage` waits for it first.
    var lastPage: PageState?
    var lastPagePID: pid_t?
    var pageSettled = true

    // MARK: Safety, log, limits

    /// What was read where, and whether suspicious text was seen (Tier 2).
    var trajectory = TrajectoryMonitor()
    /// Its log and notes.
    var log = TaskLog()
    /// The log line that opened the task: the judge sees only lines after it.
    var logHeader = ""
    var stuck = StuckDetector()
    var stepCount = 0
    /// When its time began to count, and how much of the time since was waiting: for the owner,
    /// for the hands or an app another task has. Waiting time is not working time, so the time
    /// limit does not run while it waits (THIRD_RUN_PLAN L8).
    private(set) var taskStart = MonoInstant.now
    private var waited = 0.0
    private var waitingSince: MonoInstant?
    private var waitDepth = 0
    var turnsInTask = 0
    var firstActionRecorded = false
    /// The command being executed wrote its own line into the task's step record.
    var commandRecorded = false
    /// Parts ticked since the task last reached a limit: progress lets it go on by itself.
    var itemsTickedSinceLimit = 0
    /// Actions that reached the settle limit (a counter in the trace).
    var settleCappedInTask = 0

    // MARK: Thinking

    /// The task's thinker, working beside its hands (SMART_DESIGN_PLAN 5.2). Nil: none yet, or
    /// none for this task.
    var thinker: Thinker?
    /// The hands' first line asked for the thinker before the "for Fasty" yes: it starts at the yes.
    var thinkWanted = false
    /// The rights the hands were last told the task has (`Session.record`, `Session.tellRights`).
    var toldRights: Authority?
    /// The hands know that the planner may not work on the task now (`Session.plannerAway`).
    var toldPlannerAway = false
    /// The hands' first line asked for thought: what became of the request's opening, which
    /// they do beside the first plan (L18). `due`: their script had no `open` yet, and one more
    /// call may write it. `done`: it was opened, they went for something else, or that call was
    /// made; from then on they are held for the plan.
    enum Opening { case notAsked, due, done }
    var opening = Opening.notAsked
    /// Scripts of this run that posted input to the Mac: what tells a look the hands have left
    /// behind from one they still stand on.
    var postedBatches = 0
    var postedInScript = false
    /// The script being run drew on a visual surface: the look after it is judged.
    var drewInScript = false
    /// Lines of the thinker's plan still to be given to the hands with their next results.
    var planLinesDue: [String] = []
    /// The windows of macOS's own dialogs that were there when the task began
    /// (`Session.ownersDialog`); nil: not looked at yet.
    var dialogsBefore: Set<Int>?
    /// The task is held for one, until the owner has answered it.
    var awaitsDialog = false
    /// The pages of the reading done last with `readpage`, in the order they were asked for
    /// (nil: that one was not read),
    /// each in pieces.
    var pagesRead: [PageRead?] = []
    /// A reading over several pages that was cut short, with what it has: the same `readpage`
    /// again goes on with the rest (THIRD_RUN_PLAN L11). Nil when the last one ran to its end.
    var keptReading: Session.KeptReading?
    /// A step that moves or presses the pointer is being done just now.
    var usesPointer = false
    /// While a reading opens its tabs: the app they open in (the browser the task is working
    /// in, by bundle id), so they are tabs of the task's own window.
    var openIn: String?
    /// What an `open url` of this run is for just now, and the tab the last one led to.
    var openFor = Session.OpenFor.hands
    var openedTab: ElementID?
    /// What the final check, or a task that stayed stuck, found missing: the task ends
    /// incomplete and says this.
    var missing: String?
    /// What a check that passed still named as missing, and what a check that was cut short
    /// could not confirm (THIRD_RUN_PLAN H): the task ends done, with this gap told.
    var checkGap: String?
    /// The one fast check of a `done` with no brief was made in this run: a `done` after it
    /// is taken as said.
    var fastChecked = false
    /// What that check found short, and how many steps the task had taken when it did
    /// (THIRD_RUN_PLAN H). The finding stays with the run: a plain `done` repeated with no
    /// step taken since ends as the check found it, never as met.
    var checkFound: (notMet: Bool, missing: String, steps: Int)?
    /// The answer that was shown before its check came back (`fastCheck`).
    var answerShown: String?
    /// The marks on the screen since the last line told with them (`spot`, `circle` and the like).
    /// At `done` they are written to the task's steps: showing a part was what it did.
    var marked: [String] = []
    /// Steps of this run that posted input and worked, and steps that acted and did not work.
    var workedSteps = 0
    var failedSteps = 0
    /// Steps of this run that acted (not a look, a read, a note or a list command).
    var actedSteps = 0
    /// For each thing it waits for: the blocker a routable wait last ended on, how many times in
    /// a row a step of this run ended on that same one (THIRD_RUN_PLAN D), and whether the
    /// hands' model has been called since, so it knows of it. Met again after that, the
    /// harness waits for the blocker to change with no model call (`Session.waitsOut`). Only
    /// getting that very thing wipes it (STAGE_PLAN 8.2).
    var blockers: [WaitsFor: Blocker] = [:]
    enum WaitsFor: Hashable {
        case hands
        case app(pid_t)
    }
    struct Blocker: Equatable {
        var key: String
        var times: Int
        var told = false
    }
    /// How many times progress stopped in this run.
    var stuckCount = 0
    /// The same over the whole task: a row that gets done starts `stuckCount` again, never this.
    var stuckInAll = 0

    /// Its time counts again from here.
    func startClock(now: MonoInstant = .now) {
        taskStart = now
        waited = 0
        if waitingSince != nil { waitingSince = now }
    }

    /// A wait begins, or one more inside it: its clock stands still until the last one ends.
    func beginWait(now: MonoInstant = .now) {
        waitDepth += 1
        if waitDepth == 1 { waitingSince = now }
    }

    func endWait(now: MonoInstant = .now) {
        guard waitDepth > 0 else { return }
        waitDepth -= 1
        guard waitDepth == 0, let since = waitingSince else { return }
        waited += seconds(from: since, to: now)
        waitingSince = nil
    }

    /// Seconds it has worked since its clock started: the time that passed without its waits.
    func workedSeconds(now: MonoInstant = .now) -> Double {
        let waiting = waitingSince.map { seconds(from: $0, to: now) } ?? 0
        return max(0, seconds(from: taskStart, to: now) - waited - waiting)
    }

    /// A command of the script being run posted input.
    func notePosted() {
        guard !postedInScript else { return }
        postedInScript = true
        postedBatches += 1
    }

    init(id: UUID, lane: Lane, builder: ObservationBuilder) {
        self.id = id
        self.lane = lane
        self.builder = builder
    }

    /// What it leaves for the conversation after it.
    var legacy: RunLegacy {
        RunLegacy(log: log, trajectory: trajectory, interruptRecord: interruptRecord)
    }
}
