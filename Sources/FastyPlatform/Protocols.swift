import CoreGraphics
import Foundation
import Synchronization

/// Continuous screen capture with a change gate (plan 5.1).
public protocol ScreenSource: Sendable {
    func start(displayID: UInt32?) async throws
    func stop() async
    var isRunning: Bool { get async }
    /// Metadata of the most recent captured frame.
    func latestInfo() async -> FrameInfo?
    /// The one answer to "did the screen change" (SECOND_RUN_PLAN A1): the regions (global
    /// points) where the picture of a frame differed from the picture of the frame before it,
    /// since an instant. Found by comparing the pictures, with the pointer and Fasty's own
    /// windows left out; never taken from what the system reports as changed.
    func changes(since: MonoInstant) async -> [ChangedRegion]
    /// The picture of `region` (global points) in the latest frame, kept coarsely: what a place
    /// looks like now, to compare with what it looked like at a look. Nil when there is no frame.
    func picture(of region: CGRect) async -> PictureSnapshot?
    /// Faults the source found in its own signals since the last call (what the system reported
    /// against what the pictures show), each as a short line for the trace.
    func takeFaults() async -> [String]
    /// Encode the latest frame, cropped to `region` (global points) if given, scaled to fit `fit`.
    func encodeLatest(region: CGRect?, fit: CGSize, format: ImageFormat) async throws -> EncodedImage
    /// The same picture with Fasty's own marks drawn onto it after capture (SMART_DESIGN_PLAN
    /// 5.3), so it shows what the user sees. The marks are never in the capture stream itself.
    func encodeLatest(region: CGRect?, fit: CGSize, format: ImageFormat, marks: [StageMark]) async throws -> EncodedImage
    /// Whether `region` (global points) of the latest frame shows nothing: one flat colour. Nil
    /// when the source cannot tell. An empty surface needs no picture (SMART_DESIGN_PLAN 5.3).
    func isBlank(region: CGRect) async -> Bool?
    /// Apps whose windows must never be captured.
    func setExclusions(bundleIDs: Set<String>) async throws
}

extension ScreenSource {
    public func isBlank(region: CGRect) async -> Bool? { nil }

    /// A source that cannot draw marks sends the picture without them.
    public func encodeLatest(region: CGRect?, fit: CGSize, format: ImageFormat, marks: [StageMark]) async throws -> EncodedImage {
        try await encodeLatest(region: region, fit: fit, format: format)
    }

    public func picture(of region: CGRect) async -> PictureSnapshot? { nil }
    public func takeFaults() async -> [String] { [] }
}

/// A line of text read from the screen image (COMPETITOR_REVIEW phase 5): for apps whose
/// accessibility tree is thin, and for editors that don't expose their text (Google Docs).
public struct SeenText: Sendable, Equatable {
    public var text: String
    /// Global points.
    public var frame: CGRect
    public var confidence: Float
    public init(text: String, frame: CGRect, confidence: Float) {
        self.text = text
        self.frame = frame
        self.confidence = confidence
    }
}

/// On-device text recognition of the latest screen frame.
public protocol TextReader: Sendable {
    /// Lines of text inside `region` (global points). Nil when the screen can't be read (no
    /// Screen Recording, no frame yet); empty when it was read and holds no text. `accurate`
    /// is slower and better for prose; the fast level is for labels.
    func read(region: CGRect, accurate: Bool) async -> [SeenText]?
}

/// Window list, displays, app lifecycle (plan 5.3).
public protocol SceneSource: Sendable {
    func scene() async -> Scene
    func events() -> AsyncStream<SceneEvent>
    /// The frontmost window at a global point, ignoring Fasty's own windows.
    func topmostWindow(at point: CGPoint) async -> WindowInfo?
    /// The front app's focused window is in macOS full screen (its own Space), as Accessibility
    /// reports it (`AXFullScreen`): an app brought forward now would switch Spaces away from it.
    /// Not the window's size: a zoomed window under an auto-hidden menu bar also covers the
    /// display and is not full screen. Read only where the hands lease decides, never in `scene()`.
    func frontWindowIsFullScreen() async -> Bool
    /// How an app's windows are arranged, as Accessibility reports it: whether the window at
    /// `frame` (the task's target window, as the window list has it; the app's main window
    /// when no window sits there or `frame` is nil) is in full screen, and how many of the
    /// app's windows are minimised. Read before and after a step, so a step that changed the
    /// user's window arrangement is found (THIRD_RUN_PLAN E). Nil when the app does not answer.
    func windowFlags(pid: pid_t, frame: CGRect?) async -> WindowFlags?
}

