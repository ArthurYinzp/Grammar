import Foundation
import GrammarCore
import Testing
@testable import GrammarChecks

@Suite struct RemoteFindingGuardTests {
    let text = "Call foo_bar() with 3 items, it are fast."

    private func finding(_ original: String, _ replacement: String, remote: Bool) -> Finding {
        let edit = Edit(range: (text as NSString).range(of: original), original: original, replacement: replacement)
        return Finding(edit: edit, category: .grammar, reason: "Test", check: remote ? .fluency : .readability, isRemote: remote)
    }

    private func guarded(_ f: Finding, validated: Bool) -> Edit? {
        RemoteFindingGuard(text: text, options: CheckOptions(), dictionary: PersonalDictionary(),
                           alreadyValidated: validated).allowed(f)?.edit
    }

    @Test(arguments: [true, false])
    func protectedCodeStaysAsItIs(validated: Bool) {
        #expect(guarded(finding("foo_bar()", "foobar()", remote: true), validated: validated) == nil)
        #expect(guarded(finding("it are", "it is", remote: true), validated: validated)?.replacement == "it is")
    }

    @Test func offlineFindingsPassUnchanged() {
        let f = finding("foo_bar()", "foobar()", remote: false)
        #expect(guarded(f, validated: false) == f.edit)
    }
}
