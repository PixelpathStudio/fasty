import CoreGraphics
import FastyPlatform
import Testing
@testable import FastyMac

@Suite("What macOS says about a permission holds while Fasty puts up its Escape guard", .serialized)
struct PermissionAnswerTests {
    /// Needs the permission itself, so it runs where the tests' own terminal has it.
    @Test("Input control that is granted is never reported as missing while a tap is made (28 Dec: the first task was refused)",
          .enabled(if: CGPreflightPostEventAccess() && CGPreflightListenEventAccess()))
    func neverMissingWhileATapIsMade() async {
        let arbiter = InputArbiter()
        let guarding = Task {
            for _ in 0..<60 {
                await arbiter.setEscapeGuard(true)
                await arbiter.setEscapeGuard(false)
            }
        }
        let asking = Task.detached { (0..<60).filter { _ in Permissions.state(.postEvents) != .granted }.count }
        #expect(await asking.value == 0)
        await guarding.value
    }
}
