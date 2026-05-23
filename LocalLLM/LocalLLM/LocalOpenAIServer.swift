//
//  LocalOpenAIServer.swift
//  LocalLLM
//
//  Created by rdvt
//

import Foundation
import Network

/// Servidor HTTP local con endpoints OpenAI-compatibles.
///
/// Objetivo:
/// - Permitir que otras apps/herramientas hablen con el dispositivo como si fuese un “OpenAI API”.
///
/// Endpoints soportados:
/// - `GET /health`
/// - `GET /v1/models`
/// - `POST /v1/chat/completions`
/// - `POST /v1/completions`
///
/// Seguridad:
/// - Si `apiKey` está configurada, se exige `Authorization: Bearer <key>` para rutas `/v1/*`.
@Observable
final class LocalOpenAIServer {
    enum ServerError: Error {
        case alreadyRunning
        case notRunning
    }

    private var listener: NWListener?
    private var apiKey: String?

    private(set) var isRunning: Bool = false
    private(set) var localURL: String?

    /// Inicia el servidor en el puerto indicado.
    ///
    /// - Parameters:
    ///   - port: puerto TCP local.
    ///   - apiKey: opcional; protege `/v1/*` si se define.
    ///   - inference: motor que genera las respuestas.
    ///   - logs: logger interno para diagnóstico.
    func start(port: Int, apiKey: String?, inference: InferenceService, logs: AppLogStore) async throws {
        guard listener == nil else { throw ServerError.alreadyRunning }
        self.apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwListener = try NWListener(using: params, on: NWEndpoint.Port(integerLiteral: NWEndpoint.Port.IntegerLiteralType(port)))
        nwListener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.handle(connection: connection, inference: inference, logs: logs) {}
        }
        nwListener.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                switch state {
                case .ready:
                    self?.isRunning = true
                    self?.localURL = "http://localhost:\(port)"
                    logs.info("Servidor iniciado", details: self?.localURL ?? "")
                case let .failed(error):
                    logs.error("Servidor falló", details: error)
                    self?.isRunning = false
                    self?.localURL = nil
                    self?.listener?.cancel()
                    self?.listener = nil
                case .cancelled:
                    self?.isRunning = false
                    self?.localURL = nil
                default:
                    break
                }
            }
        }

        self.listener = nwListener
        nwListener.start(queue: .global(qos: .userInitiated))
    }

    func stop(logs: AppLogStore) {
        listener?.cancel()
        listener = nil
        isRunning = false
        localURL = nil
        logs.info("Servidor detenido")
    }

    /// Lee un request HTTP simple y responde una sola vez (Connection: close).
    private func handle(connection: NWConnection, inference: InferenceService, logs: AppLogStore, onFinish: @escaping () -> Void) {
        connection.start(queue: .global(qos: .userInitiated))
        receiveRequest(connection: connection) { [weak self] request in
            guard let self else { return }
            Task {
                let response = await self.route(request: request, inference: inference, logs: logs)
                self.sendResponse(connection: connection, response: response) {
                    connection.cancel()
                    onFinish()
                }
            }
        }
    }

    private func receiveRequest(connection: NWConnection, completion: @escaping (HTTPRequest) -> Void) {
        var buffer = Data()

        func receiveMore() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let data { buffer.append(data) }
                if isComplete || error != nil {
                    completion(HTTPRequest.invalid)
                    return
                }
                if let request = HTTPRequest.parse(from: buffer) {
                    completion(request)
                } else {
                    receiveMore()
                }
            }
        }

        receiveMore()
    }

    private func sendResponse(connection: NWConnection, response: HTTPResponse, completion: @escaping () -> Void) {
        let data = response.serialize()
        connection.send(content: data, completion: .contentProcessed { _ in completion() })
    }

    private func route(request: HTTPRequest, inference: InferenceService, logs: AppLogStore) async -> HTTPResponse {
        guard request.isValid else {
            return .json(status: 400, ["error": "Bad request"])
        }

        if request.method == "OPTIONS" {
            return .empty(status: 204, headers: corsHeaders())
        }

        if request.path.hasPrefix("/v1/"), !isAuthorized(request: request) {
            return .json(status: 401, ["error": "Unauthorized"], headers: corsHeaders())
        }

        switch (request.method, request.path) {
        case ("GET", "/health"):
            return .json(status: 200, ["status": "ok"], headers: corsHeaders())
        case ("GET", "/v1/models"):
            let model = await MainActor.run { inference.settings.cloudModel }
            return .json(
                status: 200,
                [
                    "object": "list",
                    "data": [
                        [
                            "id": model,
                            "object": "model",
                            "owned_by": "local"
                        ]
                    ]
                ],
                headers: corsHeaders()
            )
        case ("POST", "/v1/chat/completions"):
            return await handleChatCompletions(request: request, inference: inference, logs: logs)
        case ("POST", "/v1/completions"):
            return await handleCompletions(request: request, inference: inference, logs: logs)
        default:
            return .json(status: 404, ["error": "Not found"], headers: corsHeaders())
        }
    }

    private func handleChatCompletions(request: HTTPRequest, inference: InferenceService, logs: AppLogStore) async -> HTTPResponse {
        guard let body = request.jsonBody else {
            return .json(status: 400, ["error": "Invalid JSON"], headers: corsHeaders())
        }
        let messages = body["messages"] as? [[String: Any]] ?? []
        if messages.isEmpty {
            return .json(status: 400, ["error": "messages must be a non-empty array"], headers: corsHeaders())
        }

        var system = ""
        var history: [(ChatRole, String)] = []
        var prompt = ""

        for (i, msg) in messages.enumerated() {
            let role = (msg["role"] as? String) ?? ""
            let content = (msg["content"] as? String) ?? ""
            if role == "system" {
                system += system.isEmpty ? content : ("\n" + content)
                continue
            }
            if i == messages.count - 1, role == "user" {
                prompt = content
            } else if let mapped = ChatRole(rawValue: role) {
                history.append((mapped, content))
            }
        }

        let systemPrompt = system.isEmpty ? "Eres un asistente útil." : system
        do {
            let text = try await inference.generate(prompt: prompt, systemPrompt: systemPrompt, history: history)
            let model = await MainActor.run { inference.settings.cloudModel }
            return .json(
                status: 200,
                chatResponse(model: model, text: text),
                headers: corsHeaders()
            )
        } catch {
            logs.error("Servidor /v1/chat/completions falló", details: error)
            return .json(status: 500, ["error": "Internal server error", "message": "\(error)"], headers: corsHeaders())
        }
    }

    private func handleCompletions(request: HTTPRequest, inference: InferenceService, logs: AppLogStore) async -> HTTPResponse {
        guard let body = request.jsonBody else {
            return .json(status: 400, ["error": "Invalid JSON"], headers: corsHeaders())
        }
        guard let prompt = body["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .json(status: 400, ["error": "prompt is required"], headers: corsHeaders())
        }

        do {
            let text = try await inference.generate(prompt: prompt, systemPrompt: "Eres un asistente útil.", history: [])
            let model = await MainActor.run { inference.settings.cloudModel }
            return .json(
                status: 200,
                [
                    "id": "cmpl-\(UUID().uuidString.lowercased())",
                    "object": "text_completion",
                    "created": Int(Date().timeIntervalSince1970),
                    "model": model,
                    "choices": [
                        ["index": 0, "text": text, "finish_reason": "stop"]
                    ]
                ],
                headers: corsHeaders()
            )
        } catch {
            logs.error("Servidor /v1/completions falló", details: error)
            return .json(status: 500, ["error": "Internal server error", "message": "\(error)"], headers: corsHeaders())
        }
    }

    private func chatResponse(model: String, text: String) -> [String: Any] {
        [
            "id": "chatcmpl-\(UUID().uuidString.lowercased())",
            "object": "chat.completion",
            "created": Int(Date().timeIntervalSince1970),
            "model": model,
            "choices": [
                [
                    "index": 0,
                    "message": ["role": "assistant", "content": text],
                    "finish_reason": "stop"
                ]
            ]
        ]
    }

    private func isAuthorized(request: HTTPRequest) -> Bool {
        let key = (apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { return true }
        let auth = request.headers["authorization"] ?? ""
        return auth.trimmingCharacters(in: .whitespacesAndNewlines) == "Bearer \(key)"
    }

    private func corsHeaders() -> [String: String] {
        [
            "Access-Control-Allow-Origin": "*",
            "Access-Control-Allow-Headers": "Content-Type, Authorization",
            "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
        ]
    }
}

