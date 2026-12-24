import Foundation
import GrammarCore
import Testing
@testable import GrammarChecks

@Suite struct SkillTests {
    @Test func bundledSkillsLoadAndIncludeTheShippedRuleSets() throws {
        let catalog = BundledSkills.load()
        #expect(catalog.problems.isEmpty)
        let expected: Set<String> = [
            "academic-style", "business-clarity", "common-spelling", "conciseness-plus", "email-clarity", "email-tone",
            "grammar-essentials", "inclusive-language", "learner-english", "plain-language", "punctuation-spacing",
            "repetition-redundancy",
        ]
        #expect(Set(catalog.skills.map(\.document.id)) == expected)
        #expect(catalog.skills.reduce(0) { $0 + $1.document.rules.count } >= 300)
        #expect(catalog.skills.reduce(0) { $0 + $1.ruleIDs.count } >= 1400)
    }

    private struct RuleCases: Decodable {
        var rule: String
        var yes: [[String]]
        var no: [String]
    }

    /// `eval/checks/skills/cases.jsonl`: every bundled rule fixes its own mistakes and leaves correct sentences alone.
    @Test func everyBundledRuleHasCasesAndPassesThem() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("eval/checks/skills/cases.jsonl")
        let cases = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
            .map { try JSONDecoder().decode(RuleCases.self, from: Data($0.utf8)) }
        let skills = BundledSkills.load().skills
        let byRule = Dictionary(grouping: cases, by: \.rule)
        for skill in skills {
            for rule in skill.document.rules {
                let id = skill.document.id + "/" + rule.id
                let own = byRule[id] ?? []
                #expect(own.contains { !$0.yes.isEmpty } && own.contains { !$0.no.isEmpty }, "\(id) needs cases")
                let ids = skill.check.findingIDs(ofRule: id)
                func fixed(_ s: String) -> String {
                    Diff.apply(skill.check.ruleFindings(in: s).filter { ids.contains($0.ruleID ?? "") }.map(\.edit), to: s)
                }
                for c in own {
                    for pair in c.yes { #expect(fixed(pair[0]) == pair[1], "\(id)") }
                    for s in c.no { #expect(fixed(s) == s, "\(id)") }
                }
            }
        }
    }

    /// Only clear errors are errors, and only they may be applied without a look.
    @Test func stylePreferencesAreNeverErrorsOrAutoApplied() {
        for skill in BundledSkills.load().skills {
            let isStyle = !["spelling", "grammar", "punctuation"].contains(skill.document.category)
            for rule in skill.document.rules where isStyle {
                let severity = rule.severity ?? skill.severity
                #expect(severity == .error || !rule.canAutoApply, "\(skill.document.id)/\(rule.id)")
                if skill.document.id != "repetition-redundancy" { #expect(severity != .error, "\(skill.document.id)/\(rule.id)") }
            }
        }
    }

    @Test func aNewWordingBringsItsArticleAndTheTextsApostrophe() throws {
        let definition = try SkillDefinition(document: SkillDocument(
            id: "fit-test", name: "Fit test", category: "style",
            rules: [SkillRule(id: "r", type: .phrase, find: "end result", replace: "result", reason: "Shorter."),
                    SkillRule(id: "w", type: .phrase, find: "whitelist", replace: "allowlist", reason: "Plainer."),
                    SkillRule(id: "d", type: .phrase, find: "don't knows", replace: "don't know", reason: "Base verb.")]))
        func fixed(_ s: String) -> String { Diff.apply(definition.check.ruleFindings(in: s).map(\.edit), to: s) }
        #expect(fixed("An end result and a whitelist.") == "A result and an allowlist.")
        #expect(fixed("They don’t knows.") == "They don’t know.")
        #expect(fixed("Never write “end result” here.") == "Never write “end result” here.")
    }

    @Test(arguments: [
        ("honest honesty honestly honour honor honourable honorary hour hourly heir heiress heirloom", true),
        ("umbrella unusual unimportant uninteresting unidentified unintended uninstall unarmed undo unanimated usher us", true),
        ("utmost utter ulcer urban urgent urn onerous only orange apple idea umami x-ray", true),
        ("MRI FBI HIV NHS SMS RNA EU MP3 MSc LED X-ray F1 S-curve RSVP HTML 8 11 18 80", true),
        ("unanimous unanimously unanimity university unique unit union united uniform universal unilateral unary", false),
        ("user used useful usual usage usurp utensil utility utopia ubiquitous uranium urine urology ukulele uvula", false),
        ("European euphemism euro ewe one once oneself one-off ouija", false),
        ("historic house hotel honey honeymoon Honolulu year result", false),
        ("UK US USA USB URL UN UNESCO UNICEF UFO U-turn BBC PhD PDF T-shirt NASA 7 110", false),
    ]) func vowelSounds(words: String, vowel: Bool) {
        for w in words.split(separator: " ").map(String.init) {
            #expect(CompiledSkillRule.startsWithVowelSound(w) == vowel, "\(w)")
        }
    }

    /// In a text in capitals a word is no abbreviation.
    @Test func capitalsAloneAreNoAbbreviation() {
        #expect(!CompiledSkillRule.startsWithVowelSound("RESULT"))
        #expect(CompiledSkillRule.startsWithVowelSound("HONEST ANSWER"))
        #expect(!CompiledSkillRule.startsWithVowelSound("“university”"))
    }

    @Test func everyAlternativeBringsItsOwnArticle() throws {
        let definition = try SkillDefinition(document: SkillDocument(
            id: "fit-alternatives", name: "Fit alternatives", category: "style",
            rules: [SkillRule(id: "b", type: .phrase, find: "big", replace: "large", reason: "Plainer.",
                              alternatives: ["enormous", "huge"]),
                    SkillRule(id: "f", type: .phrase, find: "frank", replace: "direct", reason: "Plainer.",
                              alternatives: ["plain"])]))
        func finding(_ s: String) throws -> Finding { try #require(definition.check.ruleFindings(in: s).first) }
        let f = try finding("It was a big job.")
        #expect(f.edit.original == "a big" && f.edit.replacement == "a large")
        #expect(f.alternatives == ["an enormous", "a huge"])
        // No version needs another article: the article stays out of the fix.
        let same = try finding("It was a frank answer.")
        #expect(same.edit.original == "frank" && same.edit.replacement == "direct" && same.alternatives == ["plain"])
    }

    @Test func templateIsValidAndShowsEveryRuleClass() throws {
        let template = try #require(BundledSkills.files().first { $0.lastPathComponent == "_template.skill.json" })
        let definition = try SkillCatalog.parse(Data(contentsOf: template), file: template)
        #expect(Set(definition.document.rules.map(\.type)) == Set(SkillRuleKind.allCases))
        #expect(definition.compiledRules.count == definition.document.rules.count)
        #expect(definition.document.enabled == false)
        #expect(definition.document.id == "my-skill")
    }

    @Test func bundledPlainLanguageReplacesWordyPhrases() throws {
        let catalog = BundledSkills.load()
        let check = try #require(catalog.skills.first { $0.document.id == "plain-language" }).check
        let findings = check.ruleFindings(in: "In order to finish, we utilize the tools.")
        #expect(findings.map(\.edit.replacement) == ["To", "use"])
        #expect(findings.allSatisfy { $0.category == .readability })
    }

    @Test func bundledEnglishPacksCoverKeyPatterns() throws {
        let catalog = BundledSkills.load()
        func check(_ id: String) throws -> SkillCheck {
            try #require(catalog.skills.first { $0.document.id == id }).check
        }

        #expect(try check("common-spelling").ruleFindings(in: "I recieve it definately tommorow.")
            .map(\.edit.replacement) == ["receive", "definitely", "tomorrow"])
        let grammar = try check("grammar-essentials").ruleFindings(in: "A apple is a orange. We was late.")
        #expect(grammar.map(\.edit.replacement) == ["An apple", "an orange", "were"])
        #expect(try check("email-clarity").ruleFindings(in: "Please kindly revert back at your earliest convenience.")
            .map(\.edit.replacement) == ["Please", "revert", "when you can"])
        #expect(try check("email-tone").ruleFindings(in: "I just wanted to clarify ASAP.")
            .map(\.edit.replacement) == ["I want to clarify", "as soon as possible"])
        #expect(try check("conciseness-plus").ruleFindings(in: "We are able to make a decision on a daily basis.")
            .map(\.edit.replacement) == ["can", "decide", "daily"])
        #expect(try check("repetition-redundancy").ruleFindings(in: "the the end result")
            .map(\.edit.replacement) == ["the", "result"])
        #expect(try #require(catalog.skills.first { $0.document.id == "academic-style" }).trigger == .onDemand)
        #expect(try #require(catalog.skills.first { $0.document.id == "business-clarity" }).trigger == .onDemand)
    }

    /// Correct sentences a bundled rule would have broken without its context guard.
    @Test func bundledRulesLeaveCorrectSentencesAlone() throws {
        let catalog = BundledSkills.load()
        func edits(_ id: String, _ text: String) throws -> [String] {
            try #require(catalog.skills.first { $0.document.id == id }).check.ruleFindings(in: text).map(\.edit.replacement)
        }
        for (id, text) in [
            ("grammar-essentials", "He could of course come later."),
            ("grammar-essentials", "The might of the empire faded."),
            ("grammar-essentials", "You and he are late."),
            ("grammar-essentials", "Tom and she are here."),
            ("grammar-essentials", "The gift was given to many people."),
            ("grammar-essentials", "It was open to late arrivals."),
            ("grammar-essentials", "Fix your wrong answers first."),
            ("grammar-essentials", "One of you was late."),
            ("punctuation-spacing", "Edit the .gitignore file."),
            ("punctuation-spacing", "It costs .5 dollars."),
            ("punctuation-spacing", "The meeting is at 10:30."),
            ("punctuation-spacing", "See std::vector for details."),
            ("punctuation-spacing", "Is this ok ?:"),
            ("conciseness-plus", "At the moment of impact, the car stopped."),
            ("conciseness-plus", "We will conduct an investigation into the matter."),
            ("conciseness-plus", "Do not make an assumption about this."),
            ("conciseness-plus", "We provide assistance to students."),
            ("email-clarity", "The shop is further to the north."),
            ("email-clarity", "I was just checking in at the hotel."),
            ("email-tone", "We are awaiting your response."),
            ("plain-language", "The majority of the students passed."),
            ("plain-language", "The majority of them passed."),
            ("inclusive-language", "Click the disabled button."),
        ] {
            #expect(try edits(id, text) == [], "\(id): \(text)")
        }
        // The mistakes themselves are still found.
        for (id, text, fix) in [
            ("grammar-essentials", "I could of gone.", "could have"),
            ("grammar-essentials", "It is to late.", "too"),
            ("grammar-essentials", "You was late.", "were"),
            ("grammar-essentials", "I think your wrong.", "you're"),
            ("punctuation-spacing", "Hello , Sam", ","),
            ("punctuation-spacing", "Hello,Sam", ", "),
            ("plain-language", "The majority of students passed.", "Most"),
            ("inclusive-language", "We help the disabled.", "disabled people"),
            ("conciseness-plus", "I am busy at the moment.", "now"),
        ] {
            #expect(try edits(id, text) == [fix], "\(id): \(text)")
        }
    }

    @Test func phrasePreservesCaseAndWholeWords() throws {
        let definition = try SkillDefinition(document: SkillDocument(
            id: "phrase-test", name: "Phrase test", category: "style",
            rules: [SkillRule(id: "direct", type: .phrase, find: "very good", replace: "excellent",
                              reason: "More direct.")]))
        let findings = definition.check.ruleFindings(in: "Very good. VERY GOOD. A very goodness.")
        #expect(findings.map(\.edit.original) == ["Very good", "VERY GOOD"])
        #expect(findings.map(\.edit.replacement) == ["Excellent", "EXCELLENT"])
    }

    @Test func aWordListKeepsCaseAndGivesEachWordAnID() throws {
        let definition = try SkillDefinition(document: SkillDocument(
            id: "list", name: "List", category: "spelling",
            rules: [SkillRule(id: "all", type: .words, reason: "“%@” is right.",
                              words: ["teh": "the", "dont": "don't", "web site": "website"])]))
        let f = definition.check.ruleFindings(in: "Teh web  site dont work. It’s Teh’s, not TEH or pre-teh or teh_1.")
        #expect(f.map(\.edit.replacement) == ["The", "website", "don’t", "The"])
        #expect(f.map(\.ruleID) == ["list/teh", "list/web-site", "list/dont", "list/teh"])
        #expect(f.first?.reason == "“The” is right.")
        #expect(definition.ruleIDs == ["list/teh", "list/web-site", "list/dont"])
    }

    /// With a context the list is one rule; `define` and `needs` work in every type.
    @Test func aWordListWithAContextIsOneRule() throws {
        let definition = try SkillDefinition(document: SkillDocument(
            id: "list", name: "List", category: "grammar", define: ["WHO": "(?:we|they)"], rules: [
                SkillRule(id: "verb", type: .words, reason: "Use “%@”.", before: "\\b{{WHO}}\\s+$", words: ["is": "are"]),
                SkillRule(id: "skipped", type: .regex, find: "we", replace: "you", reason: "R.", needs: ["never"]),
            ]))
        let f = definition.check.ruleFindings(in: "Now we is here, he is there.")
        #expect(f.map(\.edit.replacement) == ["are"] && f.first?.ruleID == "list/verb")
    }

    @Test func articlesFollowTheSoundAndLeaveTheUnsureAlone() throws {
        let definition = try SkillDefinition(document: SkillDocument(
            id: "art", name: "Art", category: "grammar",
            rules: [SkillRule(id: "a", type: .article, find: "[\\p{L}\\p{N}][\\p{L}\\p{N}\\-]*", reason: "Sound.")]))
        func fixed(_ s: String) -> String { Diff.apply(definition.check.ruleFindings(in: s).map(\.edit), to: s) }
        #expect(fixed("A apple, an unit, a MRI and a 8-hour day.") == "An apple, a unit, an MRI and an 8-hour day.")
        for s in ["An historic day, a historic day.", "A FAQ, an FAQ.", "A Āśrama, an Āśrama.", "A herb."] { #expect(fixed(s) == s) }
    }

    @Test func aMergedRuleNamesTheRulesItTookOver() throws {
        let renamed = BundledSkills.load().skills.reduce(into: [String: String]()) { $0.merge($1.formerRuleIDs) { a, _ in a } }
        #expect(renamed["grammar-essentials/we-was"] == "grammar-essentials/plural-subject")
        #expect(renamed["grammar-essentials/alot"] == "common-spelling/alot")
        let ids = BundledSkills.load().skills.reduce(into: Set<String>()) { $0.formUnion($1.ruleIDs) }
        for (old, new) in renamed { #expect(ids.contains(new) && !ids.contains(old), "\(old) → \(new)") }
    }

    @Test func termUsesExactCanonicalCasing() throws {
        let definition = try SkillDefinition(document: SkillDocument(
            id: "term-test", name: "Term test", category: "style",
            rules: [SkillRule(id: "github", type: .term, find: "github", replace: "GitHub",
                              reason: "Canonical spelling.")]))
        let findings = definition.check.ruleFindings(in: "github, Github and GITHUB; githubx.")
        #expect(findings.map(\.edit.original) == ["github", "Github", "GITHUB"])
        #expect(findings.map(\.edit.replacement) == ["GitHub", "GitHub", "GitHub"])
    }

    @Test func regexSupportsCaptureGroupsAndFlags() throws {
        let definition = try SkillDefinition(document: SkillDocument(
            id: "regex-test", name: "Regex test", category: "style",
            rules: [
                SkillRule(id: "spaces", type: .regex, find: "(?<=\\p{L}) {2,}(?=\\p{L})",
                          replace: " ", reason: "One space.", caseSensitive: true),
                SkillRule(id: "join", type: .regex, find: "\\b([a-z]+)-(\\d+)\\b",
                          replace: "$1 $2", reason: "Separate the code."),
            ]))
        let findings = definition.check.ruleFindings(in: "two  words and item-42.")
        #expect(findings.map(\.edit.replacement) == [" ", "item 42"])
    }

    @Test func ruleMetadataSurvives() throws {
        let definition = try SkillDefinition(document: SkillDocument(
            id: "metadata-test", name: "Metadata test", category: "grammar", severity: .suggestion,
            priority: 40,
            rules: [SkillRule(id: "manual", type: .phrase, find: "less", replace: "fewer",
                              reason: "Countable nouns take fewer.", canAutoApply: false, severity: .error)]))
        let finding = try #require(definition.check.ruleFindings(in: "less items").first)
        #expect(finding.severity == .error)
        #expect(!finding.canAutoApply)
        #expect(definition.check.descriptor.priority == 40)
        #expect(finding.ruleID == "metadata-test/manual")
    }

    @Test func contextGuardsAndAlternativesAreRetained() throws {
        let definition = try SkillDefinition(document: SkillDocument(
            id: "context-test", name: "Context test", category: "grammar",
            rules: [
                SkillRule(id: "its-ready", type: .regex, find: "\\bits\\b", replace: "it's",
                          reason: "Use “it's” for “it is”.", before: "\\b(?:think|hope|believe)\\s*$",
                          alternatives: ["it is", "it's"]),
            ]))
        let findings = definition.check.ruleFindings(in: "I hope its ready. Its ready.")
        #expect(findings.count == 1)
        #expect(findings.first?.edit.replacement == "it's")
        #expect(findings.first?.alternatives == ["it is"])
    }

    @Test func invalidRegexIsReportedWithItsRule() throws {
        let document = SkillDocument(
            id: "bad-regex", name: "Bad regex", category: "style",
            rules: [SkillRule(id: "broken", type: .regex, find: "(", replace: "x", reason: "Broken.")])
        #expect(throws: SkillValidationError.self) { try SkillDefinition(document: document) }
    }

    @Test func duplicateRuleIDsAndDuplicateSkillIDsAreRejected() throws {
        let duplicateRules = SkillDocument(
            id: "duplicate-rules", name: "Duplicate rules", category: "style",
            rules: [
                SkillRule(id: "same", type: .phrase, find: "a", replace: "b", reason: "A."),
                SkillRule(id: "same", type: .phrase, find: "c", replace: "d", reason: "C."),
            ])
        #expect(throws: SkillValidationError.self) { try SkillDefinition(document: duplicateRules) }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("grammar-skill-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let json = """
        {"schemaVersion":1,"id":"same-id","name":"One","category":"style","rules":[
          {"id":"r","type":"phrase","find":"a","replace":"b","reason":"A."}
        ]}
        """
        try Data(json.utf8).write(to: folder.appendingPathComponent("one.json"))
        try Data(json.utf8).write(to: folder.appendingPathComponent("two.json"))
        let catalog = SkillCatalog.load(from: folder)
        #expect(catalog.skills.count == 1)
        #expect(catalog.problems.count == 1)
        #expect(catalog.problems[0].message.contains("already used"))
    }

    @Test func editingRulesChangesTheCacheKey() throws {
        let first = try SkillDefinition(document: SkillDocument(
            id: "changed", name: "Changed", category: "style",
            rules: [SkillRule(id: "one", type: .phrase, find: "a", replace: "b", reason: "First.")]))
        let second = try SkillDefinition(document: SkillDocument(
            id: "changed", name: "Changed", category: "style",
            rules: [SkillRule(id: "one", type: .phrase, find: "a", replace: "c", reason: "Second.")]))
        #expect(first.check.cacheKey != second.check.cacheKey)
    }
}
