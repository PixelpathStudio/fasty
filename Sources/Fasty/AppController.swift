import CryptoKit
import AppKit
import ApplicationServices
import FastyCore
import FastyMac
import FastyOpenAI
import FastyPlatform
import FastyUI
import Foundation
import Network

/// Builds the platform, the model link and the session, and connects them to the UI.
@MainActor
final class AppController {
    let model: AppModel
    let arbiter = InputArbiter()
    let ax = AXReader()
    let capture = ScreenCapturer()
    let scene = SceneMonitor()
    let actuator: Actuator
    let health: HealthMonitor
    let hints: PerAppHints
    /// Facts and routines (memory layers 4–5), shared by every session and Settings.
    let memory: MemoryStore
    /// The Keychain key that seals the memory and the task list.
    let storageKey: SymmetricKey?
    private(set) var listener: Listener!
    let presenter = ConfirmationPresenter(eventTag: fastyEventTag)
    let overlay = OverlayController()
    let stageOverlay = StageOverlay()
    /// The control island at the notch (replaces the old top-right HUD).
    let hud: IslandController
    let capsules: TaskPanelController
    private var network: NWPathMonitor?
    let setup: SetupWindows
    private let voiceWindows: VoiceWindows
    let speaker: ReplySpeaker
    let systemEvents = SystemEventsObserver()

    private(set) var session: Session?
    private(set) var link: ResponsesLink?
    /// Every paid call, counted against the daily ceiling (SMART_DESIGN_PLAN 5.14): shared by the
    /// session, the "for Fasty" call, the safety checks and the cloud transcript.
    private(set) lazy var spendBook: SpendBook = {
        let ledger = SpendStore.load(cap: model.settings.dailySpendCeiling)
        model.spentToday = ledger.spentToday()
        return SpendBook(ledger: ledger, onChange: { [weak self] l in
            SpendStore.save(l)
            Task { @MainActor in self?.model.spentToday = l.spentToday() }
        })
    }()
    private var tasks: [Task<Void, Never>] = []
    private var sessionEvents: Task<Void, Never>?
    /// Hands-free listening (Settings › Listening): the loop, and whether ⌥Space muted it.
    /// Consecutive failures to (re)start screen capture while macOS reports the permission as granted.
    private var captureFailures = 0
    private var captureStarting = false

    static var supportDirectory: URL { AppPaths.support }
    static var tracesDirectory: URL { AppPaths.traces }

    init() {
        try? FileManager.default.createDirectory(at: Self.supportDirectory, withIntermediateDirectories: true)
        let settings = AppSettings.load()
        // One-time changes made while loading (`AppSettings.load`) are kept from now on.
        settings.save()
        model = AppModel(settings: settings)
        actuator = Actuator(ax: ax)
        health = HealthMonitor(arbiter: arbiter, capture: capture)
        hints = PerAppHints(url: Self.supportDirectory.appendingPathComponent("app-hints.json"))
        let memoryKey = MemoryKey.load()
        storageKey = memoryKey
        memory = MemoryStore(url: memoryKey == nil ? nil : AppPaths.memory, key: memoryKey)
        speaker = ReplySpeaker(activity: model.speech)
        hud = IslandController(model: model)
        capsules = TaskPanelController(model: model)
        setup = SetupWindows(model: model)
        voiceWindows = VoiceWindows(model: model)
        listener = Listener(model: model, speaker: speaker, ax: ax, session: { [weak self] in self?.session },
                            link: { [weak self] in self?.link }, spend: { [weak self] in self?.spendBook }, showHUD: { [weak self] in self?.hud.show() })
        wireModelActions()
        let vw = voiceWindows, l = listener!
        model.openEnrolment = { vw.showEnrolment(l.enrolment) }
        model.voiceEnroller = { l.enrolment }
    }

    // MARK: Startup

