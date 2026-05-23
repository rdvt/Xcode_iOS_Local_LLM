//
//  LocalLLMApp.swift
//  LocalLLM
//
//  Created by rdvt
//

import SwiftUI
import SwiftData

/// Punto de entrada de la app.
///
/// Responsabilidades:
/// - Crear e inyectar los servicios/stores principales por `environment(...)`.
/// - Configurar el contenedor de SwiftData (persistencia de chats y tareas).
/// - Preparar directorios de trabajo en Documents (Modelos, StableDiffusion).
@main
struct LocalLLMApp: App {
    private let settings = AppSettings()
    private let logs = AppLogStore()
    private let models = LocalModelStore()
    private let stableDiffusion = StableDiffusionStore()
    private let server = LocalOpenAIServer()
    private let inference: InferenceService

    init() {
        /// Motor unificado de inferencia (local GGUF + cloud OpenAI-compatible).
        self.inference = InferenceService(settings: settings, logs: logs, models: models)

        /// Directorios usados para transferencia por Finder y almacenamiento local.
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: docs.appendingPathComponent("Models", isDirectory: true), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: docs.appendingPathComponent("StableDiffusion", isDirectory: true), withIntermediateDirectories: true)

        /// Refresca caches de archivos al iniciar.
        models.refresh()
        stableDiffusion.refresh()

        /// Diagnóstico rápido para confirmar que File Sharing está activo (Finder).
        let fileSharing = Bundle.main.object(forInfoDictionaryKey: "UIFileSharingEnabled") as? Bool
        let openInPlace = Bundle.main.object(forInfoDictionaryKey: "LSSupportsOpeningDocumentsInPlace") as? Bool
        logs.info("File Sharing", details: "UIFileSharingEnabled=\(fileSharing?.description ?? "nil"), LSSupportsOpeningDocumentsInPlace=\(openInPlace?.description ?? "nil")")
    }

    /// Contenedor SwiftData para persistir entidades principales.
    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            ChatSession.self,
            ChatMessage.self,
            AppTask.self,
        ])
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)

        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environment(settings)
                .environment(logs)
                .environment(models)
                .environment(stableDiffusion)
                .environment(server)
                .environment(inference)
        }
        .modelContainer(sharedModelContainer)
    }
}
