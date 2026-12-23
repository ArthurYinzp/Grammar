import Foundation
import GrammarCore

/// A local, English-only email report. It activates only when the text looks like an email: an explicit Subject
/// line, or a greeting and a sign-off. It checks structure, subject line, length, clarity, requests and tone without
/// sending anything away. This is an estimate for coaching, not a gate for whether a message may be sent.
public struct EmailCheck: Check {
    public init() {}

    public var descriptor: CheckDescriptor {
        CheckDescriptor(id: .email, output: .insight, scope: .document, trigger: .asYouType, engine: .rules,
                        privacy: .staysOnMac, priority: 4)
    }

    public struct Report: Equatable, Sendable {
        public var isEmail = false
        public var overall = 100
        public var structure = 100
        public var clarity = 100
        public var action = 100
        public var tone = 100
        public var words = 0
        public var subjectWords = 0
        public var subjectCharacters = 0
        public var hasSubject = false
        public var hasGreeting = false
        public var hasClosing = false
        public var hasRequest = false
        public var hasDeadline = false
        public var items: [String] = []
        public var highlights: [Insight.Highlight] = []

        public var insight: Insight {
            Insight(
                check: .email,
                scores: [
                    .init(id: "email", name: String(localized: "Email"), value: Double(overall),
                          detail: String(localized: "A local structure and clarity estimate.")),
                    .init(id: "email-structure", name: String(localized: "Structure"), value: Double(structure),
                          detail: String(localized: "Greeting, subject and sign-off")),
                    .init(id: "email-clarity", name: String(localized: "Clarity"), value: Double(clarity),
                          detail: String(localized: "Sentence length and readability")),
                    .init(id: "email-action", name: String(localized: "Action"), value: Double(action),
                          detail: String(localized: "Whether the next step is clear")),
                    .init(id: "email-tone", name: String(localized: "Tone"), value: Double(tone),
                          detail: String(localized: "Urgency and potential friction")),
                ],
                labels: [.init(name: String(localized: "Email"), weight: 1)],
                highlights: highlights,
                items: items)
        }
    }

    public func run(_ input: CheckInput) async throws -> CheckOutput {
        guard input.insights else { return .empty }
        let report = Self.analyse(input.text)
        return report.isEmail ? CheckOutput(insights: [report.insight]) : .empty
    }

