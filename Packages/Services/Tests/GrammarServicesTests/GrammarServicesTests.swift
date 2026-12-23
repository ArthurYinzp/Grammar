import Foundation
import GrammarChecks
import GrammarCore
import Testing
@testable import GrammarServices

struct FakeTransport: HTTPTransport {
    let status: Int
    let body: String
    let check: @Sendable (URLRequest) -> Void
    init(status: Int = 200, _ body: String, check: @escaping @Sendable (URLRequest) -> Void = { _ in }) {
        self.status = status
        self.body = body
        self.check = check
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        check(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite struct ServicesTests {
    @Test func crossref() async throws {
        let body = #"{"message":{"items":[{"title":["Funding the NHS"],"author":[{"given":"Jane","family":"Smith"}],"issued":{"date-parts":[[2020,3]]},"container-title":["Health Policy"],"volume":"12","issue":"3","page":"45-67","DOI":"10.1/abc"}]}}"#
        let t = FakeTransport(body) { r in
            #expect(r.url!.absoluteString.hasPrefix("https://api.crossref.org/works?query.bibliographic=NHS%20tax"))
        }
        let records = try await CrossrefSource(transport: t).search("NHS tax", limit: 3)
        #expect(records.count == 1)
        #expect(records[0].year == 2020)
        #expect(CitationFormatter.inText(records[0], style: .cardiffHarvard) == "(Smith 2020)")
    }

    @Test func wordUsageAsksOpenAlexThenCrossref() async throws {
        let open = FakeTransport(#"{"meta":{"count":1234},"results":[]}"#) { r in
            #expect(r.url!.host == "api.openalex.org" && r.url!.query!.contains("mitigate"))
        }
        #expect(try await WordUsage(transport: open).count("mitigate").works == 1234)

        struct Budget: HTTPTransport {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let spent = request.url!.host == "api.openalex.org"
                let body = spent ? #"{"error":"daily_budget"}"# : #"{"message":{"total-results":77}}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: spent ? 429 : 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        #expect(try await WordUsage(transport: Budget()).count("mitigate") == .init(source: "Crossref", works: 77, scope: "titles"))
        await #expect(throws: ServiceError.self) { try await WordUsage(transport: Budget()).count("risk ratio") }
    }

    @Test func openAlex() {
        let oa = OpenAlexSource.parse(["results": [["display_name": "T", "publication_year": 2019, "doi": "https://doi.org/10.2/x",
                                                    "authorships": [["author": ["display_name": "Ann B. Lee"]]],
                                                    "biblio": ["volume": "3", "first_page": "1", "last_page": "9"]]]])
        #expect(oa[0].doi == "10.2/x")
        #expect(oa[0].authors[0] == .init(given: "Ann B.", family: "Lee"))
        #expect(oa[0].pages == "1-9")
    }

    @Test func finderDedupesAndKeepsGoing() async {
        struct S: ScholarlySource {
            let name: String
            let records: [CitationRecord]?
            func search(_ query: String, limit: Int) async throws -> [CitationRecord] {
                guard let records else { throw ServiceError(message: "down") }
                return records
            }
        }
        let a = CitationRecord(authors: [], year: 2020, title: "A", doi: "10.1/A")
        let b = CitationRecord(authors: [], year: 2021, title: "B")
        let f = CitationFinder(sources: [S(name: "one", records: [a]), S(name: "two", records: nil),
                                         S(name: "three", records: [CitationRecord(authors: [], year: 1, title: "A dup", doi: "10.1/a"), b])])
        let r = await f.find("q")
        #expect(r.records.map(\.title) == ["A", "B"])
        #expect(r.errors == ["two: down"])
    }

    @Test func deepSeekPlansCitationQueries() async {
        final class Client: JSONCompleting, @unchecked Sendable {
            private(set) var user = ""
            func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
                self.user = user
                #expect(json)
                #expect(system.contains("Do not invent"))
                return ModelReply(text: #"{"queries":["NHS waiting lists Wales","rural hospital waiting times","NHS waiting lists Wales"]}"#, truncated: false)
            }
        }
        struct Echo: ScholarlySource {
            var name: String { "echo" }
            func search(_ query: String, limit: Int) async throws -> [CitationRecord] {
                [CitationRecord(authors: [], year: nil, title: query)]
            }
        }
        let client = Client()
        let finder = CitationFinder(sources: [Echo()], planner: CitationQueryPlanner(client: client))
        let r = await finder.find("Waiting lists are longer in rural Wales.", limit: 5)
        #expect(client.user.contains("<claim>Waiting lists"))
        #expect(r.records.map(\.title) == ["NHS waiting lists Wales", "rural hospital waiting times"])
        #expect(r.errors.isEmpty)
    }

    @Test func abstracts() {
        #expect(OpenAlexSource.abstract(["fund": [2], "We": [0], "should": [1], "care.": [3]]) == "We should fund care.")
        #expect(CrossrefSource.stripTags("<jats:p>Taxes <jats:italic>fund</jats:italic> care.</jats:p>") == "Taxes fund care.")
    }

    @Test func literatureSimilarity() async throws {
        final class Client: JSONCompleting, @unchecked Sendable {
            func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
                ModelReply(text: #"{"picks":[{"quote":"Waiting lists grew fastest in rural Welsh hospitals after 2019.","query":"waiting lists rural Wales"},{"quote":"I liked it.","query":"liked"}]}"#, truncated: false)
            }
        }
        struct Source: ScholarlySource {
            var name: String { "fake" }
            func search(_ query: String, limit: Int) async throws -> [CitationRecord] {
                guard query.contains("Wales") else { return [] }
                return [CitationRecord(authors: [], year: 2021, title: "Rural care",
                                       doi: "10.9/x", abstract: "We find that waiting lists grew fastest in rural Welsh hospitals after 2019, unlike cities.")]
            }
        }
        let text = "Waiting lists grew fastest in rural Welsh hospitals after 2019. I liked it."
        let out = try await LiteratureSimilarityCheck(client: Client(), sources: [Source()]).run(CheckInput(text: text))
        let i = try #require(out.insights.first)
        #expect(i.scores[0].value == 50)
        #expect(i.highlights.count == 1)
        #expect(i.highlights[0].note.contains("https://doi.org/10.9/x"))
        #expect(i.items[0].contains("not the whole web"))
    }

    @Test func anUnreadableAnswerIsNotZeroSimilarity() async throws {
        final class Client: JSONCompleting, @unchecked Sendable {
            func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
                ModelReply(text: "sorry", truncated: false)
            }
        }
        let out = try await LiteratureSimilarityCheck(client: Client(), sources: []).run(CheckInput(text: "Waiting lists grew."))
        #expect(out.insights.isEmpty && out.failed == 1)
    }

    /// Answers by query; a query it doesn't know fails.
    private struct Index: ScholarlySource {
        let name: String
        let answers: [String: [CitationRecord]]
        func search(_ query: String, limit: Int) async throws -> [CitationRecord] {
            guard let a = answers[query] else { throw ServiceError(message: "down") }
            return a
        }
    }

    private struct Planner: JSONCompleting {
        let reply: String
        func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
            ModelReply(text: reply, truncated: false)
        }
    }

    @Test func everySourceAndQueryGetsItsShare() async {
        func records(_ p: String) -> [CitationRecord] {
            (1...10).map { CitationRecord(authors: [], year: 2020, title: "\(p)\($0)", doi: "10.1/\(p)\($0)") }
        }
        let shared = CitationRecord(authors: [], year: 2020, title: "a1", doi: "10.1/A1")
        let finder = CitationFinder(sources: [Index(name: "one", answers: ["first": records("a"), "second": records("b")]),
                                              Index(name: "two", answers: ["first": [shared] + records("c")])],
                                    planner: CitationQueryPlanner(client: Planner(reply: #"{"queries":["first","second"]}"#)))
        let r = await finder.find("Waiting lists are longer in Wales.", limit: 5)
        #expect(r.records.count == 10)
        for p in ["a", "b", "c"] { #expect(r.records.filter { $0.title.hasPrefix(p) }.count >= 3, "\(p)") }
        #expect(Set(r.records.map { $0.title }).count == 10, "no duplicates")
        #expect(r.errors == ["two: down"], "its other query still counts")
    }

    @Test func similarityWithoutAComparisonHasNoScore() async throws {
        let picks = Planner(reply: #"{"picks":[{"quote":"Waiting lists grew fastest in rural Welsh hospitals after 2019.","query":"one"},{"quote":"Nurses left the smallest wards long before anyone else noticed it.","query":"two"}]}"#)
        let text = "Waiting lists grew fastest in rural Welsh hospitals after 2019. Nurses left the smallest wards long before anyone else noticed it."
        func insight(_ s: Index) async throws -> Insight {
            try #require(try await LiteratureSimilarityCheck(client: picks, sources: [s]).run(CheckInput(text: text)).insights.first)
        }
        #expect(try await insight(Index(name: "x", answers: ["one": [], "two": []])).scores.isEmpty)
        let other = CitationRecord(authors: [], year: 2020, title: "Gardens", abstract: "Roses in spring.")
        let half = try await insight(Index(name: "x", answers: ["one": [other]]))
        #expect(half.scores.first?.value == 0 && half.scores.first?.detail.contains("0 of 1") == true)
    }
}
