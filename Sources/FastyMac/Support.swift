import CoreGraphics
import FastyPlatform
import Foundation

/// A lock around a value of any type, for platform classes that hold CoreFoundation objects.
final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()

    init(_ value: T) {
        self.value = value
    }

    @discardableResult
    func withLock<R>(_ body: (inout T) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    var current: T { withLock { $0 } }
}

/// A thread with its own run loop, for event taps and accessibility observers that must not
/// depend on the main thread being idle.
final class RunLoopThread: @unchecked Sendable {
    private let ready = DispatchSemaphore(value: 0)
    private var runLoop: CFRunLoop?
    private var thread: Thread?

    init(name: String) {
        let t = Thread { [unowned self] in
            self.runLoop = CFRunLoopGetCurrent()
            // A dummy source keeps the run loop alive when nothing else is attached.
            var ctx = CFRunLoopSourceContext()
            let source = CFRunLoopSourceCreate(nil, 0, &ctx)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            self.ready.signal()
            CFRunLoopRun()
        }
        t.name = name
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
        ready.wait()
    }

    var loop: CFRunLoop { runLoop! }

    /// Run a block on the thread and wait for it.
    func sync<R>(_ body: @escaping () -> R) -> R {
        if Thread.current == thread { return body() }
        let done = DispatchSemaphore(value: 0)
        var result: R?
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
            result = body()
            done.signal()
        }
        CFRunLoopWakeUp(loop)
        done.wait()
        return result!
    }
}

/// Tag placed in `eventSourceUserData` of every event Fasty posts (plan 8.3).
public let fastyEventTag: Int64 = 0x0046_4153_5459 // "FASTY"

extension CGRect {
    var mid: CGPoint { CGPoint(x: midX, y: midY) }
}

func normalizedTitle(_ s: String) -> String {
    s.lowercased()
        .replacingOccurrences(of: "…", with: "")
        .replacingOccurrences(of: "...", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}
