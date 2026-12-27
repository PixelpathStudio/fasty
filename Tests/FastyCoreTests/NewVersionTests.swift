@testable import FastyCore
import Foundation
import Testing

@Suite("A newer published version")
struct NewVersionTests {
    func answer(_ tag: String, page: String = "https://github.com/PixelpathStudio/fasty/releases/tag/x", more: String = "") -> Data {
        Data(#"{"tag_name":"\#(tag)","html_url":"\#(page)"\#(more)}"#.utf8)
    }

    @Test("Told only when it is newer, by number")
    func newer() {
        #expect(NewVersion(answer: answer("v1.0.1"), newerThan: "1.0.0")?.version == "1.0.1")
        #expect(NewVersion(answer: answer("1.10"), newerThan: "1.9.4") != nil)
        for old in ["v1.0.0", "1.0", "0.9.9"] { #expect(NewVersion(answer: answer(old), newerThan: "1.0.0") == nil, "\(old)") }
        #expect(NewVersion(answer: answer("nightly"), newerThan: "1.0.0") == nil)
    }

    @Test("Never a draft, a trial version, another site's page or an answer that is no release")
    func onlyOurs() {
        #expect(NewVersion(answer: answer("v2.0", more: #","prerelease":true"#), newerThan: "1.0") == nil)
        #expect(NewVersion(answer: answer("v2.0", more: #","draft":true"#), newerThan: "1.0") == nil)
        for page in ["https://evil.example/PixelpathStudio/fasty/", "http://github.com/PixelpathStudio/fasty/", "https://github.com/someone/fasty/", "https://github.com/PixelpathStudio/fasty-other/"] {
            #expect(NewVersion(answer: answer("v2.0", page: page), newerThan: "1.0") == nil, "\(page)")
        }
        #expect(NewVersion(answer: Data(#"{"message":"Not Found"}"#.utf8), newerThan: "1.0") == nil)
    }
}