/// Request HTTP mínimo (no pretende ser un parser completo).
///
/// - Soporta `Content-Length`.
/// - Lee headers y body, y expone un `jsonBody` si el body es JSON.
struct HTTPRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
    let isValid: Bool

    static let invalid = HTTPRequest(method: "", path: "", headers: [:], body: Data(), isValid: false)

    var jsonBody: [String: Any]? {
        guard !body.isEmpty else { return [:] }
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    static func parse(from data: Data) -> HTTPRequest? {
        guard let range = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerData = data.subdata(in: 0..<range.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else { return invalid }
        let lines = headerText.split(separator: "\r\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first else { return invalid }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return invalid }

        let method = String(parts[0])
        let path = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let idx = line.firstIndex(of: ":")
            guard let idx else { continue }
            let key = line[..<idx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: idx)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { headers[key] = value }
        }

        let contentLength = Int(headers["content-length"] ?? "") ?? 0
        let bodyStart = range.upperBound
        let available = data.count - bodyStart
        guard available >= contentLength else { return nil }
        let body = data.subdata(in: bodyStart..<(bodyStart + contentLength))

        return HTTPRequest(method: method, path: path, headers: headers, body: body, isValid: true)
    }
}

/// Respuesta HTTP mínima.
///
/// Por simplicidad:
/// - Siempre cierra la conexión (`Connection: close`).
/// - Por defecto responde JSON.
struct HTTPResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data

    func serialize() -> Data {
        var lines: [String] = []
        lines.append("HTTP/1.1 \(status) \(reasonPhrase(for: status))")

        var finalHeaders = headers
        finalHeaders["Content-Length"] = "\(body.count)"
        finalHeaders["Connection"] = "close"
        if finalHeaders["Content-Type"] == nil {
            finalHeaders["Content-Type"] = "application/json; charset=utf-8"
        }
        for (k, v) in finalHeaders {
            lines.append("\(k): \(v)")
        }
        lines.append("")
        lines.append("")

        var out = Data(lines.joined(separator: "\r\n").utf8)
        out.append(body)
        return out
    }

    static func empty(status: Int, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(status: status, headers: headers, body: Data())
    }

    static func json(status: Int, _ obj: Any, headers: [String: String] = [:]) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [])) ?? Data("{}".utf8)
        var h = headers
        h["Content-Type"] = "application/json; charset=utf-8"
        return HTTPResponse(status: status, headers: h, body: data)
    }
}

private func reasonPhrase(for status: Int) -> String {
    switch status {
    case 200: "OK"
    case 204: "No Content"
    case 400: "Bad Request"
    case 401: "Unauthorized"
    case 404: "Not Found"
    case 500: "Internal Server Error"
    default: "OK"
    }
}
