//
//  InferenceService.swift
//  LocalLLM
//
//  Created by rdvt
//

import Foundation

/// Motor principal de inferencia para chat.
///
/// Soporta:
/// - Cloud (OpenAI-compatible): `POST /v1/chat/completions`
/// - Local (GGUF/llama.cpp): carga un `.gguf` y genera texto token a token
///
/// La propiedad `streamingText` se usa por UI para “streaming”:
/// - En local se actualiza incrementalmente por token.
/// - En cloud actualmente es actualización al final (no SSE real).
@MainActor
@Observable
final class InferenceService {
    /// Errores comunes presentables al usuario.
    enum InferenceError: LocalizedError {
        case missingApiKey
        case invalidBaseURL
        case httpError(status: Int, body: String?)
        case decodeError
        case noLocalModelSelected

        var errorDescription: String? {
            switch self {
            case .missingApiKey:
                "Falta la API key del proveedor Cloud."
            case .invalidBaseURL:
                "La URL base del proveedor Cloud no es válida."
            case let .httpError(status, body):
                if let body, !body.isEmpty { "HTTP \(status): \(body)" }
                else { "HTTP \(status)" }
            case .decodeError:
                "No se pudo interpretar la respuesta del servidor."
            case .noLocalModelSelected:
                "No hay modelo local seleccionado. Importa y selecciona un .gguf en la pestaña Modelos."
            }
        }
    }

    let settings: AppSettings
    let models: LocalModelStore
    private let logs: AppLogStore
    private var generationTask: Task<Void, Never>?
    private let llama = LocalLlamaEngine()

    private(set) var isGenerating = false
    private(set) var streamingText = ""
    private(set) var lastTokensPerSecond: Double = 0

    init(settings: AppSettings, logs: AppLogStore, models: LocalModelStore) {
        self.settings = settings
        self.logs = logs
        self.models = models
    }

    /// Cancela generación en curso (si existe).
    func stop() {
        generationTask?.cancel()
        generationTask = nil
        llama.stop()
        isGenerating = false
    }

    /// Genera texto según el modo configurado en `settings.inferenceMode`.
    func generate(
        prompt: String,
        systemPrompt: String,
        history: [(role: ChatRole, content: String)]
    ) async throws -> String {
        switch settings.inferenceMode {
        case .local:
            return try await generateLocal(prompt: prompt, systemPrompt: systemPrompt, history: history)
        case .cloud:
            return try await generateCloud(prompt: prompt, systemPrompt: systemPrompt, history: history)
        }
    }

