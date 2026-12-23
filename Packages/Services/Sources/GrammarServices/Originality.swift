import Foundation
import GrammarChecks
import GrammarCore

/// Similarity with the academic literature, without a plagiarism service: DeepSeek picks the most distinctive
/// sentences and a search query for each (`DistinctiveSentences`), the free scholarly indexes return candidate papers
/// with their abstracts (`ScholarlySource`), and the overlap of word 4-grams (`Shingles`) decides what matches. It
/// covers titles and abstracts in OpenAlex and Crossref only, not full texts and not the web; the panel says so.
public struct LiteratureSimilarityCheck: Check {
    public let picker: DistinctiveSentences
    public let sources: [any ScholarlySource]
    public let provider: String

    /// Containment from which a sentence counts as matching a source.
    public static let threshold = 0.3

    public init(client: any JSONCompleting, sources: [any ScholarlySource], provider: String = "deepseek") {
        picker = DistinctiveSentences(client: client)
        self.sources = sources
        self.provider = provider
    }

    public var descriptor: CheckDescriptor {
        CheckDescriptor(id: .similarity, output: .insight, scope: .document, trigger: .onDemand, engine: .cloudLLM,
                        privacy: .sendsTo(provider: provider))
    }

    public struct Match: Equatable, Sendable {
        public var sentence: NSRange
        public var record: CitationRecord
        public var overlap: Double
    }

    public func run(_ input: CheckInput) async throws -> CheckOutput {
        let picks = try await picker.picks(input.text)
        var matches: [Match] = []
        var errors = 0
        for pick in picks {
            try Task.checkCancellation()
            var candidates: [CitationRecord] = []
            for source in sources {
                do {
                    candidates += try await source.search(pick.query, limit: 5)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as URLError where error.code == .cancelled {
                    throw CancellationError()
                } catch {
                    errors += 1
                }
            }
            if let best = Self.bestMatch(pick.sentence, in: candidates) {
                matches.append(Match(sentence: pick.range, record: best.record, overlap: best.overlap))
            }
        }
        if !picks.isEmpty, !sources.isEmpty, errors == picks.count * sources.count {
            throw ServiceError(message: "The literature indexes didn't answer. Try again later.")
        }
        return CheckOutput(insights: [Self.insight(matches, picked: picks.count)], sent: 1 + picks.count * sources.count)
    }

    /// The candidate whose title and abstract hold most of the sentence's 4-grams, at the threshold or above.
    public static func bestMatch(_ sentence: String, in candidates: [CitationRecord]) -> (record: CitationRecord, overlap: Double)? {
        candidates.map { c in (c, Shingles.containment(of: sentence, in: c.title + " " + (c.abstract ?? ""))) }
            .filter { $0.1 >= threshold }
            .max { $0.1 < $1.1 }
            .map { (record: $0.0, overlap: $0.1) }
    }

    static func insight(_ matches: [Match], picked: Int) -> Insight {
        let share = picked == 0 ? 0 : Double(matches.count) / Double(picked) * 100
        let link: (CitationRecord) -> String = { r in r.doi.map { "https://doi.org/\($0)" } ?? r.url ?? r.title }
        return Insight(
            check: .similarity,
            scores: [.init(id: "similarity", name: String(localized: "Similarity"), value: share.rounded(),
                           detail: String(localized: "\(matches.count) of \(picked) distinctive sentences match a paper's title or abstract"),
                           lowerIsBetter: true)],
            highlights: matches.map { .init(range: $0.sentence, kind: "match",
                                            note: String(format: "%.0f%% · %@ · %@", $0.overlap * 100, $0.record.title, link($0.record))) },
            items: [String(localized: "Academic literature only (titles and abstracts in OpenAlex and Crossref), not the whole web.")])
    }
}
