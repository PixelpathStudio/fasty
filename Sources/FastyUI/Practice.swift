import AppKit
import SwiftUI

/// The quick test, line by line: what the card shows is what is counted.
public enum SelfTestStep: Int, CaseIterable, Sendable {
    case permissions, box, typing, notice, screen, openAI

    var title: String {
        switch self {
        case .permissions: "Check the permissions"
        case .box: "Tick a box"
        case .typing: "Type a few words"
        case .notice: "Hear the keyboard"
        case .screen: "See the screen"
        case .openAI: "Reach OpenAI"
        }
    }
}

public struct SelfTestResult: Equatable, Sendable {
    public var step: SelfTestStep
    public var passed: Bool
    /// What was seen, or what to do about it.
    public var detail: String

    public init(_ step: SelfTestStep, _ passed: Bool, _ detail: String) {
        self.step = step
        self.passed = passed
        self.detail = detail
    }
}

/// The box and the field on the card that Fasty uses while you watch. Nothing outside Fasty's own
/// window is touched.
public struct Practice: Equatable, Sendable {
    public var ticked = false
    public var text = ""

    public init(ticked: Bool = false, text: String = "") {
        self.ticked = ticked
        self.text = text
    }
}

/// Where the card's controls are on the screen, for real clicks.
@MainActor
public final class PracticeSpots {
    public enum Spot: Hashable { case box, field }

    private final class Weak { weak var view: NSView?; init(_ v: NSView) { view = v } }
    private var views: [Spot: Weak] = [:]

    func place(_ spot: Spot, _ view: NSView) { views[spot] = Weak(view) }

    public var window: NSWindow? { views[.box]?.view?.window }

    /// The middle of a control, as a global Quartz point (top-left origin).
    public func centre(_ spot: Spot) -> CGPoint? {
        guard let v = views[spot]?.view, let w = v.window, let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let r = w.convertToScreen(v.convert(v.bounds, to: nil))
        return CGPoint(x: r.midX, y: top - r.midY)
    }

    /// Whether a click there lands in setup's own window, and nothing lies over it.
    public func isClear(_ p: CGPoint) -> Bool {
        guard let w = window, let top = NSScreen.screens.first?.frame.maxY else { return false }
        return NSWindow.windowNumber(at: NSPoint(x: p.x, y: top - p.y), belowWindowWithWindowNumber: 0) == w.windowNumber
    }
}

/// Only marks a place: clicks go to the control over it.
private final class MarkView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct SpotMark: NSViewRepresentable {
    let spot: PracticeSpots.Spot
    let spots: PracticeSpots

    func makeNSView(context: Context) -> NSView { let v = MarkView(); spots.place(spot, v); return v }
    func updateNSView(_ v: NSView, context: Context) { spots.place(spot, v) }
}

struct PracticeCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let p = model.practice
        VStack(spacing: 0) {
            ForEach(SelfTestStep.allCases, id: \.self) { step in
                if step != .permissions { line }
                row(step) {
                    switch step {
                    case .box:
                        Button { model.practice.ticked.toggle() } label: {
                            Image(systemName: p.ticked ? "checkmark.square.fill" : "square")
                                .font(.system(size: 20)).foregroundStyle(p.ticked ? FastyTheme.primary : FastyTheme.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(SpotMark(spot: .box, spots: model.practiceSpots))
                        .accessibilityLabel(p.ticked ? "Practice box, ticked" : "Practice box, empty")
                    case .typing:
                        TextField("", text: $model.practice.text)
                            .textFieldStyle(.plain).font(.system(size: 13))
                            .padding(.horizontal, 10).frame(width: 200, height: 28)
                            .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.small).fill(FastyTheme.ground))
                            .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.small).strokeBorder(FastyTheme.line))
                            .background(SpotMark(spot: .field, spots: model.practiceSpots))
                            .accessibilityLabel("Practice field")
                    case .permissions, .notice, .screen, .openAI: EmptyView()
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
        .clipShape(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium))
        .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line))
        // The card is Fasty's to use, only while the test runs.
        .allowsHitTesting(model.selfTestRunning)
    }

    private var line: some View { Rectangle().fill(FastyTheme.line).frame(height: 1).padding(.leading, 48) }

    private func row<C: View>(_ step: SelfTestStep, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 14) {
            SelfTestMark(passed: model.selfTest.first { $0.step == step }?.passed).font(.system(size: 18))
            Text(step.title).font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 16).frame(height: 46)
    }
}

/// Passed, did not pass, or not done yet.
struct SelfTestMark: View {
    let passed: Bool?

    var body: some View {
        Image(systemName: passed == nil ? "circle" : (passed! ? "checkmark.circle.fill" : "xmark.circle.fill"))
            .foregroundStyle(passed == nil ? FastyTheme.secondary : (passed! ? FastyTheme.done : FastyTheme.emberText))
            .accessibilityLabel(passed == nil ? "Not done yet" : (passed! ? "Passed" : "Did not pass"))
    }
}
