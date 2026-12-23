import Foundation

/// How often an academic word is used in scholarly works, for a word a rewrite added. Only the word is sent, only when
/// the user asks. A count is evidence that the word is in use, not proof that it fits the sentence.
public struct WordUsage: Sendable {
    public struct Count: Equatable, Sendable {
        public var source: String
        public var works: Int
        /// Where the word was looked for.
        public var scope: String

        public init(source: String, works: Int, scope: String) {
            self.source = source
            self.works = works
            self.scope = scope
        }
    }

    public let transport: any HTTPTransport
    public init(transport: any HTTPTransport = URLSessionTransport()) { self.transport = transport }

    /// OpenAlex (titles, abstracts and some full texts); Crossref titles when OpenAlex doesn't answer, which without a
    /// key happens once its small daily allowance is used up. No retries.
    public func count(_ word: String) async throws -> Count {
        let term = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.count <= 60, !term.contains("\"") else { throw ServiceError(message: "Nothing to look up.") }
        do {
            let json = try await object("https://api.openalex.org/works", service: "OpenAlex", [
                URLQueryItem(name: "search", value: "\"\(term)\""), URLQueryItem(name: "per_page", value: "1"),
                URLQueryItem(name: "select", value: "id"),
            ])
            if let n = ((json["meta"] as? [String: Any])?["count"] as? NSNumber)?.intValue {
                return Count(source: "OpenAlex", works: n, scope: String(localized: "titles, abstracts and full texts"))
            }
        } catch let error where error is CancellationError || (error as? URLError)?.code == .cancelled {
            throw CancellationError()
        } catch {
            // Crossref answers instead.
        }
        // Crossref matches any of the words, so a phrase would count the wrong works.
        guard !term.contains(where: \.isWhitespace) else {
            throw ServiceError(message: String(localized: "OpenAlex can't answer now. Try again tomorrow."))
        }
        let json = try await object("https://api.crossref.org/works", service: "Crossref", [
            URLQueryItem(name: "query.title", value: term), URLQueryItem(name: "rows", value: "0"),
        ])
        guard let n = ((json["message"] as? [String: Any])?["total-results"] as? NSNumber)?.intValue else {
            throw ServiceError(message: String(localized: "The literature indexes didn't answer. Try again later."))
        }
        return Count(source: "Crossref", works: n, scope: String(localized: "titles"))
    }

    private func object(_ endpoint: String, service: String, _ query: [URLQueryItem]) async throws -> [String: Any] {
        guard var c = URLComponents(string: endpoint) else { throw ServiceError(message: "\(service): invalid endpoint URL.") }
        c.queryItems = query
        guard let url = c.url else { throw ServiceError(message: "\(service): could not encode query.") }
        return try URLSessionTransport.decodeJSONObject(try await transport.jsonData(URLRequest(url: url), service: service), service: service)
    }
}