/// An app's window arrangement beyond its frames (`SceneSource.windowFlags`).
public struct WindowFlags: Sendable, Equatable {
    /// The window asked about is in macOS full screen.
    public var fullScreen: Bool
    /// How many of the app's windows are minimised.
    public var minimised: Int
    public init(fullScreen: Bool, minimised: Int) {
        self.fullScreen = fullScreen
        self.minimised = minimised
    }
}

extension SceneSource {
    /// A source with no Accessibility behind it (a recorded or scripted scene) knows of no
    /// full-screen and no minimised window.
    public func windowFlags(pid: pid_t, frame: CGRect?) async -> WindowFlags? { WindowFlags(fullScreen: false, minimised: 0) }
}

/// Accessibility reading (plan 5.2).
public protocol AXSource: Sendable {
    func snapshot(of scope: AXScope, maxElements: Int) async throws -> AXSnapshot
    func events() -> AsyncStream<AXEvent>
    /// Start observing notifications for an app.
    func watch(pid: pid_t) async
    /// Current summary of an element, if it still exists.
    func resolve(_ id: ElementID) async -> ElementSummary?
    /// The element at a global point, for click verification.
    func element(at point: CGPoint) async -> ElementSummary?
    /// The focused element of an app.
    func focusedElement(pid: pid_t) async -> ElementSummary?
    /// Where the cursor is in the text that has the focus in an app. Nil when no text has it, when
    /// it is a password, or when the app does not say.
    func textCursor(pid: pid_t) async -> TextCursor?
    /// Ids are stable within an epoch; this starts a new id space.
    func resetIdentifiers() async
    /// The readable text of the web page in one of an app's windows: its headings and paragraphs
    /// in reading order, the off-screen parts too, at most `maxCharacters`. `scope`: the window,
    /// as a look names it (`Scene.scope(of:)`). Nil when the window shows no web page
    /// (VISIBLE_MULTITASK_PLAN 3: one look reads a page).
    func pageText(in scope: AXScope, maxCharacters: Int) async -> String?
    /// The same page read in full, for `readpage` (SMART_DESIGN_PLAN 5.5): the limits of a look
    /// (its character count, its 400 ms, its node count) do not apply.
    func wholePageText(in scope: AXScope) async -> String?
    /// The web page in one of an app's windows as it is now, read cheaply (SECOND_RUN_PLAN A2):
    /// its address and title, whether it says it is still loading, and a digest of the start of
    /// its content. Nil when the window shows no web page (yet). Any app with web content
    /// answers this, not one browser.
    func pageState(in scope: AXScope) async -> PageState?
    /// The address a link leads to, as the app reports it for the element or for the link the
    /// element is part of. Nil when the element is gone, is not a link, or has no address (a
    /// control that only runs a script). Reading several pages opens these (SECOND_RUN_PLAN 3.D).
    func linkAddress(_ id: ElementID) async -> String?
    /// The tab in front in one of an app's windows, known by its own control and not by the
    /// page it shows, which may be the page of another tab too (THIRD_RUN_PLAN L11). Nil when
    /// the window shows no tabs or does not say which is in front.
    func frontTab(in scope: AXScope) async -> WindowTab?
    /// The tabs of one of an app's windows, in order. Empty: the window shows none, or does not
    /// tell them apart.
    func tabs(in scope: AXScope) async -> [TabControl]
    /// One tab as it is now, by its own control. Nil: it is gone.
    func tab(_ id: ElementID) async -> TabControl?
    /// The control that closes a tab, where the tab itself has one just now (one behind often
    /// has none until it is in front).
    func closeControl(ofTab id: ElementID) async -> ElementID?
    /// The address of the page in one of an app's windows, and nothing else of it.
    func pageAddress(in scope: AXScope) async -> String?
    /// Where words stand on the web page in one of an app's windows, in view or not. Nil: the
    /// window shows no page, or the page does not have them.
    func find(_ words: String, in scope: AXScope) async -> FoundWords?
    /// Brings an element into view inside its window, with no pointer, no key and no window
    /// raised. False: the app cannot.
    func bringIntoView(_ id: ElementID) async -> Bool
    /// Whether something else on its own web page shows at most of these points of an element (a
    /// pop-up, a banner). False too when the app does not say.
    func isCovered(_ id: ElementID, at points: [CGPoint]) async -> Bool
}

