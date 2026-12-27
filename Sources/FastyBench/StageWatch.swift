import AppKit
import FastyCore
import FastyPlatform
import Foundation

/// What the owner sees of an explanation (STAGE_PLAN 5): each beat as it stood when the next
/// one began, for the judge, and where words lay on what is explained or off the screen.
final class StageWatch: @unchecked Sendable {
    private let lock = NSLock()
    /// Each line with the last picture that showed it: the drawing of a beat and its line come
    /// on the screen together.
    private var beats: [(view: StageView, line: String, page: Page?)] = []
    typealias Page = (image: CGImage, frame: CGRect)
    /// The run's own page as it is now.
    var page: (@Sendable () async -> Page?)?
    private(set) var covered = 0
    private(set) var offScreen = 0

    private var latest: StageView?
    private func isLatest(_ v: StageView) -> Bool { lock.withLock { latest == v } }
    private func pair(_ n: Int, _ v: StageView, _ p: Page) {
        lock.withLock { if beats[n].page == nil || v.marks.count >= beats[n].view.marks.count { beats[n].view = v; beats[n].page = p } }
    }

    func saw(_ e: SessionEvent) {
        lock.lock()
        defer { lock.unlock() }
        switch e {
        case .stage(let v?):
            if let line = v.marks.lazy.compactMap({ if case .caption(_, let t) = $0.shape { t.lines.joined(separator: " ") } else { nil } }).first {
                // The fullest view of a beat: at its end its marks may be leaving with the page.
                let onPage = page != nil && !(v.openings + v.pages).isEmpty
                latest = v
                if beats.last?.line != line { beats.append((v, line, nil)) }
                else if !onPage, v.marks.count >= beats[beats.count - 1].view.marks.count { beats[beats.count - 1] = (v, line, nil) }
                // A beat on a page is seen with that page under it, once it stands still.
                if onPage, let page {
                    let n = beats.count - 1
                    Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(500))
                        // The marks and the page of one moment: marks that moved since are not laid
                        // over a page they were not on.
                        guard self?.isLatest(v) == true, let p = await page(), self?.isLatest(v) == true else { return }
                        self?.pair(n, v, p)
                    }
                }
            }
            for m in v.marks {
                let r: CGRect
                switch m.shape {
                case .caption(let b, _), .words(let b, _), .note(let b, _), .tag(let b, _), .node(let b, _), .label(let b, _): r = b
                default: continue
                }
                if !v.display.insetBy(dx: -0.5, dy: -0.5).contains(r) { offScreen += 1 }
                if v.openings.contains(where: { let o = $0.intersection(r); return !o.isNull && o.width > 2 && o.height > 2 }) { covered += 1 }
            }
        default: break
        }
    }

    /// The beats as pictures of the screen, at most `most`, the last ones kept, and their lines.
    func material(most: Int = 16) -> (text: String, images: [EncodedImage])? {
        lock.lock()
        defer { lock.unlock() }
        guard !beats.isEmpty else { return nil }
        let images = beats.suffix(most).compactMap { StageRenderer.photo(of: $0.view, over: $0.page) }
        let lines = beats.enumerated().map { "\($0.offset + 1). \($0.element.line)" }.joined(separator: "\n")
        return ("What the assistant showed over the screen while it explained, one picture for each of its last \(images.count) lines, in order. Under a drawing the screen's own contents are left out: a part it left clear is white there. The lines it said, in order:\n\n" + lines, images)
    }
}
