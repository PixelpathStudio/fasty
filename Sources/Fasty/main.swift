import AppKit
import FastyCore
import FastyMac
import FastyUI

// The crash watchdog is this same executable started with `--watchdog <pid>` (plan 8.3). It
// must never start the app.
Watchdog.runIfRequested()

/// Fasty runs as a menu bar app with no Dock icon (LSUIElement).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var controller: AppController?
    private var statusItem: NSStatusItem?
    private var menuStatus: MenuBarStatus?
    private var micItem: NSMenuItem?
    private var voiceItem: NSMenuItem?
    private var listeningItem: NSMenuItem?
    private var recentItem: NSMenuItem?
    private var versionItem: NSMenuItem?

    private var watchdog: Process?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Read and re-arm the clean-quit marker before anything else can fail.
        let lastTask = LastRun.begin()
        // Text-input APIs are main-thread only; read them here once (see KeyboardLayout).
        KeyboardLayout.prime()
        watchdog = Watchdog.spawn()
        guard LaunchLocation.checkAndWarn() else {
            NSApp.terminate(nil)
            return
        }
        let c = AppController()
        controller = c
        buildMenu(model: c.model)
        buildEditMenu()
        Task { await c.start(lastTask: lastTask) }
    }

    /// Never blocks the main thread for more than about 300 ms (plan 8.3).
    func applicationWillTerminate(_ notification: Notification) {
        LastRun.markCleanQuit()
        if let controller {
            controller.shutdownForQuit()
        } else {
            Actuator.releaseEverythingNow(onlyIfFastyHolds: true)
        }
    }

    /// A menu bar app has no main menu, and without an Edit menu ⌘V, ⌘C, ⌘X, ⌘A and ⌘Z do
    /// nothing in text fields (the API key field, settings). This menu is never shown: Fasty is an
    /// accessory app, but its key equivalents still reach the focused field.
    private func buildEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }

    private func buildMenu(model: AppModel) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // Fasty's silhouette, with a state dot and a slash when the microphone is off.
        menuStatus = MenuBarStatus(item: item, model: model)
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Fasty", action: #selector(showHUD), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Type an Instruction  ⌥⇧Space", action: #selector(typeInstruction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Stop  ⌃⌥Esc", action: #selector(stop), keyEquivalent: "").target = self
        let mic = NSMenuItem(title: "Turn Microphone Off", action: #selector(toggleMic), keyEquivalent: "")
        mic.target = self
        menu.addItem(mic)
        micItem = mic
        menu.delegate = self
        let listening = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        listening.isEnabled = false
        menu.addItem(listening)
        listeningItem = listening
        let voice = NSMenuItem(title: "Set Up Your Voice…  30 s", action: #selector(voiceSetup), keyEquivalent: "")
        voice.target = self
        menu.addItem(voice)
        voiceItem = voice
        menu.addItem(.separator())
        let recent = NSMenuItem(title: "Recent Tasks", action: nil, keyEquivalent: "")
        recent.submenu = NSMenu(title: "Recent Tasks")
        menu.addItem(recent)
        recentItem = recent
        menu.addItem(.separator())
        let version = NSMenuItem(title: "", action: #selector(openNewVersion), keyEquivalent: "")
        version.target = self
        version.isHidden = true
        menu.addItem(version)
        versionItem = version
        menu.addItem(withTitle: "Permissions & Setup…", action: #selector(onboarding), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Open Traces Folder", action: #selector(traces), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Fasty", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func showHUD() { controller?.hud.show() }
    @objc private func typeInstruction() { controller?.hud.showInput() }
    @objc private func stop() { controller?.model.stop() }
    @objc private func toggleMic() { controller?.model.toggleMicrophone() }
    @objc private func openNewVersion() {
        if let v = controller?.model.newVersion { NSWorkspace.shared.open(v.page) }
    }
    @objc private func voiceSetup() { controller?.model.openEnrolment() }

    /// The microphone item matters only for hands-free listening; its title says what it will do.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let model = controller?.model, let mic = micItem else { return }
        mic.isHidden = !model.settings.listeningMode.alwaysOn
        voiceItem?.isHidden = !model.voiceSetupNeeded
        versionItem?.isHidden = model.newVersion == nil
        versionItem?.title = "Fasty \(model.newVersion?.version ?? "") Is Out…"
        mic.title = model.microphoneMuted ? "Turn Microphone On  ⌥Space" : "Turn Microphone Off  ⌥Space"
        // What Fasty reacts to right now.
        let mode: String
        switch model.settings.listeningMode {
        case .holdToTalk: mode = "Listening: while you hold ⌥Space"
        case .handsFree: mode = model.microphoneMuted ? "Listening: off" : "Listening: just talk"
        }
        listeningItem?.title = mode + (model.listeningNote.map { model.settings.listeningMode.alwaysOn && !model.microphoneMuted ? " · \($0)" : "" } ?? "")
        // The last ten tasks with their status (plan 4.9).
        if let sub = recentItem?.submenu {
            sub.removeAllItems()
            let tasks = model.taskList.suffix(10).reversed()
            if tasks.isEmpty {
                let none = NSMenuItem(title: "No tasks yet", action: nil, keyEquivalent: "")
                none.isEnabled = false
                sub.addItem(none)
            }
            for t in tasks {
                let item = NSMenuItem(title: "\(Self.statusWord(t.status))  \(String(t.text.prefix(60)))", action: nil, keyEquivalent: "")
                item.isEnabled = false
                if let d = t.detail { item.toolTip = d }
                sub.addItem(item)
            }
        }
    }
    static func statusWord(_ s: TaskStatus) -> String {
        switch s {
        case .queued: "Waiting"
        case .running: "Working"
        case .waiting: "Needs you"
        case .paused: "Paused"
        case .done: "Done"
        case .incomplete: "Incomplete"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    @objc private func onboarding() { controller?.setup.showOnboarding(at: .permissions) }
    @objc private func settings() { controller?.setup.showSettings() }
    @objc private func traces() { controller?.model.openTraces() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