/// One tab of a window.
public struct WindowTab: Sendable, Equatable {
    /// The tab's own control: the same id as long as the tab is there.
    public var id: ElementID
    /// Its place among the window's tabs, from 0.
    public var index: Int
    public init(id: ElementID, index: Int) {
        self.id = id
        self.index = index
    }
}

/// One tab of a window, as its own control shows it.
public struct TabControl: Sendable, Equatable {
    public var id: ElementID
    public var title: String
    /// It is the tab in front.
    public var front: Bool
    public init(id: ElementID, title: String, front: Bool) {
        self.id = id
        self.title = title
        self.front = front
    }
}

/// A web page at one moment, enough to tell "the same page, unchanged" from "another page" or
/// "still arriving".
public struct PageState: Sendable, Equatable {
    public var url: String?
    public var title: String?
    /// The page says it is still loading (nil: it does not say).
    public var loading: Bool?
    /// Characters of text found in the part of the page that was read.
    public var characters: Int
    /// Elements found in that part.
    public var nodes: Int
    /// A digest of that part: two reads that agree give the same one.
    public var digest: Int

    public init(url: String?, title: String?, loading: Bool? = nil, characters: Int, nodes: Int = 0, digest: Int) {
        self.url = url
        self.title = title
        self.loading = loading
        self.characters = characters
        self.nodes = nodes
        self.digest = digest
    }

    /// A page with only its frame has this many elements at most; one with more has content
    /// even when none of it is text (a canvas, a picture).
    public static let frameNodes = 8

    /// The page has something on it: text, or more elements than an empty document has, or
    /// its own word that it has finished loading.
    public var hasContent: Bool { characters > 0 || nodes > Self.frameNodes || loading == false }
}

extension AXSource {
    public func linkAddress(_ id: ElementID) async -> String? { nil }
    public func frontTab(in scope: AXScope) async -> WindowTab? { nil }
    public func tabs(in scope: AXScope) async -> [TabControl] { [] }
    public func tab(_ id: ElementID) async -> TabControl? { nil }
    public func closeControl(ofTab id: ElementID) async -> ElementID? { nil }
    public func pageAddress(in scope: AXScope) async -> String? { await pageState(in: scope)?.url }
    public func find(_ words: String, in scope: AXScope) async -> FoundWords? { nil }
    public func bringIntoView(_ id: ElementID) async -> Bool { false }

    public func wholePageText(in scope: AXScope) async -> String? {
        await pageText(in: scope, maxCharacters: 400_000)
    }
}

/// Actuation (plan 8). Every event Fasty posts is tagged so the input monitor can ignore it.
public protocol InputSink: Sendable {
    /// `refusingInputAfter`: input from you after this instant (a key or click the input monitor
    /// counts) means the action is not posted, checked right before each key or button press it
    /// would post to the app in front: it returns `.yourInput` (VERIFIED_9 R2). Nil: no check.
    /// A step's grant (`InputPermit.bound`) is checked at the same moments: once it is taken
    /// away nothing more is posted but the releases of what the step pressed.
    func perform(_ action: PlatformAction, refusingInputAfter since: MonoInstant?) async -> ActionOutcome
    /// Release every modifier and mouse button Fasty may be holding.
    func releaseAll() async
    func heldModifiers() async -> Set<Modifier>
    func setSpeed(_ speed: ActuationSpeed) async
    /// Stop the action in progress at its next step (typing, dragging). Callable from any thread,
    /// without waiting for the action to finish (plan 8.3: the user always wins).
    func abortCurrentAction()
    /// A step in one of the task's windows that shows on screen but is not in front
    /// (VISIBLE_MULTITASK_PLAN 9): only what Accessibility does without the pointer, the keyboard
    /// or bringing the window forward: press a button-like element, set a field's or a
    /// checkbox's value, read a value. The element must belong to `pid`. Anything else is
    /// `.unsupported`, and nothing is ever clicked.
    func performInPlace(_ action: PlatformAction, pid: pid_t) async -> ActionOutcome
    /// Moves the app's window nearest `from` to `frame` (global points), without raising it or
    /// taking focus: the task's windows placed side by side. Returns the frame the window
    /// really has then, which the system and the app may have made another than the one asked
    /// for (THIRD_RUN_PLAN L9); nil when it could not be moved.
    func placeWindow(pid: pid_t, from: CGRect, to frame: CGRect) async -> CGRect?
    /// The running app an `open` of this name goes to ("browser": the default browser), or nil
    /// when none runs.
    func runningPID(ofApp name: String) async -> pid_t?
    /// How many web browsers are installed (apps that open https links). With two or more, a page
    /// heard hands-free may still be meant for another one, so it waits (realtime W6).
    func installedBrowserCount() async -> Int
    /// Whether the running app opens web addresses, as the system says: each of its windows
    /// stands for itself, and its New Window command makes nothing of the owner's.
    func opensAddresses(pid: pid_t) async -> Bool
}

