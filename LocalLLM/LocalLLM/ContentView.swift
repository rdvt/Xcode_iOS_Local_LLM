//
//  ContentView.swift
//  LocalLLM
//
//  Created by rdvt
//

import SwiftUI

/// Raíz de navegación de la app.
///
/// Define las pestañas principales y encapsula cada flujo en su `NavigationStack`.
/// Los servicios (`AppSettings`, stores, etc.) se inyectan desde `LocalLLMApp` por `environment(...)`.
struct AppRootView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        TabView {
            NavigationStack {
                HomeView()
            }
            .tabItem { Label("Inicio", systemImage: "house") }

            NavigationStack {
                ChatView()
            }
            .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }

            NavigationStack {
                ModelsView()
            }
            .tabItem { Label("Modelos", systemImage: "cpu") }

            NavigationStack {
                ImageStudioView()
            }
            .tabItem { Label("Imagen", systemImage: "photo.on.rectangle") }

            NavigationStack {
                ServerView()
            }
            .tabItem { Label("Servidor", systemImage: "server.rack") }

            NavigationStack {
                TasksView()
            }
            .tabItem { Label("Tareas", systemImage: "checklist") }

            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("Ajustes", systemImage: "gearshape") }

            NavigationStack {
                LogsView()
            }
            .tabItem { Label("Logs", systemImage: "doc.plaintext") }
        }
        .preferredColorScheme(settings.colorSchemePreference)
    }
}

#Preview {
    let settings = AppSettings()
    let logs = AppLogStore()
    let models = LocalModelStore()
    AppRootView()
        .environment(settings)
        .environment(logs)
        .environment(models)
        .environment(StableDiffusionStore())
        .environment(LocalOpenAIServer())
        .environment(InferenceService(settings: settings, logs: logs, models: models))
}
