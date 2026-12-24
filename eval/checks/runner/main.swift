import Foundation
import GrammarChecks
import GrammarCore

// eval/checks: scores the writing checks of GrammarChecks on small datasets (`eval/checks/<id>/cases.jsonl`).
//   grammar-eval-checks <eval/checks dir>          rules on every rule dataset; LLM checks on recorded replies
//   GRAMMAR_DEEPSEEK_KEY=… grammar-eval-checks <dir> --live   also asks DeepSeek and records `replies.jsonl`
// Prints one JSON line per check. Run through `eval/checks_report.py`.

func emit(_ dict: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: grammar-eval-checks <eval/checks dir> [--live]\n".utf8))
    exit(2)
}
// `--scan <file> …`: every bundled skill over texts taken as correct, one paragraph per line. Prints one JSON line per
// finding (a false positive, or a wording suggestion) and the word count, for `eval/skills_report.py`.
if args[1] == "--scan" {
    let checks = BundledSkills.load().skills.map(\.check)
    for file in args.dropFirst(2) {
        let paragraphs = try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n").map(String.init)
        var found = [[[String: Any]]](repeating: [], count: paragraphs.count)
        found.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: paragraphs.count) { i in
                let ns = paragraphs[i] as NSString
                let protected = ProtectedTokens.ranges(in: paragraphs[i])
                slots[i] = checks.flatMap { $0.ruleFindings(in: paragraphs[i]) }
                    .filter { !ProtectedTokens.touches($0.edit.range, protected) }.map { f in
                        let from = max(0, f.edit.range.location - 50), to = min(ns.length, NSMaxRange(f.edit.range) + 50)
                        return ["file": file, "rule": f.ruleID ?? "", "severity": f.severity.rawValue, "auto": f.canAutoApply,
                                "original": f.edit.original, "replacement": f.edit.replacement,
                                "context": ns.substring(with: NSRange(location: from, length: to - from))]
                    }
            }
        }
        found.joined().forEach(emit)
        emit(["file": file, "words": paragraphs.reduce(0) { $0 + TextUnits.words(in: $1).count }])
    }
    exit(0)
}
// `--time <file> …`: milliseconds all bundled skills need for each text (median of 15 runs, rules already compiled);
// with `--rules` also the slowest rules.
if args[1] == "--time" {
    let checks = BundledSkills.load().skills.map(\.check)
    for file in args.dropFirst(2) where file != "--rules" {
        let text = try String(contentsOfFile: file, encoding: .utf8)
        let ms = (0..<16).map { _ -> Double in
            let start = DispatchTime.now().uptimeNanoseconds
            _ = checks.flatMap { $0.ruleFindings(in: text) }
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }.dropFirst().sorted()
        emit(["file": file, "words": TextUnits.words(in: text).count, "ms": ms[ms.count / 2]])
        guard args.contains("--rules") else { continue }
        // The slowest rules, each timed alone (median of 5).
        var slow: [(id: String, ms: Double)] = []
        for skill in BundledSkills.load().skills {
            for rule in skill.document.rules {
                var one = skill.document
                one.rules = [rule]
                let check = try SkillDefinition(document: one).check
                let t = (0..<6).map { _ -> Double in
                    let start = DispatchTime.now().uptimeNanoseconds
                    _ = check.ruleFindings(in: text)
                    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                }.dropFirst().sorted()[2]
                slow.append((one.id + "/" + rule.id, t))
            }
        }
        for r in slow.sorted(by: { $0.ms > $1.ms }).prefix(60) { emit(["rule": r.id, "ms": r.ms]) }
    }
    exit(0)
}
func lines(_ url: URL) -> [[String: Any]] {
    guard let s = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return s.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
}
// `--ai-features <file.jsonl>`: the local AI-style measurements of each row's `text`, for `eval/ai_style_fit.py`.
if args[1] == "--ai-features", args.count > 2 {
    let rows = try String(contentsOfFile: args[2], encoding: .utf8).split(separator: "\n")
        .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    var out = [[String: Any]?](repeating: nil, count: rows.count)
    out.withUnsafeMutableBufferPointer { buffer in
        nonisolated(unsafe) let slots = buffer
        nonisolated(unsafe) let input = rows
        DispatchQueue.concurrentPerform(iterations: input.count) { i in
            let r = AIStyleSignals.analyse(input[i]["text"] as? String ?? "")
            var row: [String: Any] = ["id": input[i]["id"] ?? "", "words": r.words, "local": r.score, "patterns": AIStyleSignals.patternScore(r)]
            if let m = r.measured { row["features"] = m.values; row["tokens"] = m.tokens; row["measured"] = m.words }
            slots[i] = row
        }
    }
    emit(["names": AIStyleFeatures.names])
    for case let row? in out { emit(row) }
    exit(0)
}
// `--ai-judge-requests <texts.jsonl>`: the app's own judge prompt for each row's `text`, to compare it with the local score.
if args[1] == "--ai-judge-requests", args.count > 2 {
    struct Silent: JSONCompleting {
        func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
            throw CancellationError()
        }
    }
    let judge = AIJudgeCheck(client: Silent())
    for row in lines(URL(fileURLWithPath: args[2])) {
        let text = row["text"] as? String ?? ""
        emit(["id": row["id"] ?? "", "system": judge.system, "user": judge.user(CheckInput(text: text)),
              "local": AIStyleSignals.analyse(text).score])
    }
    exit(0)
}
// `--send <requests.jsonl> <replies.jsonl> <counter file> <cap>`: sends each {id, system, user} to DeepSeek once, resumes,
// and never sends more than <cap> requests over all runs with that counter file. The key comes from GRAMMAR_DEEPSEEK_KEY
// or, asking the user, from the Keychain; it is never written.
if args[1] == "--send", args.count > 5, let cap = Int(args[5]) {
    let replies = URL(fileURLWithPath: args[3]), counter = URL(fileURLWithPath: args[4])
    var used = (try? String(contentsOf: counter, encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
    func savedKey() -> String? {
        var out: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecReturnData as String: true,
                                    kSecAttrService as String: "com.arthuryin.grammar.api-key",
                                    kSecAttrAccount as String: CloudProvider.deepSeek.rawValue]
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    guard let key = ProcessInfo.processInfo.environment["GRAMMAR_DEEPSEEK_KEY"] ?? savedKey(), !key.isEmpty else {
        print("no key")
        exit(2)
    }
    let client = ChatCompletionsClient(model: CloudCatalog.recommended(for: .deepSeek), apiKey: key, timeout: 90, maxRetries: 0)
    let done = Set(lines(replies).compactMap { $0["id"] as? String })
    var open = lines(URL(fileURLWithPath: args[2])).filter { !done.contains($0["id"] as? String ?? "") }
    if !FileManager.default.fileExists(atPath: replies.path) { try Data().write(to: replies) }
    let file = try FileHandle(forWritingTo: replies)
    try file.seekToEnd()
    var stop = false
    while !open.isEmpty, used < cap, !stop {
        let batch = Array(open.prefix(min(6, cap - used)))
        open.removeFirst(batch.count)
        used += batch.count
        try String(used).write(to: counter, atomically: true, encoding: .utf8)   // counted before they are sent
        await withTaskGroup(of: (String, String?, String, Bool).self) { group in
            for r in batch {
                let id = r["id"] as? String ?? "", system = r["system"] as? String ?? "", user = r["user"] as? String ?? ""
                group.addTask {
                    do {
                        let reply = try await client.complete(user: user, system: system, json: true, maxTokens: 3000, outputLimit: 20_000)
                        return (id, reply.text, "", false)
                    } catch {
                        return (id, nil, error.localizedDescription, (error as? ModelFailure)?.fatal ?? false)
                    }
                }
            }
            for await (id, text, error, fatal) in group {
                if let text, let data = try? JSONSerialization.data(withJSONObject: ["id": id, "reply": text]) {
                    file.write(data + Data("\n".utf8))
                } else {
                    print("failed", id, error)
                    if fatal { stop = true }
                }
            }
        }
    }
    print("used \(used) of \(cap); left \(open.count)")
    exit(stop ? 1 : 0)
}
let root = URL(fileURLWithPath: args[1])
let live = args.contains("--live")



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

// MARK: Skills: every bundled rule on its own cases: `yes` sentences it must turn into the given text, `no` sentences
// it must leave alone. `heldout.jsonl` and `independent.jsonl` hold whole sentences for all packs together.

do {
    let dir = root.appendingPathComponent("skills")
    var tp = 0, fp = 0, fn = 0
    var misses: [String] = [], covered = Set<String>()
    for c in lines(dir.appendingPathComponent("cases.jsonl")) {
        let id = c["rule"] as! String
        covered.insert(id)
        let skill = bundledSkill(String(id.prefix { $0 != "/" }))
        let ids = skill.findingIDs(ofRule: id)
        func edits(_ s: String) -> [Edit] { skill.ruleFindings(in: s).filter { ids.contains($0.ruleID ?? "") }.map(\.edit) }
        for pair in c["yes"] as? [[String]] ?? [] {
            let got = edits(pair[0]), out = Diff.apply(got, to: pair[0])
            if out == pair[1] { tp += 1 } else {
                if got.isEmpty { fn += 1 } else { fp += 1; fn += 1 }
                misses.append("\(id): “\(pair[0])” → “\(out)”")
            }
        }
        for s in c["no"] as? [String] ?? [] where !edits(s).isEmpty {
            fp += 1
            misses.append("\(id): changed the correct “\(s)” → “\(Diff.apply(edits(s), to: s))”")
        }
    }
    for skill in bundledSkills.skills {
        for rule in skill.document.rules where !covered.contains(skill.document.id + "/" + rule.id) {
            fn += 1
            misses.append("\(skill.document.id)/\(rule.id): no cases")
        }
    }
    let precision = tp + fp == 0 ? 1 : Double(tp) / Double(tp + fp), recall = tp + fn == 0 ? 1 : Double(tp) / Double(tp + fn)
    emit(["check": "skills", "kind": "rules", "tp": tp, "fp": fp, "fn": fn,
          "precision": precision, "recall": recall, "f05": fHalf(precision, recall), "misses": misses])

    // Whole sentences, error-severity findings of all packs together: `want` is the corrected sentence, a line without
    // it is correct and must stay as it is. Reported only: never edited so that a rule passes.
    let all = bundledSkills.skills.map(\.check)
    for (check, file) in [("skills-held", "heldout"), ("skills-independent", "independent")] {
        var h = (tp: 0, fp: 0, fn: 0), notes: [String] = []
        for c in lines(dir.appendingPathComponent(file + ".jsonl")) {
            let s = c["text"] as! String
            let found = all.flatMap { $0.ruleFindings(in: s) }.filter { $0.severity == .error || c["any"] != nil }
            if let want = c["want"] as? String {
                let out = Diff.apply(CheckRunner.merge([(0, found)]).map(\.edit), to: s)
                if out == want { h.tp += 1 } else { h.fn += 1; if !found.isEmpty { h.fp += 1 }; notes.append("“\(s)” → “\(out)”") }
            } else if !found.isEmpty {
                h.fp += 1
                notes.append("changed the correct “\(s)”: \(found.map { $0.ruleID ?? "" }.joined(separator: ", "))")
            }
        }
        guard h.tp + h.fp + h.fn > 0 else { continue }
        let p = h.tp + h.fp == 0 ? 1 : Double(h.tp) / Double(h.tp + h.fp), r = Double(h.tp) / Double(max(1, h.tp + h.fn))
        emit(["check": check, "kind": "heldout", "tp": h.tp, "fp": h.fp, "fn": h.fn, "precision": p, "recall": r,
              "f05": fHalf(p, r), "misses": notes])
    }
}

// MARK: LLM span checks: detection on recorded replies

/// Records each reply it passes on.
final class Recorder: JSONCompleting, @unchecked Sendable {
    let inner: any JSONCompleting
    var last = ""
    init(_ inner: any JSONCompleting) { self.inner = inner }
    func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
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
        guard let items = SuggestedFix.parse(reply) else { unparsed += 1; continue }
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
    func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
        ModelReply(text: "{}", truncated: false)
    }
}
