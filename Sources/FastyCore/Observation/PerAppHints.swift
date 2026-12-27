import FastyPlatform
import Foundation
import Synchronization

/// Facts learned per app bundle id, written by the harness from measurements, never by the
/// model from screen content (plan 7.4).
public struct AppHint: Codable, Sendable, Equatable {
    /// Quiet window for settle detection, milliseconds.
    public var settleQuietMs: Double?
    /// Text entry method that worked last: "set", "unicode", "paste".
    public var textEntry: String?
    public var notes: [String]

    public init(settleQuietMs: Double? = nil, textEntry: String? = nil, notes: [String] = []) {
        self.settleQuietMs = settleQuietMs
        self.textEntry = textEntry
        self.notes = notes
    }
}

public final class PerAppHints: Sendable {
    private let state: Mutex<[String: AppHint]>
    private let url: URL?

    public init(url: URL?) {
        self.url = url
        var loaded: [String: AppHint] = [:]
        if let url, let data = try? Data(contentsOf: url) {
            loaded = (try? JSONDecoder().decode([String: AppHint].self, from: data)) ?? [:]
        }
        state = Mutex(loaded)
    }

    public func hint(for bundleID: String?) -> AppHint {
        guard let bundleID else { return AppHint() }
        return state.withLock { $0[bundleID] } ?? AppHint()
    }

    public func update(_ bundleID: String?, _ change: (inout AppHint) -> Void) {
        guard let bundleID else { return }
        state.withLock { dict in
            var h = dict[bundleID] ?? AppHint()
            change(&h)
            dict[bundleID] = h
        }
        save()
    }

    public func reset() {
        state.withLock { $0.removeAll() }
        save()
    }

    public func all() -> [String: AppHint] { state.withLock { $0 } }

    private func save() {
        guard let url else { return }
        let snapshot = state.withLock { $0 }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(snapshot) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