    static let subject = try! NSRegularExpression(pattern: #"(?im)^[ \t]*subject[ \t]*:[ \t]*(.*)$"#)
    static let greeting = try! NSRegularExpression(
        pattern: #"(?i)^[ \t]*(dear|hi|hello|hey|good[ \t]+(morning|afternoon|evening))\b"#)
    static let closing = try! NSRegularExpression(
        pattern: #"(?i)^[ \t]*(best|best regards|kind regards|warm regards|regards|sincerely|thanks|thank you|many thanks|cheers|yours)\b"#)
    static let request = try! NSRegularExpression(
        pattern: #"(?i)\b(please|could you|can you|would you|will you|let me know|confirm|review|approve|send|share|schedule|call|reply|respond|complete|sign|submit|provide|check)\b"#)
    static let deadline = try! NSRegularExpression(
        pattern: #"(?i)\b(by|before|until|no later than|deadline|due)\b|\b(today|tomorrow|tonight|monday|tuesday|wednesday|thursday|friday|saturday|sunday|next week|this week)\b|\b\d{1,2}(?::\d{2})?[ \t]?(?:am|pm|a\.m\.|p\.m\.)\b"#)
    static let urgent = try! NSRegularExpression(
        pattern: #"(?i)\b(as soon as possible|immediately|urgent|failure to|unacceptable|last warning|final notice|as per my last email)\b"#)

    public static func analyse(_ text: String) -> Report {
        var r = Report()
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        let readable = ReadabilityCheck.analyse(text)
        r.words = readable.words
        r.clarity = Int(min(100, readable.clarity.rounded()))

        let subjectMatch = subject.firstMatch(in: text, range: full)
        r.hasSubject = subjectMatch != nil
        if let m = subjectMatch {
            let value = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let valueRange = m.range(at: 1)
            r.subjectCharacters = value.count
            r.subjectWords = TextUnits.words(in: value).count
            let letters = value.filter(\.isLetter)
            if r.subjectCharacters > 60 || r.subjectWords > 10 {
                r.structure -= 15
                r.items.append(String(localized: "The subject is \(r.subjectCharacters) characters and \(r.subjectWords) words; shorter subjects are easier to scan."))
                r.highlights.append(.init(range: valueRange, kind: "email-subject", note: String(localized: "Aim for a short, specific subject.")))
            }
            if letters.count > 6, letters == letters.uppercased() {
                r.structure -= 10
                r.items.append(String(localized: "The subject is in all capitals, which can read as shouting."))
                r.highlights.append(.init(range: valueRange, kind: "email-subject", note: String(localized: "All-capital text can feel like shouting.")))
            }
            if value.isEmpty {
                r.structure -= 20
                r.items.append(String(localized: "The Subject line is empty."))
            }
        }

        let lines = nonemptyLines(in: ns)
        let firstLines = Array(lines.prefix(4))
        let lastLines = Array(lines.suffix(5))
        r.hasGreeting = firstLines.contains { greeting.firstMatch(in: $0.text, range: NSRange(location: 0, length: ($0.text as NSString).length)) != nil }
        r.hasClosing = lastLines.contains { closing.firstMatch(in: $0.text, range: NSRange(location: 0, length: ($0.text as NSString).length)) != nil }
        r.isEmail = (r.hasSubject && (r.hasGreeting || r.hasClosing)) || (r.hasGreeting && r.hasClosing)
        guard r.isEmail else { return r }

        if !r.hasGreeting {
            r.structure -= 20
            r.items.append(String(localized: "No greeting was found. A direct opening is fine for a short reply; otherwise add a greeting."))
        }
        if !r.hasClosing {
            r.structure -= 20
            r.items.append(String(localized: "No sign-off was found. Add a short closing if the relationship calls for one."))
        }

        let body = bodyRange(in: ns, subject: subjectMatch?.range, lines: lines)
        let bodyText = ns.substring(with: body)
        let bodyReadable = ReadabilityCheck.analyse(bodyText)
        if !bodyReadable.longSentences.isEmpty {
            r.items.append(String(localized: "\(bodyReadable.longSentences.count) long sentence(s) found; consider splitting the hardest ones."))
        }
        r.highlights += bodyReadable.longSentences.prefix(8).map {
            .init(range: NSRange(location: body.location + $0.location, length: $0.length),
                  kind: "email-long", note: String(localized: "Long sentence: consider splitting it."))
        }

        r.hasRequest = request.firstMatch(in: text, range: full) != nil
        r.hasDeadline = deadline.firstMatch(in: text, range: full) != nil
        if r.hasRequest && !r.hasDeadline {
            r.action = 85
            r.items.append(String(localized: "A request was found, but no deadline. Add a date or time if timing matters."))
        } else if !r.hasRequest {
            r.action = 75
            r.items.append(String(localized: "No explicit request was found. Ignore this if the email is only informational."))
        }

        if r.words > 250 {
            r.items.append(String(localized: "This email is \(r.words) words. Aim for the shortest version that keeps the necessary detail."))
            r.action -= 10
        } else if r.words > 180 {
            r.items.append(String(localized: "This email is \(r.words) words; consider whether every paragraph earns its place."))
        }

        let urgentMatches = urgent.matches(in: text, range: full)
        if !urgentMatches.isEmpty {
            r.tone = max(55, 100 - urgentMatches.count * 15)
            for m in urgentMatches.prefix(6) {
                r.highlights.append(.init(range: m.range, kind: "email-tone",
                                          note: String(localized: "This wording can sound urgent or confrontational.")))
            }
            r.items.append(String(localized: "Urgent or confrontational wording was found. Check whether the strength fits the relationship."))
        }

        r.structure = clamp(r.structure)
        r.action = clamp(r.action)
        r.tone = clamp(r.tone)
        r.clarity = clamp(r.clarity)
        r.overall = clamp(Int((Double(r.structure) * 0.25 + Double(r.clarity) * 0.30
                              + Double(r.action) * 0.25 + Double(r.tone) * 0.20).rounded()))
        r.items = Array(r.items.prefix(8))
        r.highlights = Array(r.highlights.prefix(24))
        return r
    }

    private static func clamp(_ n: Int) -> Int { min(100, max(0, n)) }

    private struct Line {
        var range: NSRange
        var text: String
    }

    private static func nonemptyLines(in ns: NSString) -> [Line] {
        var out: [Line] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            let s = ns.substring(with: range)
            if !s.trimmingCharacters(in: .whitespaces).isEmpty { out.append(Line(range: range, text: s)) }
        }
        return out
    }

    private static func bodyRange(in ns: NSString, subject: NSRange?, lines: [Line]) -> NSRange {
        let first = lines.first
        let last = lines.last
        var start = first?.range.location ?? 0
        var end = last.map { NSMaxRange($0.range) } ?? ns.length
        if let subject, let first, NSIntersectionRange(subject, first.range).length > 0, lines.count > 1 {
            start = lines[1].range.location
        }
        if let first, let last, lines.count == 1 { start = first.range.location; end = NSMaxRange(last.range) }
        return NSRange(location: min(start, ns.length), length: max(0, min(end, ns.length) - min(start, ns.length)))
    }
}
