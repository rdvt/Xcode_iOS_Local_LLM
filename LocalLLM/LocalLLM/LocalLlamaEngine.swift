//
//  LocalLlamaEngine.swift
//  LocalLLM
//
//  Created by rdvt
//

import Foundation

/// Error de alto nivel para la capa de inferencia local (llama.cpp).
///
/// El wrapper ObjC/C++ puede lanzar `NSException`; aquí se convierte a `Error`
/// para integrarlo con Swift Concurrency y la UI sin crashear la app.
struct LocalLlamaError: LocalizedError, Hashable {
    let message: String

    var errorDescription: String? { message }

    static func from(exception: NSException) -> LocalLlamaError {
        let name = exception.name.rawValue
        let reason = exception.reason ?? "Sin detalle"
        return LocalLlamaError(message: "\(name): \(reason)")
    }
}

/// Motor de inferencia local basado en un wrapper de llama.cpp para iOS.
///
/// Responsabilidades:
/// - Cargar y liberar un modelo GGUF desde disco.
/// - Ejecutar generación token-a-token vía callback para soportar streaming en UI.
/// - Encapsular detalles del wrapper (`LlamaIosWrapper`) y su gestión de memoria.
final class LocalLlamaEngine {
    /// Parámetros de muestreo (sampling) para controlar aleatoriedad/calidad.
    ///
    /// Estos valores se pasan 1:1 al wrapper; por diseño se mantiene “plano”
    /// para facilitar mapear ajustes de UI a parámetros del motor.
    struct Sampling {
        var maxTokens: Int
        var temperature: Double
        var topP: Double
        var topK: Int
        var minP: Double
        var typicalP: Double
        var repeatPenalty: Double
        var frequencyPenalty: Double
        var presencePenalty: Double
        var repeatLastN: Int
        var mirostat: Int
        var mirostatTau: Double
        var mirostatEta: Double
        var seed: Int64
        var penalizeNewline: Bool
    }

    private let wrapper = LlamaIosWrapper()
    private var loadedModelPath: String?

    /// Libera el modelo cargado actualmente y reinicia el estado del motor.
    func unload() {
        wrapper.freeModel()
        loadedModelPath = nil
    }

    /// Solicita detener una generación en curso (si el wrapper lo soporta).
    func stop() {
        wrapper.stop()
    }

    /// Carga el modelo si no está cargado o si cambió la ruta.
    ///
    /// - Parameters:
    ///   - modelPath: Ruta absoluta del archivo `.gguf` en el sandbox.
    ///   - nThreads: Número de hilos CPU (en iPhone suele ser 2–6).
    ///   - contextSize: Tamaño de contexto (n_ctx); valores altos consumen más RAM.
    ///   - nGpuLayers: Capas “GPU” (en iOS suele ser 0; se deja por compatibilidad).
    ///   - onProgress: Progreso 0…1 reportado por el wrapper.
    func loadIfNeeded(
        modelPath: String,
        nThreads: Int,
        contextSize: Int,
        nGpuLayers: Int,
        onProgress: @escaping (Double) -> Void
    ) throws {
        if wrapper.isModelLoaded(), loadedModelPath == modelPath { return }
        unload()
        if let ex = tryBlock({
            self.wrapper.loadModel(
                atPath: modelPath,
                nThreads: Int32(nThreads),
                contextSize: Int32(contextSize),
                nGpuLayers: Int32(nGpuLayers),
                progressCallback: { progress in
                    onProgress(progress)
                }
            )
        }) {
            throw LocalLlamaError.from(exception: ex)
        }
        loadedModelPath = modelPath
    }

    /// Genera texto de salida a partir de un prompt completo.
    ///
    /// El callback `onToken` se invoca conforme se van produciendo tokens, lo cual
    /// permite implementar streaming en `InferenceService` y actualizar la UI.
    func generate(prompt: String, sampling: Sampling, onToken: @escaping (String) -> Void) throws {
        if let ex = tryBlock({
            self.wrapper.generate(
                withPrompt: prompt,
                maxTokens: Int32(sampling.maxTokens),
                temperature: sampling.temperature,
                topP: sampling.topP,
                topK: Int32(sampling.topK),
                minP: sampling.minP,
                typicalP: sampling.typicalP,
                repeatPenalty: sampling.repeatPenalty,
                frequencyPenalty: sampling.frequencyPenalty,
                presencePenalty: sampling.presencePenalty,
                repeatLastN: Int32(sampling.repeatLastN),
                mirostat: Int32(sampling.mirostat),
                mirostatTau: sampling.mirostatTau,
                mirostatEta: sampling.mirostatEta,
                seed: sampling.seed,
                penalizeNewline: sampling.penalizeNewline,
                tokenCallback: { token in
                    onToken(token)
                }
            )
        }) {
            throw LocalLlamaError.from(exception: ex)
        }
    }
}
