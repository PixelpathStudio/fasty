import CoreGraphics
import FastyCore
import FastyPlatform
import Foundation
import Synchronization
import Testing

/// A click from the user, once the session listens for input.
func typed(_ h: Harness) async {
    try? await Task.sleep(for: .milliseconds(50))
    h.user.simulateUser()
    try? await Task.sleep(for: .milliseconds(100))
}

/// A scene whose front app follows what Fasty opens and activates.
final class MovableScene: SceneSource, @unchecked Sendable {
    let front = Mutex<pid_t>(4242)
    let fullScreen = Mutex(false)
    let display = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)
    let names: [pid_t: String] = [4242: "Fixture", 77: "Safari", 88: "Notes"]

    func scene() async -> Scene {
        let f = front.withLock { $0 }
        let full = fullScreen.withLock { $0 }
        let windows = names.keys.sorted { a, _ in a == f }.map { pid in
            WindowInfo(number: Int(pid), pid: pid, ownerName: names[pid]!, bundleID: pid == 77 ? "com.apple.Safari" : nil, title: names[pid],
                       bounds: pid == f && (full || zoomed.withLock { $0 }) ? display.frame : CGRect(x: 100, y: 100, width: 800, height: 600), layer: 0)
        }
        return Scene(windows: windows, displays: [display], frontmostPID: f, frontmostBundleID: nil, frontmostName: names[f],
                     displayGeneration: 0, spaceGeneration: 0)
    }
    /// What the window says (`AXFullScreen`); `zoomed` fills the display without it.
    let zoomed = Mutex(false)
    func frontWindowIsFullScreen() async -> Bool { fullScreen.withLock { $0 } }
    func events() -> AsyncStream<SceneEvent> { AsyncStream { _ in } }
    func topmostWindow(at point: CGPoint) async -> WindowInfo? { nil }
}