    func start() async {
        TraceWriter.protect(Self.tracesDirectory)
        TraceWriter.purge(directory: Self.tracesDirectory, olderThanDays: model.settings.traceRetentionDays)
        stageOverlay.onFrames = { [weak self] f in
            let s = self?.session
            Task { await s?.record("stage.frames", ["frames": .number(Double(f.count)), "late": .number(Double(f.late)), "slowestMs": .number(f.slowestMs)]) }
        }
        speaker.onLineOver = { [weak self] l in
            let s = self?.session
            Task {
                await s?.record("speech.line", ["firstMs": l.firstSound.map { .number(($0 * 1000).rounded()) } ?? .null, "lastMs": l.lastSound.map { .number(($0 * 1000).rounded()) } ?? .null,
                                                "overMs": .number((l.over * 1000).rounded()), "why": .string(l.why)])
            }
        }
        capture.onStop = { [weak self] reason in
            Task { @MainActor in await self?.captureStopped(reason) }
        }
        systemEvents.onChange = { [weak self] reason in
            Task { @MainActor in await self?.systemPauseChanged(reason) }
        }
        systemEvents.start()
        // Creating an event tap without Input Monitoring makes macOS show its prompt; onboarding asks instead.
        if Permissions.state(.inputMonitoring) == .granted { arbiter.startListening() }
        model.hotkeyFailures = arbiter.registerHotkeys()
        health.startPolling()
        await ensureCapture()
        await refreshHealth()
        loadKey()
        await rebuildSession()

        let hk = arbiter.hotkeys()
        tasks.append(Task { [weak self] in
            for await key in hk { await self?.handle(key) }
        })
        let healthChanges = health.changes()
        tasks.append(Task { [weak self] in
            for await h in healthChanges { await self?.applyHealth(h) }
        })
        if model.settings.showOnboardingAtLaunch || model.mode != .full || model.apiKeyDescription == nil {
            // Setup that was finished once opens at what is missing.
            setup.showOnboarding(at: model.settings.showOnboardingAtLaunch ? nil : (model.mode != .full ? .permissions : .key))
        }
        // The icon waits until the set-up card is done.
        if !model.setupShowing { hud.present() }
        let island = hud
        let corner = capsules
        // The actuator's last-moment check of your input reads the input monitor's own count.
        let arbiter = self.arbiter
        await actuator.setYourInputClock { arbiter.lastCountedAction() }
        await actuator.setYourPointerClock { arbiter.lastCountedMove() }
        await actuator.setPointerGuard { p in
            await MainActor.run {
                island.letPointerThrough(at: p)
                corner.keepClear(of: p)
            }
        }
        capsules.stopTask = { [weak self] id in
            Task { await self?.session?.handle(.control(.cancelTask(id), source: .clicked)) }
        }
        capsules.cancelTask = { [weak self] id in
            Task { await self?.session?.handle(.control(.cancelTask(id), source: .clicked)) }
        }
        capsules.cancelRow = { [weak self] id, n in
            Task { await self?.session?.handle(.control(.cancelRow(task: id, number: n), source: .clicked)) }
        }
        capsules.retryTask = { [weak self] id in
            self?.model.newInstruction()
            Task { await self?.session?.handle(.control(.retry(id), source: .clicked)) }
        }
        capsules.clearFinished = { [weak self] in
            Task { await self?.session?.handle(.control(.clearFinished, source: .clicked)) }
        }
        // The panel's status line says when there is no network.
        let path = NWPathMonitor()
        path.pathUpdateHandler = { [weak self] p in
            let offline = p.status != .satisfied
            Task { @MainActor in self?.model.offline = offline }
        }
        path.start(queue: .global(qos: .utility))
        network = path
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.lookForNewVersion()
                try? await Task.sleep(for: .seconds(3600))
                // A trace nobody wrote to for a day may go; the next record starts a new one.
                if let self { TraceWriter.purge(directory: Self.tracesDirectory, olderThanDays: max(1, self.model.settings.traceRetentionDays)) }
            }
        })
        await listener.refreshClassifier()
        listener.update()
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                self?.publishOwnUI()
                try? await Task.sleep(for: .milliseconds(200))
            }
        })
    }

    /// Tell the input tap where Fasty's own windows are, so clicking an answer or typing into
    /// Fasty's field is not taken as the user taking over (conversation plan 4.6).
    private func publishOwnUI() {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        // The island, the card, settings windows, and the menu bar icon with its open menu.
        let frames = [hud.frame, presenter.frame].compactMap { $0 }
            + NSApp.windows.filter { $0.isVisible && ($0.level == .normal || $0.level == .statusBar || $0.level == .popUpMenu
                                                       || $0.className.contains("StatusBar") || $0.className.contains("Menu")) }.map(\.frame)
        let rects = frames.map { CGRect(x: $0.minX, y: primaryHeight - $0.maxY, width: $0.width, height: $0.height) }
        arbiter.setOwnUI(rects: rects, typing: hud.isTyping || (NSApp.isActive && NSApp.keyWindow?.level == .normal))
    }

    /// Asks Fasty's website for the published version. A newer one shows in the menu and in
    /// Settings, and is said once. Asked once a day; the last answer is kept, so the menu item is
    /// there after a restart too. No answer (offline, no release yet) means nothing to tell.
    private func lookForNewVersion() async {
        let kept = UserDefaults.standard
        let askedAt = "dev.fasty.askedVersionAt", answer = "dev.fasty.versionAnswer", told = "dev.fasty.toldVersion"
        guard model.settings.tellNewVersions, model.newVersion == nil,
              let mine = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return }
        if Date().timeIntervalSince1970 - kept.double(forKey: askedAt) >= 24 * 3600, let data = await NewVersion.ask() {
            kept.set(Date().timeIntervalSince1970, forKey: askedAt)
            kept.set(data, forKey: answer)
        }
        guard let data = kept.data(forKey: answer), let new = NewVersion(answer: data, newerThan: mine) else { return }
        model.newVersion = new
        guard kept.string(forKey: told) != new.version else { return }
        kept.set(new.version, forKey: told)
        apply(.brief("Fasty \(new.version) is out. It's in Fasty's menu, in the menu bar."))
    }

    private func loadKey() {
        if let (key, source) = APIKeyStore.load() {
            model.apiKeyDescription = "\(APIKeyStore.redacted(key)), from \(source == .environment ? "OPENAI_API_KEY" : "Keychain")"
        } else {
            model.apiKeyDescription = nil
        }
    }

    private func openAIConfig() -> OpenAIConfig {
        var c = OpenAIConfig()
        c.model = model.settings.model
        c.fastTier = model.settings.fastTier
        c.useWebSocket = model.settings.useWebSocket
        return c
    }

    /// Create the session from current settings. Called at launch and after key or settings changes.
    func rebuildSession() async {
        sessionEvents?.cancel()
        sessionEvents = nil
        if let old = session {
            session = nil
            await old.shutdown()
            // What it explained ends with it.
            apply(.stage(nil))
        }
        guard let (key, _) = APIKeyStore.load() else {
            link = nil
            return
        }
        let link = ResponsesLink(apiKey: key, config: openAIConfig())
        self.link = link
        let settings = model.settings
        let textReader = VisionTextReader(capturer: capture)
        let builder = ObservationBuilder(scene: scene, ax: ax, screen: capture, user: arbiter, hints: hints,
                                         ownPID: ProcessInfo.processInfo.processIdentifier,
                                         blockedBundleIDs: Set(settings.blockedBundleIDs),
                                         blockedHosts: Set(settings.blockedHosts.map { $0.lowercased() }), textReader: textReader)
        let settle = SettleDetector(screen: capture, axEvents: ax.events())
        let trace = try? TraceWriter(directory: Self.tracesDirectory, includeImages: settings.recordFramesInTrace)
        let health = self.health
        let custom = settings.customInstructions
        let deps = SessionDependencies(
            model: link, builder: builder, settle: settle, scene: scene, ax: ax, screen: capture, input: actuator,
            user: arbiter, health: health, approvals: presenter, judge: settings.useJudge ? TerraRiskJudge(link: link, spend: spendBook) : nil,
            trace: trace, hints: hints,
            facts: {
                let mode = await health.status().mode
                return MachineFacts(displays: SceneMonitor.displays(), keyboardLayout: KeyboardLayout.currentName(),
                                    uiLanguage: MachineInfo.uiLanguage(), runningApps: MachineInfo.runningAppNames(),
                                    customInstructions: custom, operatingMode: mode, date: MachineInfo.today())
            })
        var sessionDeps = deps
        // Without its key (macOS was told not to give it) the list is neither read nor written, like
        // the memory: a save now would replace the sealed list with a readable one.
        sessionDeps.taskListURL = storageKey == nil ? nil : AppPaths.taskList
        sessionDeps.taskListKey = storageKey
        sessionDeps.memory = memory
        sessionDeps.textReader = textReader
        sessionDeps.spend = spendBook
        let session = Session(deps: sessionDeps, config: settings.sessionConfig())
        self.session = session
        await session.start()
        if let reason = model.systemPauseReason { await session.systemPause(reason) }
        await listener?.refreshClassifier()
        listener?.update()
        let events = session.events
        sessionEvents = Task { [weak self] in
            for await e in events { self?.apply(e) }
        }
    }

    /// Settings saved. Only rebuild the session (which ends a running task) when something the
    /// connection or the session's fixed dependencies depend on changed.
    private func settingsSaved(old: AppSettings, new s: AppSettings) async {
        try? await capture.setExclusions(bundleIDs: Set(s.blockedBundleIDs))
        if old.dailySpendCeiling != s.dailySpendCeiling { spendBook.setCeiling(s.dailySpendCeiling) }
        let needsRebuild = old.model != s.model || old.fastTier != s.fastTier || old.useWebSocket != s.useWebSocket
            || old.useJudge != s.useJudge || old.recordFramesInTrace != s.recordFramesInTrace
            || old.customInstructions != s.customInstructions
        if needsRebuild || session == nil {
            await rebuildSession()
        } else {
            await session?.update(config: s.sessionConfig())
        }
        if !s.speakReplies { speaker.stop() }
        if old.tellMediaApart != s.tellMediaApart, old.listeningMode == s.listeningMode { listener.update() }
        if old.useHeadsetMic != s.useHeadsetMic, s.listeningMode.alwaysOn { listener.shutdownMicrophoneForRestart(); listener.update() }
        if old.listeningMode != s.listeningMode || old.hearWhileSpeaking != s.hearWhileSpeaking {
            if old.listeningMode != s.listeningMode { listener.muted = false }
            listener.shutdownMicrophoneForRestart()
            listener.update()
        }
        if old.islandPlacement != s.islandPlacement { hud.placementChanged() }
    }

    private func refreshMemoryList() {
        model.memoryFacts = memory.facts.sorted { ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt) }
        model.memoryRoutines = memory.routines.sorted { $0.lastWorkedAt > $1.lastWorkedAt }
    }

    // MARK: Session events → UI

    /// What the owner sees is `AppModel.apply`; here are the windows, the marks on screen, the
    /// sounds and the speech that go with it.
    private func apply(_ e: SessionEvent) {
        model.apply(e)
        switch e {
        case .state(let s, _):
            overlay.setWorking([.planning, .acting, .settling, .watching].contains(s))
            if s == .confirming || s == .paused || s == .degraded { hud.show() }
        case .answer(let t):
            if model.settings.speakReplies { speaker.speak(t) }
        case .question(let t, _):
            hud.show()
            NSSound(named: "Tink")?.play()
            if model.settings.speakReplies { speaker.speak(t) }
        case .willAct(let rect, let verb, let window):
            overlay.showTarget(rect.rect, verb: verb, window: window)
        case .stage(let v): stageOverlay.show(v)
        case .error, .brief, .outcome, .answerReady: hud.show()
        case .tasks:
            // The rows are on screen with this update: their `clock` records (final plan 8).
            let s = session
            Task { await s?.rowsDrawn() }
        case .memoryChanged:
            refreshMemoryList()
        case .heldBrief(let b):
            if b != nil { hud.show() }
        case .explanation(_, let text):
            hud.show()
            if model.settings.speakReplies { speaker.speak(LongAnswer.summary(text)) }
        case .progress, .serviceTier, .say, .spend, .notice, .modeChanged, .transcript, .softStop, .stageLine: break
        }
    }

    // MARK: Health (plan 10.3)

    func refreshHealth() async {
        let h = await health.status()
        await applyHealth(h)
    }

    private func applyHealth(_ h: HealthStatus) async {
        let lostScreenRecording = model.permissions[.screenRecording] == .granted && h.permissions[.screenRecording] != .granted
        model.permissions = h.permissions
        model.mode = h.mode
        model.healthIssues = h.issues
        if lostScreenRecording {
            model.healthNotice = "Screen Recording was turned off. macOS asks from time to time to confirm it again; turn Fasty back on in System Settings › Privacy & Security › Screen & System Audio Recording."
            model.log(.notice, "Screen Recording was turned off; Fasty continues with accessibility only.")
            hud.show()
        }
        if h.has(.screenRecording), !capture.isRunning { await ensureCapture() }
        await verifyGrants()
    }

    /// Start screen capture if it is allowed and not running. Counts failures while macOS says
    /// the permission is granted, which points at a stale grant (signature change).
    private func ensureCapture() async {
        guard !captureStarting, !capture.isRunning, model.systemPauseReason == nil,
              Permissions.state(.screenRecording) == .granted else { return }
        captureStarting = true
        defer { captureStarting = false }
        do {
            try await capture.start(displayID: nil)
            try? await capture.setExclusions(bundleIDs: Set(model.settings.blockedBundleIDs))
            captureFailures = 0
            if model.healthNotice?.hasPrefix("Screen capture stopped") == true { model.healthNotice = nil }
        } catch {
            captureFailures += 1
        }
    }

    /// The capture stream stopped (display change, permission withdrawn, re-approval prompt):
    /// re-poll health at once and restart capture if possible.
    private func captureStopped(_ reason: String) async {
        if model.systemPauseReason != nil { return } // restarted on wake
        model.log(.notice, "Screen capture stopped: \(reason)")
        model.healthNotice = "Screen capture stopped: \(reason). Fasty is restarting it."
        hud.show()
        await refreshHealth()
        if !capture.isRunning, Permissions.state(.screenRecording) == .granted {
            try? await Task.sleep(for: .seconds(1))
            await ensureCapture()
        }
        if capture.isRunning {
            model.healthNotice = nil
            model.log(.notice, "Screen capture restarted.")
        } else if Permissions.state(.screenRecording) != .granted {
            model.healthNotice = "Screen Recording is off. macOS may be asking you to confirm it again; Fasty works with accessibility only until you do."
        }
        await verifyGrants()
    }

    /// Find permissions that macOS reports as granted but that fail in practice (plan 10.3,
    /// signature changes).
    func verifyGrants() async {
        var broken: [PermissionKind] = []
        if Permissions.state(.accessibility) == .granted, !(await Self.accessibilityWorks()) {
            broken.append(.accessibility)
        }
        if Permissions.state(.inputMonitoring) == .granted, !arbiter.listenTapHealthy, !arbiter.startListening() {
            broken.append(.inputMonitoring)
        }
        if Permissions.state(.screenRecording) == .granted, !capture.isRunning, captureFailures >= 2 {
            broken.append(.screenRecording)
        }
        if broken != model.grantMismatches {
            model.grantMismatches = broken
            if !broken.isEmpty {
                model.log(.error, "\(broken.map(\.displayName).joined(separator: ", ")): \(AppModel.signatureMismatchHint)")
                hud.show()
            }
        }
    }

    /// Reads one attribute from Finder. With a stale grant `AXIsProcessTrusted()` is true but
    /// every call fails with `kAXErrorAPIDisabled`.
    nonisolated static func accessibilityWorks() async -> Bool {
        await Task.detached {
            let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier
            guard let pid else { return true }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 1.0)
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &value) != .apiDisabled
        }.value
    }

    // MARK: Lock screen, user switching, sleep (plan 10.4)

    private func systemPauseChanged(_ reason: String?) async {
        let was = model.systemPauseReason
        model.systemPauseReason = reason
        if let reason {
            if was == nil { model.log(.notice, "Paused: \(reason).") }
            speaker.stop()
            listener.update()
            await session?.systemPause(reason)
        } else if was != nil {
            model.log(.notice, "Back. Fasty continues from a fresh look at the screen.")
            await session?.systemResume()
            listener.update()
            await refreshHealth()
            await ensureCapture()
        }
    }

    // MARK: Hotkeys

    private func handle(_ key: Hotkey) async {
        switch key {
        case .talkPressed:
            listener.keyDown()
        case .talkReleased:
            listener.keyUp()
        case .typeInput: hud.showInput()
        case .stop, .escapeTwice:
            speaker.stop()
            listener.userStopped()
            if presenter.isShowing { presenter.hotkey(approve: false) }
            await session?.stop(from: .key)
        case .approve: if presenter.isShowing { presenter.hotkey(approve: true) }
        case .decline: if presenter.isShowing { presenter.hotkey(approve: false) }
        }
    }

    private func prewarm() {
        guard let session else { return }
        Task { await session.prewarm() }
    }

    private static let askedKey = "dev.fasty.askedPermissions.v1"

    private func noKey() {
        model.log(.error, "Add your OpenAI key in setup first.")
        setup.showOnboarding(at: .key)
    }

    // MARK: UI actions

    private func wireModelActions() {
        model.submit = { [weak self] text in
            guard let self else { return }
            guard let session = self.session else { return self.noKey() }
            if let reason = self.model.systemPauseReason {
                self.model.log(.notice, "Fasty is paused because \(reason).")
                return
            }
            self.model.log(.user, text)
            self.model.newInstruction()
            _ = session
            // Typed lines go through the Gate too: "cancel the calendar one", an answer, "stop".
            Task { await self.listener.typed(text, clicked: false) }
        }
        model.answer = { [weak self] text in
            guard let self, self.session != nil else { return }
            self.model.log(.user, text)
            Task { await self.listener.typed(text, clicked: true) }
        }
        model.stop = { [weak self] in
            self?.model.newInstruction()
            self?.speaker.stop()
            self?.listener.userStopped()
            Task { await self?.session?.stop(from: .click) }
        }
        model.inputOpened = { [weak self] in self?.prewarm() }
        model.openSetup = { [weak self] in self?.setup.showOnboarding(at: .permissions) }
        presenter.anchor = { [weak self] in
            guard let self, let f = self.hud.frame else { return nil }
            return (f, self.hud.opensUp)
        }
        model.closeStage = { [weak self] in
            Task { await self?.session?.closeStage() }
        }
        model.requestPermission = { [weak self] p in
            Task {
                await Permissions.request(p)
                self?.model.askedPermissions.insert(p)
                UserDefaults.standard.set(self?.model.askedPermissions.map(\.rawValue), forKey: Self.askedKey)
                if p == .inputMonitoring { self?.arbiter.startListening() }
                await self?.refreshHealth()
            }
        }
        model.askedPermissions = Set((UserDefaults.standard.stringArray(forKey: Self.askedKey) ?? []).compactMap(PermissionKind.init))
        model.openPermissionSettings = { p in
            Task {
                // An app that never asked is not in the list there.
                await Permissions.request(p)
                Permissions.openSettings(p)
            }
        }
        model.saveAPIKey = { [weak self] key in
            let ok = APIKeyStore.save(key)
            self?.loadKey()
            Task { await self?.rebuildSession() }
            return ok
        }
        model.deleteAPIKey = { [weak self] in
            APIKeyStore.delete()
            self?.loadKey()
            Task { await self?.rebuildSession() }
        }
        var savedSettings = model.settings
        model.settingsChanged = { [weak self] s in
            guard let self else { return }
            s.save()
            let old = savedSettings
            savedSettings = s
            Task { await self.settingsSaved(old: old, new: s) }
        }
        model.toggleMicrophone = { [weak self] in
            guard let self else { return }
            if !self.model.settings.listeningMode.alwaysOn {
                // Turning the microphone on from the menu switches to just talk.
                self.listener.muted = false
                self.model.settings.listeningMode = .handsFree
                self.model.settingsChanged(self.model.settings)
                self.model.log(.notice, "Listening. Just talk; tap ⌥Space to mute.")
            } else {
                self.listener.muted.toggle()
                self.model.log(.notice, self.listener.muted ? "Microphone off." : "Listening again.")
            }
            self.listener.update()
        }
        model.resetMemory = { [weak self] in
            guard let self else { return }
            if let session = self.session {
                Task { await session.resetMemory() }
            } else {
                self.memory.clear()
                self.refreshMemoryList()
            }
        }
        model.deleteMemoryItem = { [weak self] id in
            self?.memory.delete(id)
            self?.refreshMemoryList()
        }
        model.refreshMemory = { [weak self] in self?.refreshMemoryList() }
        refreshMemoryList()
        model.openTraces = {
            try? FileManager.default.createDirectory(at: Self.tracesDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(Self.tracesDirectory)
        }
        model.deleteAllTraces = { [weak self] in self?.deleteAllTraces() }
        model.runSelfTest = { [weak self] in Task { await self?.selfTest() } }
    }

    /// One-click purge of every local trace (plan 17, SECURITY.md).
    private func deleteAllTraces() {
        let fm = FileManager.default
        let dir = Self.tracesDirectory
        let before = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.count ?? 0
        TraceWriter.purge(directory: dir, olderThanDays: 0)
        // Anything else in the folder (debug frames) goes too.
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: f) }
        model.traceMessage = before == 0 ? "There were no traces to delete." : "Deleted \(before) trace file\(before == 1 ? "" : "s")."
        // The open trace file was deleted; an idle session starts a new one.
        if session != nil, !model.state.isBusy { Task { await rebuildSession() } }
    }

    // MARK: Quit

    /// Called from `applicationWillTerminate`. Releases held keys and buttons synchronously, then
    /// gives the session at most 1.5 s to shut down, which it needs only when windows Fasty
    /// placed go back to where they were (THIRD_RUN_PLAN L9). The main run loop keeps turning while it
    /// waits, so work the shutdown needs from the main actor cannot deadlock.
    func shutdownForQuit() {
        speaker.stop()
        // Only what Fasty itself is holding: a ⌘ the user still holds from ⌘Q stays held.
        Actuator.releaseEverythingNow(onlyIfFastyHolds: true)
        sessionEvents?.cancel()
        for t in tasks { t.cancel() }
        let s = session
        session = nil
        let done = DoneFlag()
        Task.detached {
            await s?.shutdown()
            done.set()
        }
        let deadline = Date().addingTimeInterval(1.5)
        while !done.isSet, Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.01)))
        }
    }
}