    func startGenerateStreaming(
        prompt: String,
        systemPrompt: String,
        history: [(role: ChatRole, content: String)],
        onFinish: @escaping (Result<String, Error>) -> Void
    ) {
        stop()
        isGenerating = true
        streamingText = ""
        let startedAt = Date()

        generationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await self.generate(prompt: prompt, systemPrompt: systemPrompt, history: history)
                if Task.isCancelled { return }
                if self.streamingText != text {
                    self.streamingText = text
                }
                let elapsed = max(0.001, Date().timeIntervalSince(startedAt))
                self.lastTokensPerSecond = Double(text.split(separator: " ").count) / elapsed
                self.isGenerating = false
                onFinish(.success(text))
            } catch {
                if Task.isCancelled { return }
                self.logs.error("Generación fallida", details: error)
                self.isGenerating = false
                onFinish(.failure(error))
            }
        }
    }

    private func generateCloud(
        prompt: String,
        systemPrompt: String,
        history: [(role: ChatRole, content: String)]
    ) async throws -> String {
        /// Llama a un endpoint OpenAI-compatible.
        /// Requiere:
        /// - baseURL válido
        /// - API key en Keychain
        let apiKey = settings.getCloudApiKey().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { throw InferenceError.missingApiKey }

        guard var base = URL(string: settings.cloudBaseURL) else { throw InferenceError.invalidBaseURL }
        if base.path.isEmpty { base.appendPathComponent("") }
        let url = base.appendingPathComponent("v1/chat/completions")

        var messages: [OpenAIMessage] = []
        if !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.append(OpenAIMessage(role: "system", content: systemPrompt))
        }
        for item in history {
            messages.append(OpenAIMessage(role: item.role.rawValue, content: item.content))
        }
        messages.append(OpenAIMessage(role: "user", content: prompt))

        let requestBody = OpenAIChatRequest(
            model: settings.cloudModel,
            messages: messages,
            temperature: settings.temperature,
            max_tokens: settings.maxTokens
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(requestBody)

        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            throw InferenceError.httpError(status: status, body: String(data: data, encoding: .utf8))
        }

        guard let decoded = try? JSONDecoder().decode(OpenAIChatResponse.self, from: data) else {
            throw InferenceError.decodeError
        }
        return decoded.choices.first?.message.content ?? ""
    }

    private func generateLocal(
        prompt: String,
        systemPrompt: String,
        history: [(role: ChatRole, content: String)]
    ) async throws -> String {
        /// Generación local con llama.cpp (GGUF).
        /// Nota: corre fuera del MainActor y solo “publica” tokens a la UI en main.
        guard let modelURL = models.selectedModelURL else { throw InferenceError.noLocalModelSelected }

        let rendered = renderChatPrompt(systemPrompt: systemPrompt, history: history, prompt: prompt)
        let tuning = localTuning()
        let sampling = LocalLlamaEngine.Sampling(
            maxTokens: min(settings.maxTokens, tuning.contextSize),
            temperature: settings.temperature,
            topP: 0.95,
            topK: 40,
            minP: 0.05,
            typicalP: 1.0,
            repeatPenalty: 1.1,
            frequencyPenalty: 0.0,
            presencePenalty: 0.0,
            repeatLastN: 64,
            mirostat: 0,
            mirostatTau: 5.0,
            mirostatEta: 0.1,
            seed: -1,
            penalizeNewline: false
        )

        return try await withCheckedThrowingContinuation { cont in
            let startedAt = Date()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                do {
                    try self.llama.loadIfNeeded(
                        modelPath: modelURL.path,
                        nThreads: tuning.threads,
                        contextSize: tuning.contextSize,
                        nGpuLayers: 0,
                        onProgress: { _ in }
                    )

                    var out = ""
                    try self.llama.generate(prompt: rendered, sampling: sampling) { token in
                        out += token
                        DispatchQueue.main.async { [weak self] in
                            self?.streamingText = out
                        }
                    }
                    let elapsed = max(0.001, Date().timeIntervalSince(startedAt))
                    DispatchQueue.main.async { [weak self] in
                        self?.lastTokensPerSecond = Double(out.split(separator: " ").count) / elapsed
                    }
                    cont.resume(returning: out)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private struct LocalTuning {
        let threads: Int
        let contextSize: Int
    }

    private func localTuning() -> LocalTuning {
        /// Auto-tune básico para reducir cierres por memoria en dispositivos con menos RAM.
        let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
        let memoryBytes = ProcessInfo.processInfo.physicalMemory
        let memoryGB = Double(memoryBytes) / 1024.0 / 1024.0 / 1024.0

        if settings.localAutoTune {
            let threads = min(6, max(2, cores - 2))
            let contextSize = memoryGB >= 7.0 ? 4096 : 2048
            return LocalTuning(threads: threads, contextSize: contextSize)
        }

        let manualThreads = settings.localThreads > 0 ? settings.localThreads : min(6, max(2, cores - 2))
        let manualContext = settings.localContextSize > 0 ? settings.localContextSize : (memoryGB >= 7.0 ? 4096 : 2048)
        return LocalTuning(threads: max(2, manualThreads), contextSize: max(512, manualContext))
    }

    private func renderChatPrompt(
        systemPrompt: String,
        history: [(role: ChatRole, content: String)],
        prompt: String
    ) -> String {
        /// Renderizado simple a texto plano.
        ///
        /// Esto permite usar modelos instruct sin depender de un tokenizer/chat template específico.
        /// Si quieres compatibilidad “exacta” con un modelo (por ejemplo ChatML, Llama 3, etc.),
        /// este es el punto donde se reemplaza el formato.
        var parts: [String] = []
        let sys = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sys.isEmpty {
            parts.append("System: \(sys)")
        }
        for item in history {
            switch item.role {
            case .system:
                parts.append("System: \(item.content)")
            case .user:
                parts.append("User: \(item.content)")
            case .assistant:
                parts.append("Assistant: \(item.content)")
            }
        }
        parts.append("User: \(prompt)")
        parts.append("Assistant:")
        return parts.joined(separator: "\n")
    }
}

struct OpenAIMessage: Codable, Hashable {
    let role: String
    let content: String
}

/// Request OpenAI-compatible para `POST /v1/chat/completions`.
///
/// Se modela con los nombres esperados por la API (`max_tokens`, etc.) para evitar
/// transformaciones adicionales al serializar.
struct OpenAIChatRequest: Codable {
    let model: String
    let messages: [OpenAIMessage]
    let temperature: Double?
    let max_tokens: Int?
}

/// Respuesta OpenAI-compatible de `POST /v1/chat/completions` (versión mínima).
///
/// Solo se decodifica lo necesario para extraer `choices[0].message.content`.
struct OpenAIChatResponse: Codable {
    struct Choice: Codable {
        struct Message: Codable {
            let role: String?
            let content: String
        }

        let index: Int?
        let message: Message
        let finish_reason: String?
    }

    let choices: [Choice]
}
