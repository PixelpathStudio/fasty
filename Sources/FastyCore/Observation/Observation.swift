import CoreGraphics
import FastyPlatform
import Foundation

/// How Fasty observes an app (plan 5.5).
public enum ObservationMode: String, Sendable, Codable {
    case ax, hybrid, pixels
}

/// The state an observation was captured in. Commands planned against it are dropped if any of
/// it changes before they run (plan 5.5, freshness).
public struct FreshnessFingerprint: Sendable, Equatable {
    public var physicalInputCount: Int
    public var displayGeneration: Int
    public var spaceGeneration: Int
    public var targetPID: pid_t?
    public var targetWindowNumber: Int?
    public var capturedAt: MonoInstant
    /// The app in front when it was captured (nil: the target's). The target need not be in
    /// front (a task window side by side, or one that comes forward at its first step), so a
    /// plan goes stale when the front changes, not when the target isn't in front.
    public var frontPID: pid_t?
    /// The target window's frame at the look (global points). A point planned on the look is in
    /// the wrong place once the window moved or changed size (SMART_DESIGN_PLAN 5.4).
    public var windowFrame: CGRect?
    /// The target window's main scroll area and how far it was scrolled (0…1).
    public var scrollElement: ElementID?
    public var scrollPosition: Double?
    /// The target app's sheets and child windows over its window at the look, the window itself
    /// counted.
    public var childWindows: Int?

    public init(physicalInputCount: Int, displayGeneration: Int, spaceGeneration: Int, targetPID: pid_t?,
                targetWindowNumber: Int?, capturedAt: MonoInstant, frontPID: pid_t? = nil, windowFrame: CGRect? = nil,
                scrollElement: ElementID? = nil, scrollPosition: Double? = nil, childWindows: Int? = nil) {
        self.frontPID = frontPID
        self.windowFrame = windowFrame
        self.scrollElement = scrollElement
        self.scrollPosition = scrollPosition
        self.childWindows = childWindows
        self.physicalInputCount = physicalInputCount
        self.displayGeneration = displayGeneration
        self.spaceGeneration = spaceGeneration
        self.targetPID = targetPID
        self.targetWindowNumber = targetWindowNumber
        self.capturedAt = capturedAt
    }
}

/// One observation sent to the model.
public struct Observation: Sendable {
    public let id: ObservationID
    public let capturedAt: MonoInstant
    public let space: ObservationSpace
    public let targetPID: pid_t?
    public let targetApp: String
    public let targetBundleID: String?
    public let windowTitle: String?
    public let url: String?
    /// The text the model reads.
    public let text: String
    /// Attached screenshot, if any.
    public let image: EncodedImage?
    /// Elements visible in this observation, by id (target window and foreign windows).
    public let elements: [ElementID: ElementSummary]
    /// Processes whose windows the model was shown, and may therefore act on.
    public let visiblePIDs: Set<pid_t>
    public let fingerprint: FreshnessFingerprint
    public let mode: ObservationMode
    public let isDiff: Bool
    /// A stable hash of the target window's content, for stuck detection.
    public let contentHash: Int
    /// Text read from untrusted sources in this observation, for the injection check.
    public let untrustedText: String
    /// Large areas of the target window with no accessibility element inside (a canvas, a
    /// document page, media), in global points: found from the window's content at the look
    /// (SMART_DESIGN_PLAN 5.3).
    public let surfaces: [CGRect]

    /// The picture of the target window at the look, kept coarsely (nil: no screen capture): what
    /// a bare place looked like, to compare when Fasty is about to press there (SECOND_RUN_PLAN A3).
    public let picture: PictureSnapshot?
    /// Why it lists the whole window, and why it has a picture: for the trace.
    public var whyFull = "", whyPicture = ""
    /// How long each part of taking it lasted, in milliseconds: for the trace.
    public var partsMs: [String: Double] = [:]

    /// The same look with a line of the harness's after its text.
    func adding(_ line: String) -> Observation {
        var o = Observation(id: id, capturedAt: capturedAt, space: space, targetPID: targetPID, targetApp: targetApp, targetBundleID: targetBundleID,
                    windowTitle: windowTitle, url: url, text: text + "\n" + line, image: image, elements: elements, visiblePIDs: visiblePIDs,
                    fingerprint: fingerprint, mode: mode, isDiff: isDiff, contentHash: contentHash, untrustedText: untrustedText,
                    surfaces: surfaces, picture: picture)
        (o.whyFull, o.whyPicture, o.partsMs) = (whyFull, whyPicture, partsMs)
        return o
    }

    /// Whether a global point lies on one of the window's drawing surfaces.
    public func onSurface(_ p: CGPoint) -> Bool { surfaces.contains { $0.contains(p) } }

    public init(id: ObservationID, capturedAt: MonoInstant, space: ObservationSpace, targetPID: pid_t?,
                targetApp: String, targetBundleID: String?, windowTitle: String?, url: String?, text: String,
                image: EncodedImage?, elements: [ElementID: ElementSummary], visiblePIDs: Set<pid_t>,
                fingerprint: FreshnessFingerprint, mode: ObservationMode, isDiff: Bool, contentHash: Int,
                untrustedText: String, surfaces: [CGRect] = [], picture: PictureSnapshot? = nil) {
        self.surfaces = surfaces
        self.picture = picture
        self.id = id
        self.capturedAt = capturedAt
        self.space = space
        self.targetPID = targetPID
        self.targetApp = targetApp
        self.targetBundleID = targetBundleID
        self.windowTitle = windowTitle
        self.url = url
        self.text = text
        self.image = image
        self.elements = elements
        self.visiblePIDs = visiblePIDs
        self.fingerprint = fingerprint
        self.mode = mode
        self.isDiff = isDiff
        self.contentHash = contentHash
        self.untrustedText = untrustedText
    }

    public var urlHost: String? {
        guard let url, let u = URL(string: url) else { return nil }
        return u.host
    }
}
