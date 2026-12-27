import AppKit
import CoreGraphics
import Foundation

/// Whether you are on a call (plan 5.1). During a call nothing goes to the judge and Fasty is
/// name only. Signals: another app has the mic open (that also covers Apple dictation), or a
/// meeting is in the front window: a meeting app's call window, or a meeting site in a browser
/// (a muted Meet tab may not hold the mic, yet the other people still come through the speakers).
public enum CallDetector {
    /// Apps that only hold the mic, or show a meeting window, during a call.
    public static let meetingApps: Set<String> = [
        "us.zoom.xos", "zoom.us", "com.microsoft.teams", "com.microsoft.teams2", "com.cisco.webexmeetings",
        "com.cisco.webex.meetings", "com.webex.meetingmanager", "com.apple.FaceTime",
    ]
    /// Apps that are calls only while they record (Slack huddles); recording alone already counts.
    public static let callsWhenRecording: Set<String> = ["com.tinyspeck.slackmacgap"]
    public static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.apple.Safari", "com.microsoft.edgemac", "company.thebrowser.Browser",
        "org.mozilla.firefox", "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "com.apple.SafariTechnologyPreview",
    ]
    /// Window titles of a meeting in progress.
// KEPT, safety table (privacy): window titles of a call in progress; in a call, speech is not for Fasty.
    public static let meetingTitles = ["Meet -", "Meet –", "Google Meet", "Zoom Meeting", "Zoom Webinar", "Microsoft Teams", "Webex"]
    /// Meeting apps' call windows (their idle windows have other titles).
// KEPT, safety table (privacy): as above, for meeting apps.
    static let appCallTitles = ["Zoom Meeting", "Zoom Webinar", "Meeting", "Webex"]

    /// The rule, as a pure function.
    public static func isCall(otherAppRecording: Bool, frontBundleID: String?, windowTitle: String?) -> Bool {
        if otherAppRecording { return true }
        guard let bundle = frontBundleID, let title = windowTitle, !title.isEmpty else { return false }
        if browsers.contains(bundle) {
            return meetingTitles.contains { title.localizedCaseInsensitiveContains($0) }
        }
        if meetingApps.contains(bundle) {
            if bundle == "com.apple.FaceTime" { return false } // FaceTime holds the mic during a call.
            return appCallTitles.contains { title.localizedCaseInsensitiveContains($0) }
        }
        return false
    }

    /// The live read: Core Audio plus the front window. The title needs Screen Recording
    /// permission (Fasty has it); without it only the mic signal counts.
    public static func current(activity: AudioActivity = .current()) -> Bool {
        let front = NSWorkspace.shared.frontmostApplication
        return isCall(otherAppRecording: activity.otherAppRecording, frontBundleID: front?.bundleIdentifier,
                      windowTitle: front.flatMap { frontWindowTitle(pid: $0.processIdentifier) })
    }

    static func frontWindowTitle(pid: pid_t) -> String? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0 else { continue }
            if let name = w[kCGWindowName as String] as? String, !name.isEmpty { return name }
        }
        return nil
    }
}