public extension InputSink {
    /// An action with no check of your input (activations, opens, reads, bench tools).
    func perform(_ action: PlatformAction) async -> ActionOutcome { await perform(action, refusingInputAfter: nil) }
    func runningPID(ofApp name: String) async -> pid_t? { nil }
    func installedBrowserCount() async -> Int { 1 }
    func opensAddresses(pid: pid_t) async -> Bool { false }
    func abortCurrentAction() {}
    func performInPlace(_ action: PlatformAction, pid: pid_t) async -> ActionOutcome { .unsupported("not available") }
    func placeWindow(pid: pid_t, from: CGRect, to frame: CGRect) async -> CGRect? { nil }
}

/// The one grant to post input (final plan 5.4): a step of the running loop, named by its task,
/// the task's revision (the changes the user made to it), the run and the step.
public struct InputGrant: Sendable, Equatable {
    public var task: UUID
    public var revision: Int
    public var run: Int
    public var step: Int

    public init(task: UUID, revision: Int, run: Int, step: Int) {
        self.task = task
        self.revision = revision
        self.run = run
        self.step = step
    }
}

/// Holds the one grant. The session gives it to a step right before it posts, and takes it away
/// at once on stop, cancel or a change that replaces the step. The actuator asks it right before
/// every key, button and pointer event (`PostGuard`), so a step that was already on its way when
/// the grant went posts nothing more.
public final class InputPermit: Sendable {
    private let held = Mutex<InputGrant?>(nil)

    public init() {}

    public func give(_ g: InputGrant) { held.withLock { $0 = g } }
    public func revoke() { held.withLock { $0 = nil } }
    public func holds(_ g: InputGrant) -> Bool { held.withLock { $0 == g } }

    /// The grant the action being performed runs under. The session binds it around `perform`;
    /// a task started inside (the action's deadline) keeps it.
    @TaskLocal public static var bound: (grant: InputGrant, permit: InputPermit)?
    /// Whether the action being performed may still post: its grant is the one held now. An
    /// action with no grant bound (an activation, a bench tool) is not a step and is not checked.
    public static var stillGranted: Bool { bound.map { $0.permit.holds($0.grant) } ?? true }
}

/// The user's own input and Fasty's hotkeys (plan 8.3).
public protocol UserInputMonitor: Sendable {
    func physicalInput() -> AsyncStream<PhysicalInputEvent>
    func hotkeys() -> AsyncStream<Hotkey>
    /// Number of physical input events seen so far; used by the freshness gate.
    func physicalInputCount() async -> Int
    func lastPhysicalInput() async -> MonoInstant?
    /// Install or remove the active tap that turns Escape-Escape into `.escapeTwice`.
    func setEscapeGuard(_ active: Bool) async
    /// The windows Fasty's tasks are working in (global points), one or more while several tasks
    /// run at once (SMART_DESIGN_PLAN 5.10); empty when it is not working. Your mouse outside
    /// all of them is yours: it neither stops Fasty nor makes its next step stale.
    func setWorkAreas(_ rects: [CGRect]) async
    /// Every press, scroll and key of the owner's outside Fasty's own windows, wherever Fasty
    /// works: what lifts the stage's shade (STAGE_PLAN 3.5). `physicalInput` holds only what may
    /// be a takeover.
    func touches() -> AsyncStream<PhysicalInputEvent>
    /// Where Fasty's own windows are (global points): the stage writes nothing under them.
    func ownWindows() async -> [CGRect]
}

extension UserInputMonitor {
    public func setWorkAreas(_ rects: [CGRect]) async {}
    public func touches() -> AsyncStream<PhysicalInputEvent> { AsyncStream { $0.finish() } }
    public func ownWindows() async -> [CGRect] { [] }
}

public protocol SystemHealth: Sendable {
    func status() async -> HealthStatus
    func changes() -> AsyncStream<HealthStatus>
}

