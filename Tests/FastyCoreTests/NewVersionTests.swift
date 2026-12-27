@testable import FastyCore
import Foundation
import Testing

@Suite("A newer published version")
struct NewVersionTests {
    func told(_ version: String, have: String) -> String? {
        NewVersion(answer: Data(#"{"version":"\#(version)"}"#.utf8), newerThan: have)?.version
    }

    @Test("Told only when it is newer, by number")
    func newer() {
        #expect(told("1.0.1", have: "1.0.0") == "1.0.1")
        #expect(told("1.10", have: "1.9.4") == "1.10")
        for old in ["1.0.0", "1.0", "0.9.9"] { #expect(told(old, have: "1.0.0") == nil, "\(old)") }
        #expect(told("nightly", have: "1.0.0") == nil)
    }

    @Test("An answer that names no version tells nothing: a page that is not there, an empty one")
    func noVersion() {
        for answer in ["<!DOCTYPE html><title>Not found</title>", "", "{}", #"{"version":2}"#] {
            #expect(NewVersion(answer: Data(answer.utf8), newerThan: "1.0") == nil, "\(answer)")
        }
    }

    @Test("It is asked for, and opened, on Fasty's own website only")
    func ourSite() {
        #expect(NewVersion.latest.absoluteString == "https://fasty.pixelpathstudio.in/latest.json")
        #expect(NewVersion.page.host() == NewVersion.latest.host())
    }
}
