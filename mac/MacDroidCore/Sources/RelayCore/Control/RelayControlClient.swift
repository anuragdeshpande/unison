import Foundation

public enum RelayControlClientError: Error, Equatable, Sendable, LocalizedError {
    case daemonNotRunning(URL)
    case unauthorized
    case httpStatus(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .daemonNotRunning(let dir):
            return "Relay daemon is not running (missing \(ControlEndpointRecord.fileURL(in: dir).path(percentEncoded: false))). Start it with `relay daemon`."
        case .unauthorized:
            return "Control API authentication failed."
        case .httpStatus(let code, let message):
            return "Control API error (\(code)): \(message)"
        case .invalidResponse:
            return "Invalid JSON response from Relay Control API."
        }
    }
}

/// Loopback HTTP client used by the `relay` CLI, Finder integration, and local automation.
public struct RelayControlClient: Sendable {
    public let endpoint: ControlEndpointRecord
    private let session: URLSession

    public init(endpoint: ControlEndpointRecord, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    public static func fromStateDirectory(_ stateDirectory: URL) throws -> RelayControlClient {
        guard let record = ControlEndpointRecord.load(from: stateDirectory) else {
            throw RelayControlClientError.daemonNotRunning(stateDirectory)
        }
        return RelayControlClient(endpoint: record)
    }

    public func health() async throws -> RelayControlHealth {
        try await get(path: "/v1/health", as: RelayControlHealth.self)
    }

    public func status() async throws -> RelayControlResponse {
        try await get(path: "/v1/status", as: RelayControlResponse.self)
    }

    public func devices() async throws -> RelayControlResponse {
        try await get(path: "/v1/devices", as: RelayControlResponse.self)
    }

    public func recentEvents() async throws -> [RelayEventSummary] {
        try await get(path: "/v1/events/recent", as: [RelayEventSummary].self)
    }

    public func execute(_ command: RelayCommand) async throws -> RelayControlResponse {
        let body = try JSONEncoder().encode(RelayControlRequest(command: command))
        return try await sendRequest(method: "POST", path: "/v1/command", body: body, as: RelayControlResponse.self)
    }

    private func get<T: Decodable>(path: String, as type: T.Type) async throws -> T {
        try await sendRequest(method: "GET", path: path, body: nil, as: type)
    }

    private func sendRequest<T: Decodable>(
        method: String,
        path: String,
        body: Data?,
        as type: T.Type
    ) async throws -> T {
        guard let url = URL(string: "http://\(endpoint.host):\(endpoint.port)\(path)") else {
            throw RelayControlClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RelayControlClientError.invalidResponse
        }
        if http.statusCode == 401 {
            throw RelayControlClientError.unauthorized
        }
        if let decoded = try? JSONDecoder().decode(T.self, from: data) {
            return decoded
        }
        if !(200...299).contains(http.statusCode) {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw RelayControlClientError.httpStatus(http.statusCode, text)
        }
        throw RelayControlClientError.invalidResponse
    }
}
