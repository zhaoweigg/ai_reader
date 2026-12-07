import CryptoKit
import Foundation

/// Model support cannot prove access to a premium tier on a particular key or
/// account. Only a refusal naming that tier is retried at the provider default.
/// Remember the refusal for this connection without retaining the credential.
struct ChatFastRoute {
    private static let refusals = HostedToolRefusals()
    private let key: String
    private let parameter: String
    private let value: String

    init?(_ controls: ChatModelControls, credential: String) {
        guard let fast = controls.fast else { return nil }
        parameter = fast.parameter
        value = fast.value
        let endpoint = controls.provider == .chatGPT ? ChatGPTEndpoints.responses.absoluteString : controls.profile.endpoint
        let components = [controls.provider.rawValue, endpoint, controls.profile.model, credential]
        key = SHA256.hash(data: Data(components.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n").utf8)).description
    }

    var isUnavailable: Bool { Self.refusals[key] != nil }

    func apply(to body: inout [String: Any]) {
        if !isUnavailable { body[parameter] = value }
    }

    func open(_ request: URLRequest, transport: any ChatTransport) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        guard let data = request.httpBody, var body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              body.removeValue(forKey: parameter) as? String == value else { return try await transport.open(request) }
        var defaultRequest = request
        defaultRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        if isUnavailable { return try await transport.open(defaultRequest) }

        let (response, lines) = try await transport.open(request)
        guard [400, 403, 422].contains(response.statusCode) else { return (response, lines) }
        var errorData = Data()
        for try await line in lines {
            errorData.append(Data(line.utf8))
            if errorData.count > 16_384 { break }
        }
        if declinedFast(errorData) {
            Self.refusals[key] = "Fast unavailable"
            try Task.checkCancellation()
            return try await transport.open(defaultRequest)
        }
        // The regular provider error handler still sees its original error body.
        return (response, AsyncThrowingStream { continuation in
            continuation.yield(String(decoding: errorData, as: UTF8.self))
            continuation.finish()
        })
    }

    private func declinedFast(_ data: Data) -> Bool {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let error = body["error"] as? [String: Any] else { return false }
        if error["param"] as? String == parameter { return true }
        guard let message = (error["message"] as? String)?.lowercased(),
              message.contains("fast mode") || message.contains(parameter) else { return false }
        return ["not allowed", "not available", "not supported", "does not support", "does not have access",
                "requires access", "not enabled", "not eligible"].contains { message.contains($0) }
    }
}
