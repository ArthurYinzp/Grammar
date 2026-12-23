import Foundation

/// The one way services reach the network, so tests can answer instead. On demand only: nothing here runs while
/// the user types.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}
public struct URLSessionTransport: HTTPTransport {
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        guard let http = response as? HTTPURLResponse else { throw ServiceError(message: "No HTTP response.") }
        return (data, http)
    }
}

public struct ServiceError: Error, LocalizedError, Equatable {
    public var message: String
    /// The key is wrong or out of credit: asking again won't help.
    public var fatal: Bool
    public init(message: String, fatal: Bool = false) {
        self.message = message
        self.fatal = fatal
    }

    public var errorDescription: String? { message }

    /// The error for a non-2xx status, with the service's own message when it sent one.
    static func status(_ code: Int, _ data: Data, service: String) -> ServiceError {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = (json?["description"] as? String) ?? (json?["error"] as? String) ?? (json?["message"] as? String) ?? ""
        switch code {
        case 401, 403: return ServiceError(message: "\(service): the API key was refused. \(detail)", fatal: true)
        case 402: return ServiceError(message: "\(service): out of credits. \(detail)", fatal: true)
        case 429: return ServiceError(message: "\(service): too many requests, try again later.", fatal: false)
        default: return ServiceError(message: "\(service): error \(code). \(detail)", fatal: false)
        }
    }
}

extension HTTPTransport {
    /// Sends and returns the raw JSON body of a 2xx answer (`Data` is `Sendable` across `async` boundaries).
    func jsonData(_ request: URLRequest, service: String) async throws -> Data {
        var r = request
        r.timeoutInterval = r.timeoutInterval == 60 ? 30 : r.timeoutInterval
        let (data, http) = try await send(r)
        guard (200..<300).contains(http.statusCode) else { throw ServiceError.status(http.statusCode, data, service: service) }
        return data
    }

    static func decodeJSONObject(_ data: Data, service: String) throws -> [String: Any] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ServiceError(message: "\(service): the answer wasn't JSON.")
        }
        return json
    }
}
