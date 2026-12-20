import Foundation
import GrammarChecks
import GrammarCore

// eval/checks: scores the writing checks of GrammarChecks on small datasets (`eval/checks/<id>/cases.jsonl`).
//   grammar-eval-checks <eval/checks dir>          rules on every rule dataset; LLM checks on recorded replies
//   GRAMMAR_DEEPSEEK_KEY=… grammar-eval-checks <dir> --live   also asks DeepSeek and records `replies.jsonl`
// Prints one JSON line per check. Run through `eval/checks_report.py`.

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: grammar-eval-checks <eval/checks dir> [--live]\n".utf8))
    exit(2)
}
let root = URL(fileURLWithPath: args[1])
let live = args.contains("--live")

func lines(_ url: URL) -> [[String: Any]] {
    guard let s = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return s.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
}

func emit(_ dict: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

func fHalf(_ precision: Double, _ recall: Double) -> Double {
    guard precision + recall > 0 else { return 0 }
    return 1.25 * precision * recall / (0.25 * precision + recall)
}

// MARK: Rules: exact (original, replacement) pairs

func scoreRules(_ id: String, _ run: ([String: Any]) async throws -> [Finding]) async throws {
    var tp = 0, fp = 0, fn = 0
    var misses: [String] = []
    for c in lines(root.appendingPathComponent("\(id)/cases.jsonl")) {
        let expect = Set((c["expect"] as? [[String]] ?? []).map { $0.joined(separator: "→") })
        let got = Set(try await run(c).map { "\($0.edit.original)→\($0.edit.replacement)" })
        tp += got.intersection(expect).count
        fp += got.subtracting(expect).count
        fn += expect.subtracting(got).count
        for g in got.symmetricDifference(expect) { misses.append("\(c["id"] ?? ""): \(got.contains(g) ? "extra" : "missed") \(g)") }
    }
    let precision = tp + fp == 0 ? 1 : Double(tp) / Double(tp + fp)
    let recall = tp + fn == 0 ? 1 : Double(tp) / Double(tp + fn)
    emit(["check": id, "kind": "rules", "tp": tp, "fp": fp, "fn": fn,
          "precision": precision, "recall": recall, "f05": fHalf(precision, recall), "misses": misses])
}

let bundledSkills = BundledSkills.load()
func bundledSkill(_ id: String) -> SkillCheck {
    bundledSkills.skills.first { $0.document.id == id }!.check
}

let inclusiveSkill = bundledSkill("inclusive-language")
let plainLanguageSkill = bundledSkill("plain-language")
try await scoreRules("inclusive") { c in
    try await inclusiveSkill.run(CheckInput(text: c["text"] as! String)).findings
}
try await scoreRules("readability") { c in
    try await plainLanguageSkill.run(CheckInput(text: c["text"] as! String)).findings
}
try await scoreRules("citations") { c in
    var ctx = CheckContext()
    ctx.citationStyle = (c["style"] as? String).flatMap(CitationStyle.init(rawValue:))
    return try await CitationStyleCheck().run(CheckInput(text: c["text"] as! String, context: ctx)).findings
}
try await scoreRules("style-guide") { c in
    StyleGuideCheck.findings(in: c["text"] as! String, guide: StyleGuide.parse(c["guide"] as! String))
}

// MARK: LLM span checks: detection on recorded replies

/// Records each reply it passes on.
final class Recorder: JSONCompleting, @unchecked Sendable {
    let inner: any JSONCompleting
    var last = ""
    init(_ inner: any JSONCompleting) { self.inner = inner }
    func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> LLMClient.Reply {
        let r = try await inner.complete(user: user, system: system, json: json, maxTokens: maxTokens, outputLimit: outputLimit)
        last = r.text
        return r
    }
}

let key = ProcessInfo.processInfo.environment["GRAMMAR_DEEPSEEK_KEY"]
for id in ["tone", "fluency", "clarity", "academic", "translate"] {
    let dir = root.appendingPathComponent(id)
    let cases = lines(dir.appendingPathComponent("cases.jsonl"))
    let repliesURL = dir.appendingPathComponent("replies.jsonl")
    var replies: [String: String] = [:]
    for r in lines(repliesURL) { if let i = r["id"] as? String, let t = r["reply"] as? String { replies[i] = t } }
    if live, let key {
        var out = ""
        for c in cases {
            let cid = c["id"] as! String
            let target = (c["target"] as? String).flatMap(Tone.init(rawValue:)) ?? .formal
            guard let span = SpanChecks.make(CheckID(rawValue: id), target: target) else { continue }
            let rec = Recorder(ChatCompletionsClient(model: CloudCatalog.recommended(for: .deepSeek), apiKey: key, timeout: 90))
            let composer = ReviewComposer(checks: [span], client: rec)
            _ = try? await composer.runParagraph(c["text"] as! String, context: CheckContext())
            replies[cid] = rec.last
            let line = try JSONSerialization.data(withJSONObject: ["id": cid, "reply": rec.last], options: [.sortedKeys])
            out += String(decoding: line, as: UTF8.self) + "\n"
        }
        try out.write(to: repliesURL, atomically: true, encoding: .utf8)
    }
    var detected = 0, flagged = 0, clean = 0, falseAlarms = 0, unparsed = 0, missing = 0
    var tp = 0, fp = 0, fn = 0
    for c in cases {
        let cid = c["id"] as! String
        let text = c["text"] as! String
        let expect = c["expect_any"] as? [String] ?? []
        guard let reply = replies[cid] else { missing += 1; continue }
        let target = (c["target"] as? String).flatMap(Tone.init(rawValue:)) ?? .formal
        guard let span = SpanChecks.make(CheckID(rawValue: id), target: target) else { continue }
        guard let items = SpanReply.parse(reply) else { unparsed += 1; continue }
        let found = ReviewComposer(checks: [span], client: NoClient())
            .locate(items, in: text, protected: ProtectedTokens.ranges(in: text))
        let ns = text as NSString
        let wanted = expect.compactMap { q -> NSRange? in let r = ns.range(of: q); return r.location == NSNotFound ? nil : r }
        let hits = found.filter { f in wanted.contains { NSIntersectionRange($0, f.edit.range).length > 0 } }
        tp += hits.count
        fp += found.count - hits.count
        fn += wanted.filter { w in !found.contains { NSIntersectionRange(w, $0.edit.range).length > 0 } }.count
        if expect.isEmpty {
            clean += 1
            if !found.isEmpty { falseAlarms += 1 }
        } else {
            flagged += 1
            if found.contains(where: { f in wanted.contains { NSIntersectionRange($0, f.edit.range).length > 0 } }) { detected += 1 }
        }
    }
    let precision = tp + fp == 0 ? (fn == 0 ? 1 : 0) : Double(tp) / Double(tp + fp)
    let recall = tp + fn == 0 ? 1 : Double(tp) / Double(tp + fn)
    emit(["check": id, "kind": "llm", "cases": cases.count, "recorded": cases.count - missing, "unparsed": unparsed,
          "detected": detected, "flagged": flagged, "clean": clean, "false_alarms": falseAlarms,
          "tp": tp, "fp": fp, "fn": fn, "precision": precision, "recall": recall, "f05": fHalf(precision, recall)])
}

// MARK: Advanced review: recorded replies from the real AdvancedChecker prompt.

do {
    let dir = root.appendingPathComponent("advanced")
    let cases = lines(dir.appendingPathComponent("cases.jsonl"))
    let repliesURL = dir.appendingPathComponent("replies.jsonl")
    var replies: [String: String] = [:]
    for r in lines(repliesURL) { if let i = r["id"] as? String, let t = r["reply"] as? String { replies[i] = t } }
    if live, let key {
        var out = ""
        for c in cases {
            let cid = c["id"] as! String
            let variant = EnglishVariant(rawValue: c["variant"] as? String ?? "") ?? .us
            let context = AdvancedPromptContext(variant: variant)
            let rec = Recorder(ChatCompletionsClient(model: CloudCatalog.recommended(for: .deepSeek), apiKey: key, timeout: 90))
            _ = try? await rec.complete(user: context.promptBlock + Prompt.user(c["text"] as! String),
                                        system: AdvancedCheck.system, json: true, maxTokens: 3000, outputLimit: 20000)
            replies[cid] = rec.last
            let line = try JSONSerialization.data(withJSONObject: ["id": cid, "reply": rec.last], options: [.sortedKeys])
            out += String(decoding: line, as: UTF8.self) + "\n"
        }
        try out.write(to: repliesURL, atomically: true, encoding: .utf8)
    }
    var detected = 0, flagged = 0, clean = 0, falseAlarms = 0, unparsed = 0, missing = 0
    var tp = 0, fp = 0, fn = 0
    for c in cases {
        let cid = c["id"] as! String
        let text = c["text"] as! String
        let expect = c["expect_any"] as? [String] ?? []
        guard let reply = replies[cid] else { missing += 1; continue }
        guard let parsed = AdvancedReply.parse(reply) else { unparsed += 1; continue }
        let found = AdvancedCheck.locate(parsed, in: text, protected: ProtectedTokens.ranges(in: text))
        let ns = text as NSString
        let wanted = expect.compactMap { q -> NSRange? in let r = ns.range(of: q); return r.location == NSNotFound ? nil : r }
        let hits = found.filter { f in wanted.contains { NSIntersectionRange($0, f.edit.range).length > 0 } }
        tp += hits.count
        fp += found.count - hits.count
        fn += wanted.filter { w in !found.contains { NSIntersectionRange(w, $0.edit.range).length > 0 } }.count
        if expect.isEmpty {
            clean += 1
            if !found.isEmpty { falseAlarms += 1 }
        } else {
            flagged += 1
            if !hits.isEmpty { detected += 1 }
        }
    }
    let precision = tp + fp == 0 ? (fn == 0 ? 1 : 0) : Double(tp) / Double(tp + fp)
    let recall = tp + fn == 0 ? 1 : Double(tp) / Double(tp + fn)
    emit(["check": "advanced", "kind": "llm", "cases": cases.count, "recorded": cases.count - missing,
          "unparsed": unparsed, "detected": detected, "flagged": flagged, "clean": clean,
          "false_alarms": falseAlarms, "tp": tp, "fp": fp, "fn": fn, "precision": precision,
          "recall": recall, "f05": fHalf(precision, recall)])
}

// MARK: AI rate: local signals offline; with --live DeepSeek writes the "deepseek" texts (`generated.jsonl`) and
// judges every text (`judged.jsonl`). One line per text with its scores; eval/checks_report.py computes AUROC and the
// false-positive rate at the default threshold.

do {
    let dir = root.appendingPathComponent("ai_rate")
    let cases = lines(dir.appendingPathComponent("cases.jsonl"))
    let genURL = dir.appendingPathComponent("generated.jsonl"), judgedURL = dir.appendingPathComponent("judged.jsonl")
    var generated: [String: String] = [:], judged: [String: [String: Any]] = [:]
    for r in lines(genURL) { if let i = r["id"] as? String, let t = r["text"] as? String { generated[i] = t } }
    for r in lines(judgedURL) { if let i = r["id"] as? String { judged[i] = r } }
    let client = live ? key.map { ChatCompletionsClient(model: CloudCatalog.recommended(for: .deepSeek), apiKey: $0, timeout: 90) } : nil
    if let client {
        for c in cases {
            guard let cid = c["id"] as? String, let prompt = c["prompt"] as? String else { continue }
            let r = try? await client.complete(user: prompt, system: "You are a helpful assistant.", json: false,
                                               maxTokens: 400, outputLimit: 4000)
            if let t = r?.text.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { generated[cid] = t }
        }
        try generated.sorted { $0.key < $1.key }.map { k, v in
            String(decoding: try JSONSerialization.data(withJSONObject: ["id": k, "text": v], options: [.sortedKeys]), as: UTF8.self)
        }.joined(separator: "\n").write(to: genURL, atomically: true, encoding: .utf8)
    }
    var rows: [[String: Any]] = []
    for c in cases {
        let cid = c["id"] as! String
        guard let text = (c["text"] as? String) ?? generated[cid] else { continue }
        let local = AIStyleSignals.analyse(text)
        var row: [String: Any] = ["id": cid, "label": c["label"] as! String, "group": c["group"] as? String ?? "",
                                  "local": local.score]
        if let client {
            let out = try? await AIJudgeCheck(client: client).run(CheckInput(text: text))
            if let s = out?.insights.first?.scores {
                judged[cid] = ["id": cid, "blend": s[0].value, "judge": s[2].value]
            }
        }
        if let j = judged[cid] { row["blend"] = j["blend"]; row["judge"] = j["judge"] }
        rows.append(row)
    }
    if client != nil {
        try judged.sorted { $0.key < $1.key }.map { _, v in
            String(decoding: try JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]), as: UTF8.self)
        }.joined(separator: "\n").write(to: judgedURL, atomically: true, encoding: .utf8)
    }
    emit(["check": "ai_rate", "kind": "detector", "rows": rows, "cases": cases.count])
}

struct NoClient: JSONCompleting {
    func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> LLMClient.Reply {
        LLMClient.Reply(text: "{}", truncated: false)
    }
}
