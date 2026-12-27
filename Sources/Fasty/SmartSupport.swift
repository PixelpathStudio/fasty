import FastyCore
import Foundation

// App-side support for smart listening (docs/VOICE_PLAN.md): the day's spending.

/// What Fasty spent today, every kind of call (SMART_DESIGN_PLAN 5.14), for the daily ceiling.
/// Kept in UserDefaults; resets at local midnight.
enum SpendStore {
    static let key = "dev.fasty.dailySpend.v1"

    static func load(cap: Double) -> SpendLedger {
        var l = (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode(SpendLedger.self, from: $0) } ?? SpendLedger(cap: cap)
        l.cap = cap
        return l
    }

    static func save(_ l: SpendLedger) {
        if let d = try? JSONEncoder().encode(l) { UserDefaults.standard.set(d, forKey: key) }
    }
}
