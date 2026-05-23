//
//  HomeView.swift
//  LocalLLM
//
//  Created by rdvt
//

import SwiftData
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import CoreML

/// Utilidad de UI para cerrar el teclado de forma imperativa.
///
/// En SwiftUI el foco del teclado no siempre es trivial de controlar desde todas las vistas.
/// Esta extensión usa `sendAction` para pedir al primer respondedor que renuncie al foco.
private extension View {
    func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// Pantalla de inicio.
///
/// Muestra un resumen simple de chats recientes y permite crear uno nuevo.
/// La lista está respaldada por SwiftData (`@Query`) y se actualiza automáticamente.
struct HomeView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ChatSession.updatedAt, order: .reverse) private var sessions: [ChatSession]

    var body: some View {
        List {
            Section("Chats") {
                if sessions.isEmpty {
                    Text("Crea un chat para empezar.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sessions.prefix(8)) { session in
                        NavigationLink {
                            ChatDetailView(session: session)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(session.title)
                                    .lineLimit(1)
                                Text(session.updatedAt, style: .relative)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("LocalLLM")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    let session = ChatSession(title: "Nuevo chat")
                    modelContext.insert(session)
                } label: {
                    Label("Nuevo", systemImage: "plus")
                }
            }
        }
    }
}

/// Lista principal de chats.
///
/// - En iPhone (size class compact): lista simple con navegación push.
/// - En iPad/landscape (no compact): `NavigationSplitView` con selección persistente.
struct ChatView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Query(sort: \ChatSession.updatedAt, order: .reverse) private var sessions: [ChatSession]
    @State private var selectedSessionId: UUID?

    var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                List {
                    if sessions.isEmpty {
                        ContentUnavailableView("No hay chats", systemImage: "bubble.left.and.bubble.right", description: Text("Crea un chat para empezar."))
                    } else {
                        ForEach(sessions) { session in
                            NavigationLink {
                                ChatDetailView(session: session)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(session.title)
                                        .lineLimit(1)
                                    Text(session.updatedAt, style: .relative)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete(perform: deleteSessions)
                    }
                }
                .navigationTitle("Chats")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            createNewChat()
                        } label: {
                            Label("Nuevo", systemImage: "plus")
                        }
                    }
                }
            } else {
                NavigationSplitView {
                    Group {
                        if sessions.isEmpty {
                            ContentUnavailableView("No hay chats", systemImage: "bubble.left.and.bubble.right", description: Text("Crea un chat para empezar."))
                        } else {
                            List(selection: $selectedSessionId) {
                                ForEach(sessions) { session in
                                    Text(session.title)
                                        .tag(session.id as UUID?)
                                }
                                .onDelete(perform: deleteSessions)
                            }
                        }
                    }
                    .navigationTitle("Chats")
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                createNewChat()
                            } label: {
                                Label("Nuevo", systemImage: "plus")
                            }
                        }
                    }
                } detail: {
                    if let session = sessions.first(where: { $0.id == selectedSessionId }) {
                        ChatDetailView(session: session)
                    } else {
                        ContentUnavailableView("Selecciona un chat", systemImage: "bubble.left.and.bubble.right", description: Text("Crea un chat o selecciona uno existente."))
                    }
                }
                .onAppear {
                    if selectedSessionId == nil {
                        selectedSessionId = sessions.first?.id
                    }
                }
                .onChange(of: sessions.count) { _, _ in
                    if selectedSessionId == nil {
                        selectedSessionId = sessions.first?.id
                    }
                }
            }
        }
    }

    private func deleteSessions(at offsets: IndexSet) {
        let deletingIds = offsets.map { sessions[$0].id }
        if let selectedSessionId, deletingIds.contains(selectedSessionId) {
            self.selectedSessionId = nil
        }
        for index in offsets {
            modelContext.delete(sessions[index])
        }
    }

    private func createNewChat() {
        let session = ChatSession(title: "Nuevo chat")
        modelContext.insert(session)
        selectedSessionId = session.id
    }
}

/// Detalle de un chat (historial + compositor de entrada).
///
/// Responsabilidades:
/// - Renderizar mensajes (`ChatMessage`) con estilo tipo burbuja.
/// - Enviar mensajes del usuario y arrancar inferencia vía `InferenceService`.
/// - Persistir mensajes en SwiftData (a través del `modelContext`).
/// - Permitir adjuntar una imagen desde Fotos (ejemplo mínimo de adjuntos).
struct ChatDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AppSettings.self) private var settings
    @Environment(AppLogStore.self) private var logs
    @Environment(InferenceService.self) private var inference

    @Bindable var session: ChatSession

    @State private var input = ""
    @State private var isPresentingImagePicker = false
    @State private var selectedImageData: Data?

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(session.messages.sorted(by: { $0.createdAt < $1.createdAt })) { msg in
                            ChatBubble(message: msg)
                                .id(msg.id)
                        }

                        if inference.isGenerating {
                            ChatBubblePreview(role: .assistant, text: inference.streamingText.isEmpty ? "…" : inference.streamingText)
                                .id("streaming")
                        }
                    }
                    .padding()
                }
                .onChange(of: session.messages.count) { _, _ in
                    scrollToBottom(proxy: proxy)
                }
                .onChange(of: inference.streamingText) { _, _ in
                    scrollToBottom(proxy: proxy)
                }
                .onAppear {
                    scrollToBottom(proxy: proxy)
                }
            }

            Divider()

            VStack(spacing: 8) {
                if selectedImageData != nil {
                    HStack {
                        Text("Adjunto: imagen")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Quitar") {
                            selectedImageData = nil
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        isPresentingImagePicker = true
                    } label: {
                        Image(systemName: "paperclip")
                    }

                    TextField("Escribe un mensaje…", text: $input, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...5)

                    if inference.isGenerating {
                        Button("Parar") {
                            inference.stop()
                            hideKeyboard()
                        }
                    } else {
                        Button("Enviar") {
                            send()
                            hideKeyboard()
                        }
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedImageData == nil)
                    }
                }

                HStack {
                    Spacer()
                    Button("Ocultar teclado") {
                        hideKeyboard()
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .padding()
            .background(.background)
        }
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isPresentingImagePicker) {
            AttachmentPicker { data in
                selectedImageData = data
            }
        }
        .onTapGesture {
            hideKeyboard()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Renombrar") {
                        if session.title == "Nuevo chat" {
                            session.title = "Chat"
                        } else {
                            session.title = "Chat \(Int.random(in: 2...99))"
                        }
                        session.updatedAt = Date()
                    }
                    Button("Limpiar contexto") {
                        session.messages.removeAll()
                        session.updatedAt = Date()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    /// Construye el mensaje del usuario, arma el historial y dispara la generación.
    ///
    /// El streaming se refleja en UI con `inference.streamingText`; al finalizar,
    /// se inserta un `ChatMessage` del asistente en la sesión.
    private func send() {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.isEmpty && selectedImageData == nil { return }

        input = ""

        let userMsg = ChatMessage(
            role: .user,
            text: prompt,
            attachmentKind: selectedImageData != nil ? "image" : nil,
            attachmentData: selectedImageData
        )
        userMsg.session = session
        session.messages.append(userMsg)
        session.updatedAt = Date()
        if session.title == "Nuevo chat", !prompt.isEmpty {
            session.title = String(prompt.prefix(32))
        }
        selectedImageData = nil

        let systemPrompt = "Eres un asistente útil."
        let history = session.messages
            .sorted(by: { $0.createdAt < $1.createdAt })
            .dropLast()
            .compactMap { msg -> (ChatRole, String)? in
                guard msg.role == .user || msg.role == .assistant else { return nil }
                return (msg.role, msg.text)
            }

        inference.startGenerateStreaming(prompt: prompt, systemPrompt: systemPrompt, history: Array(history)) { result in
            Task { @MainActor in
                switch result {
                case let .success(text):
                    let assistant = ChatMessage(role: .assistant, text: text)
                    assistant.session = session
                    session.messages.append(assistant)
                    session.updatedAt = Date()
                case let .failure(error):
                    logs.error("Error generando", details: error)
                }
                try? modelContext.save()
            }
        }
    }

    /// Desplaza el scroll al último mensaje o al indicador de streaming.
    private func scrollToBottom(proxy: ScrollViewProxy) {
        if let lastId = session.messages.sorted(by: { $0.createdAt < $1.createdAt }).last?.id {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(lastId, anchor: .bottom)
            }
        } else if inference.isGenerating {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("streaming", anchor: .bottom)
            }
        }
    }
}

/// Burbuja de chat para un `ChatMessage`.
///
/// - Muestra adjunto de imagen si existe.
/// - Habilita selección de texto para copiar/pegar logs o respuestas largas.
struct ChatBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .assistant {
                bubble
                Spacer(minLength: 40)
            } else {
                Spacer(minLength: 40)
                bubble
            }
        }
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            if message.attachmentKind == "image", let data = message.attachmentData, let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }

            if message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                Text(.init(message.text))
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .background(background)
        .foregroundStyle(foreground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var background: some ShapeStyle {
        switch message.role {
        case .assistant: AnyShapeStyle(.thinMaterial)
        case .user: AnyShapeStyle(Color.accentColor.opacity(0.85))
        case .system: AnyShapeStyle(Color.gray.opacity(0.2))
        }
    }

    private var foreground: some ShapeStyle {
        message.role == .user ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.primary)
    }
}

/// Burbuja temporal usada durante streaming (sin persistir en SwiftData).
struct ChatBubblePreview: View {
    let role: ChatRole
    let text: String

    var body: some View {
        HStack {
            if role == .assistant {
                bubble
                Spacer(minLength: 40)
            } else {
                Spacer(minLength: 40)
                bubble
            }
        }
    }

    private var bubble: some View {
        Text(.init(text))
            .textSelection(.enabled)
            .padding(12)
            .background(.thinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Selector simple de adjuntos (Fotos) que devuelve la imagen como `Data`.
///
/// Nota: se usan permisos de Fotos vía `Info.plist` (ver claves `NSPhotoLibraryUsageDescription`).
struct AttachmentPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: PhotosPickerItem?
    let onPick: (Data?) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                PhotosPicker(selection: $selection, matching: .images) {
                    Label("Elegir imagen", systemImage: "photo")
                }
            }
            .padding()
            .navigationTitle("Adjunto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
        .onChange(of: selection) { _, newValue in
            guard let newValue else { return }
            Task {
                let data = try? await newValue.loadTransferable(type: Data.self)
                await MainActor.run {
                    onPick(data)
                    dismiss()
                }
            }
        }
    }
}

/// Gestión de modelos locales (GGUF) y catálogo de descarga (URL + Hugging Face).
///
/// Flujo principal:
/// - Descargar por URL directa a `Documents/Models` (controlado por `LocalModelStore`).
/// - Buscar repos en Hugging Face y navegar al detalle para descargar archivos GGUF.
/// - Recibir archivos por Finder (File Sharing) y moverlos a `Documents/Models`.
struct ModelsView: View {
    @Environment(LocalModelStore.self) private var modelStore
    @Environment(AppLogStore.self) private var logs
    @Environment(AppSettings.self) private var settings

    @State private var isImporterPresented = false
    @State private var downloadURLText = ""
    @State private var downloadFileNameText = ""
    @State private var downloadTask: Task<Void, Never>?

    @State private var hfPreset: HFCatalogPreset = .custom
    @State private var hfSearchText = ""
    @State private var hfTask: HFTaskFilter = .all
    @State private var hfSort: HFSort = .trending
    @State private var hfOnlyGGUF = true
    @State private var hfModels: [HFModelSummary] = []
    @State private var hfIsLoading = false
    @State private var hfErrorMessage: String?
    @State private var hfFetchTask: Task<Void, Never>?

    var body: some View {
        List {
            Section("Modelo activo") {
                if let selected = modelStore.selectedModelURL {
                    Text(selected.lastPathComponent)
                } else {
                    Text("Ninguno")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Descargar modelo") {
                TextField("URL (https)", text: $downloadURLText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: downloadURLText) { _, _ in
                        modelStore.clearDownloadMessage()
                    }

                TextField("Nombre de archivo (opcional)", text: $downloadFileNameText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: downloadFileNameText) { _, _ in
                        modelStore.clearDownloadMessage()
                    }

                switch modelStore.downloadState {
                case let .failed(message):
                    Text(message)
                        .foregroundStyle(.red)
                case let .downloading(fileName, receivedBytes, expectedBytes):
                    VStack(alignment: .leading, spacing: 8) {
                        Text(fileName)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        if let progress = modelStore.downloadProgress {
                            ProgressView(value: progress)
                            Text("\(byteCount(receivedBytes)) / \(expectedBytes.map(byteCount) ?? "—")")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            ProgressView()
                            Text(byteCount(receivedBytes))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                        Button(role: .destructive) {
                            downloadTask?.cancel()
                            downloadTask = nil
                        } label: {
                            Text("Cancelar descarga")
                        }
                    }
                case .idle:
                    Button {
                        startDownload()
                    } label: {
                        Text("Descargar")
                    }
                    .disabled(downloadURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || modelStore.isDownloading)
                }
            }

            Section("Hugging Face") {
                NavigationLink {
                    ModelHelpView { action in
                        switch action {
                        case let .applyPreset(preset):
                            hfPreset = preset
                            applyCatalogPreset(preset)
                            fetchHuggingFaceModels()
                        case let .applySearch(text, task, sort, onlyGGUF):
                            hfPreset = .custom
                            hfSearchText = text
                            hfTask = task
                            hfSort = sort
                            hfOnlyGGUF = onlyGGUF
                            fetchHuggingFaceModels()
                        }
                    }
                } label: {
                    Label("Ayuda para elegir modelos", systemImage: "questionmark.circle")
                }

                Picker("Catálogo", selection: $hfPreset) {
                    ForEach(HFCatalogPreset.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .onChange(of: hfPreset) { _, newValue in
                    applyCatalogPreset(newValue)
                    if newValue != .custom {
                        fetchHuggingFaceModels()
                    }
                }

                TextField("Buscar (ej: llama, mistral, qwen)", text: $hfSearchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Picker("Tipo", selection: $hfTask) {
                    ForEach(HFTaskFilter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }

                Toggle("Solo GGUF", isOn: $hfOnlyGGUF)

                Picker("Ordenar por", selection: $hfSort) {
                    ForEach(HFSort.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }

                Button {
                    fetchHuggingFaceModels()
                } label: {
                    if hfIsLoading {
                        HStack {
                            ProgressView()
                            Text("Buscando…")
                        }
                    } else {
                        Text("Buscar")
                    }
                }
                .disabled(hfIsLoading)

                if let message = hfErrorMessage {
                    Text(message)
                        .foregroundStyle(.red)
                }

                if !hfModels.isEmpty {
                    ForEach(hfModels) { model in
                        NavigationLink {
                            HuggingFaceModelDetailView(modelId: model.modelId)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(model.modelId)
                                    .lineLimit(1)
                                HStack(spacing: 12) {
                                    if let pipeline = model.pipelineTag, !pipeline.isEmpty {
                                        Text(pipeline)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let downloads = model.downloads {
                                        Text("↓ \(downloads)")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let likes = model.likes {
                                        Text("★ \(likes)")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if !modelStore.finderModels.isEmpty {
                Section("En Finder (Documents)") {
                    Button("Mover todo a Models") {
                        do {
                            for model in modelStore.finderModels {
                                try modelStore.moveFinderModelToModels(model)
                            }
                            logs.info("Modelos movidos", details: "Se movieron \(modelStore.finderModels.count) archivos .gguf")
                        } catch {
                            logs.error("No se pudieron mover los modelos", details: error)
                        }
                    }

                    ForEach(modelStore.finderModels) { model in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(model.fileName)
                                    .lineLimit(1)
                                Text(byteCount(model.fileSizeBytes))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                do {
                                    try modelStore.moveFinderModelToModels(model)
                                    logs.info("Modelo movido a Models", details: model.fileName)
                                } catch {
                                    logs.error("No se pudo mover el modelo", details: error)
                                }
                            } label: {
                                Text("Mover")
                            }
                            Button(role: .destructive) {
                                do {
                                    try modelStore.deleteFinderModel(model)
                                    logs.info("Borrado", details: model.fileName)
                                } catch {
                                    logs.error("No se pudo borrar", details: error)
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                }
            }

            Section("Modelos locales") {
                if modelStore.models.isEmpty {
                    Text("Importa un modelo (GGUF) para usar inferencia local.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(modelStore.models) { model in
                        Button {
                            modelStore.selectedModelURL = model.fileURL
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(model.fileName)
                                        .lineLimit(1)
                                    Text(byteCount(model.fileSizeBytes))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if modelStore.selectedModelURL?.standardizedFileURL == model.fileURL.standardizedFileURL {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                do {
                                    try modelStore.delete(model)
                                    logs.info("Modelo borrado", details: model.fileName)
                                } catch {
                                    logs.error("No se pudo borrar el modelo", details: error)
                                }
                            } label: {
                                Label("Borrar", systemImage: "trash")
                            }
                        }
                    }
                    .onDelete(perform: delete)
                }
            }
        }
        .navigationTitle("Modelos")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isImporterPresented = true
                } label: {
                    Label("Importar", systemImage: "square.and.arrow.down")
                }
            }
        }
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                guard let url = urls.first else { return }
                do {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer {
                        if scoped { url.stopAccessingSecurityScopedResource() }
                    }
                    try modelStore.importModel(from: url)
                    logs.info("Modelo importado", details: url.lastPathComponent)
                } catch {
                    logs.error("No se pudo importar el modelo", details: error)
                }
            case let .failure(error):
                logs.error("Import cancelado", details: error)
            }
        }
        .onDisappear {
            downloadTask?.cancel()
            downloadTask = nil
            hfFetchTask?.cancel()
            hfFetchTask = nil
        }
    }

    private func startDownload() {
        let raw = downloadURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw) else {
            logs.error("URL inválida", details: raw)
            return
        }

        let preferred = downloadFileNameText.trimmingCharacters(in: .whitespacesAndNewlines)
        downloadTask?.cancel()
        downloadTask = Task {
            await modelStore.downloadModel(from: url, preferredFileName: preferred.isEmpty ? nil : preferred, bearerToken: nil, logs: logs)
        }
    }

    private func applyCatalogPreset(_ preset: HFCatalogPreset) {
        switch preset {
        case .custom:
            break
        case .llmRecommended:
            hfSearchText = ""
            hfTask = .textGeneration
            hfOnlyGGUF = true
            hfSort = .trending
        case .stableDiffusion:
            hfSearchText = "stable diffusion"
            hfTask = .textToImage
            hfOnlyGGUF = false
            hfSort = .trending
        case .lora:
            hfSearchText = "lora"
            hfTask = .all
            hfOnlyGGUF = false
            hfSort = .trending
        case .topDownloads7B:
            hfSearchText = "7B"
            hfTask = .textGeneration
            hfOnlyGGUF = true
            hfSort = .downloads
        case .modelsForiPhone:
            hfSearchText = "3B"
            hfTask = .textGeneration
            hfOnlyGGUF = true
            hfSort = .downloads
        }
    }

    private func fetchHuggingFaceModels() {
        hfFetchTask?.cancel()
        hfIsLoading = true
        hfErrorMessage = nil
        let search = hfSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = hfTask
        let sort = hfSort
        let onlyGGUF = hfOnlyGGUF
        let token = settings.getHuggingFaceToken()

        hfFetchTask = Task {
            do {
                let models = try await HuggingFaceAPI.searchModels(
                    search: search.isEmpty ? nil : search,
                    pipelineTag: task.pipelineTag,
                    onlyGGUF: onlyGGUF,
                    sort: sort,
                    token: token.isEmpty ? nil : token
                )
                await MainActor.run {
                    hfModels = models
                    hfIsLoading = false
                }
            } catch {
                await MainActor.run {
                    hfModels = []
                    hfErrorMessage = error.localizedDescription
                    hfIsLoading = false
                }
                logs.error("Error cargando modelos de Hugging Face", details: error)
            }
        }
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            let model = modelStore.models[index]
            do {
                try modelStore.delete(model)
            } catch {
                logs.error("No se pudo borrar el modelo", details: error)
            }
        }
    }
}

/// Estudio de generación de imagen con Stable Diffusion vía Core ML.
///
/// Conceptos:
/// - Un “paquete” es una carpeta con modelos Core ML compilados (`*.mlmodelc`) + tokenizer.
/// - Un “archivo” es típicamente un `.zip` con esos recursos; se instala descomprimiendo
///   y normalizando nombres/estructura (lo hace `StableDiffusionStore`).
struct ImageStudioView: View {
    @Environment(StableDiffusionStore.self) private var stableDiffusion
    @Environment(AppLogStore.self) private var logs

    @State private var isImporterPresented = false
    @State private var isSharePresented = false
    @State private var shareImage: UIImage?
    @State private var prompt = ""
    @State private var negativePrompt = ""
    @State private var stepCount = 28
    @State private var guidanceScale: Float = 7.5
    @State private var seed: UInt32 = UInt32.random(in: 0...UInt32.max)
    @State private var targetSize: Float32 = 1024
    @State private var scheduler: StableDiffusionSchedulerChoice = .dpmSolver

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                packCard
                generateCard
                outputCard
            }
            .padding()
        }
        .navigationTitle("Imagen")
        .onTapGesture {
            hideKeyboard()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    ModelHelpView()
                } label: {
                    Image(systemName: "questionmark.circle")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isImporterPresented = true
                } label: {
                    Label("Importar", systemImage: "square.and.arrow.down")
                }
            }
        }
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: [.folder, .zip],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                guard let url = urls.first else { return }
                do {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if url.pathExtension.lowercased() == "zip" {
                        Task { await stableDiffusion.importArchive(from: url, logs: logs) }
                    } else {
                        try stableDiffusion.importPack(from: url)
                        logs.info("Paquete importado", details: url.lastPathComponent)
                    }
                } catch {
                    logs.error("No se pudo importar el paquete", details: error)
                }
            case let .failure(error):
                logs.error("Import cancelado", details: error)
            }
        }
        .onAppear {
            stableDiffusion.refresh()
        }
        .sheet(isPresented: $isSharePresented) {
            if let shareImage {
                ShareSheet(items: [shareImage])
            }
        }
    }

    private var packCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Stable Diffusion (Core ML)")
                    .font(.headline)
                Spacer()
                Button("Refrescar") {
                    stableDiffusion.refresh()
                }
            }

            if !stableDiffusion.archives.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Archivos detectados (.zip)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ForEach(stableDiffusion.archives) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.fileName)
                                    .lineLimit(1)
                                Text(byteCount(item.fileSizeBytes))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Instalar") {
                                Task { await stableDiffusion.importArchive(from: item.url, logs: logs) }
                            }
                            Button(role: .destructive) {
                                do {
                                    try stableDiffusion.deleteArchive(item)
                                    logs.info("Archivo borrado", details: item.fileName)
                                } catch {
                                    logs.error("No se pudo borrar el archivo", details: error)
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                    Text("Toca Instalar para descomprimir y dejar el paquete listo. El .zip se elimina al terminar.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if stableDiffusion.packs.isEmpty {
                Text("Importa un paquete de recursos (carpeta) con modelos compilados y tokenizer.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Paquete activo")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Picker("Paquete", selection: selectedPackBinding) {
                        Text("Ninguno").tag(Optional<URL>.none)
                        ForEach(stableDiffusion.packs) { pack in
                            Text(pack.name).tag(Optional(pack.url))
                        }
                    }

                    if let active = stableDiffusion.selectedPackURL {
                        Text(active.lastPathComponent)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(stableDiffusion.packs) { pack in
                        HStack {
                            Text(pack.name)
                                .lineLimit(1)
                            Spacer()
                            if stableDiffusion.selectedPackURL?.standardizedFileURL == pack.url.standardizedFileURL {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.tint)
                            }
                            Button(role: .destructive) {
                                do {
                                    try stableDiffusion.deletePack(pack)
                                    logs.info("Paquete borrado", details: pack.name)
                                } catch {
                                    logs.error("No se pudo borrar el paquete", details: error)
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding()
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var generateCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Generación")
                .font(.headline)

            TextField("Prompt", text: $prompt, axis: .vertical)
                .lineLimit(2...6)
                .textInputAutocapitalization(.sentences)

            TextField("Negative prompt (opcional)", text: $negativePrompt, axis: .vertical)
                .lineLimit(1...4)
                .textInputAutocapitalization(.sentences)

            HStack {
                Spacer()
                Button("Ocultar teclado") {
                    hideKeyboard()
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }

            Picker("Scheduler", selection: $scheduler) {
                ForEach(StableDiffusionSchedulerChoice.allCases) { item in
                    Text(item.title).tag(item)
                }
            }

            Picker("Compute units", selection: computeUnitsBinding) {
                ForEach(StableDiffusionComputeUnitsChoice.allCases) { item in
                    Text(item.title).tag(item)
                }
            }

            Toggle("Reduce memoria", isOn: reduceMemoryBinding)
            Toggle("Desactivar safety", isOn: disableSafetyBinding)

            Stepper("Steps: \(stepCount)", value: $stepCount, in: 1...80)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Guidance: \(guidanceScale, specifier: "%.1f")")
                    Spacer()
                }
                Slider(value: $guidanceScale, in: 0...15, step: 0.5)
            }

            Picker("Tamaño", selection: $targetSize) {
                Text("512").tag(Float32(512))
                Text("768").tag(Float32(768))
                Text("1024").tag(Float32(1024))
            }

            HStack {
                Text("Seed")
                Spacer()
                Text("\(seed)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button("Random") {
                    seed = UInt32.random(in: 0...UInt32.max)
                }
                Button {
                    hideKeyboard()
                    stableDiffusion.generate(
                        prompt: prompt,
                        negativePrompt: negativePrompt,
                        stepCount: stepCount,
                        guidanceScale: guidanceScale,
                        seed: seed,
                        targetSize: targetSize,
                        scheduler: scheduler,
                        logs: logs
                    )
                } label: {
                    switch stableDiffusion.generationState {
                    case .idle:
                        Text("Generar")
                    case let .generating(step, stepCount):
                        HStack {
                            ProgressView(value: Double(step), total: Double(stepCount))
                            Text("Generando…")
                        }
                    case .failed:
                        Text("Reintentar")
                    }
                }
                .disabled(isGenerateDisabled)
            }

            if case let .failed(message) = stableDiffusion.generationState {
                Text(message)
                    .foregroundStyle(.red)
            }
        }
        .padding()
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var outputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Salida")
                .font(.headline)
            if let image = stableDiffusion.outputImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                HStack(spacing: 12) {
                    Button("Guardar") {
                        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                        logs.info("Imagen guardada", details: "Fotos")
                    }
                    Button("Compartir") {
                        shareImage = image
                        isSharePresented = true
                    }
                }
            } else {
                Text("Aún no hay imagen.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var selectedPackBinding: Binding<URL?> {
        Binding {
            stableDiffusion.selectedPackURL
        } set: { newValue in
            stableDiffusion.selectedPackURL = newValue
        }
    }

    private var reduceMemoryBinding: Binding<Bool> {
        Binding { stableDiffusion.reduceMemory } set: { stableDiffusion.reduceMemory = $0 }
    }

    private var disableSafetyBinding: Binding<Bool> {
        Binding { stableDiffusion.disableSafety } set: { stableDiffusion.disableSafety = $0 }
    }

    private var computeUnitsBinding: Binding<StableDiffusionComputeUnitsChoice> {
        Binding {
            StableDiffusionComputeUnitsChoice(units: stableDiffusion.computeUnits) ?? .cpuAndNeuralEngine
        } set: { choice in
            stableDiffusion.computeUnits = choice.units
        }
    }

    private var isGenerateDisabled: Bool {
        switch stableDiffusion.generationState {
        case .generating:
            true
        default:
            stableDiffusion.selectedPackURL == nil || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

/// Puente a `UIActivityViewController` para compartir imágenes/texto.
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// Selector de `MLComputeUnits` con títulos amigables.
///
/// Se expone como enum porque `MLComputeUnits` no es `CaseIterable`/`Identifiable` y
/// es más cómodo de usar en `Picker`.
private enum StableDiffusionComputeUnitsChoice: String, CaseIterable, Identifiable {
    case all
    case cpuOnly
    case cpuAndGPU
    case cpuAndNeuralEngine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .cpuOnly: "CPU"
        case .cpuAndGPU: "CPU+GPU"
        case .cpuAndNeuralEngine: "CPU+NE"
        }
    }

    var units: MLComputeUnits {
        switch self {
        case .all: .all
        case .cpuOnly: .cpuOnly
        case .cpuAndGPU: .cpuAndGPU
        case .cpuAndNeuralEngine: .cpuAndNeuralEngine
        }
    }

    init?(units: MLComputeUnits) {
        switch units {
        case .all: self = .all
        case .cpuOnly: self = .cpuOnly
        case .cpuAndGPU: self = .cpuAndGPU
        case .cpuAndNeuralEngine: self = .cpuAndNeuralEngine
        @unknown default:
            return nil
        }
    }
}

/// Vista de ayuda contextual (catálogo Hugging Face y requisitos de modelos).
///
/// Si se inyecta `onAction`, la vista también actúa como “atajos” que aplican filtros
/// de búsqueda/presets desde otras pantallas.
private struct ModelHelpView: View {
    enum Action {
        case applyPreset(HFCatalogPreset)
        case applySearch(text: String, task: HFTaskFilter, sort: HFSort, onlyGGUF: Bool)
    }

    @Environment(\.dismiss) private var dismiss
    let onAction: ((Action) -> Void)?

    init(onAction: ((Action) -> Void)? = nil) {
        self.onAction = onAction
    }

    var body: some View {
        List {
            if onAction != nil {
                Section("Accesos rápidos (Hugging Face)") {
                    Button("LLM recomendados (GGUF)") {
                        onAction?(.applyPreset(.llmRecommended))
                        dismiss()
                    }
                    Button("Top descargados 7B (GGUF)") {
                        onAction?(.applyPreset(.topDownloads7B))
                        dismiss()
                    }
                    Button("Modelos para iPhone (GGUF)") {
                        onAction?(.applyPreset(.modelsForiPhone))
                        dismiss()
                    }
                    Button("Stable Diffusion (Core ML)") {
                        onAction?(.applySearch(text: "coreml stable diffusion", task: .textToImage, sort: .downloads, onlyGGUF: false))
                        dismiss()
                    }
                    Button("LoRA (Stable Diffusion)") {
                        onAction?(.applySearch(text: "lora stable diffusion", task: .all, sort: .downloads, onlyGGUF: false))
                        dismiss()
                    }
                }
            }

            Section("Chat local (GGUF)") {
                Text("Qué necesitas: 1 archivo .gguf en el iPhone (se guarda en Documents/Models).")
                Text("Recomendado para iPhone 15+: modelos 3B–7B con quant Q4/Q5. Los 8B pueden funcionar, pero consumen más RAM y batería.")
                Text("Cómo elegir: busca nombres con Instruct y archivos tipo Q4_K_M (balance) o Q5_K_M (más calidad, más pesado).")
                Text("Pasos: Modelos → Hugging Face → busca → entra al repo → Archivos GGUF → descargar → selecciona como “Modelo activo” → Chat → escribe.")
            }

            Section("Chat cloud (API)") {
                Text("Útil si quieres más calidad o respuestas largas sin cargar el teléfono. Configura Base URL/Modelo/API key en Ajustes.")
            }

            Section("Imagen (Stable Diffusion Core ML)") {
                Text("No es un archivo único. Necesitas una carpeta de recursos (un “paquete”) con varios archivos Core ML compilados.")
                Text("La carpeta debe contener, como mínimo: TextEncoder.mlmodelc + Unet.mlmodelc (o UnetChunk1/2.mlmodelc) + VAEDecoder.mlmodelc + vocab.json + merges.txt.")
                Text("Opcional pero común: SafetyChecker.mlmodelc y/o VAEEncoder.mlmodelc.")
                Text("Dónde conseguirlos: en Hugging Face busca modelos “Core ML” de Stable Diffusion que incluyan un folder “compiled” o un zip “compiled”.")
                Text("Ejemplos de repos: apple/coreml-stable-diffusion-1-4-palettized, apple/coreml-stable-diffusion-2-1-base, coreml-community/coreml-stable-diffusion-v1-5.")
                Text("Importar: si descargaste un .zip, primero descomprímelo en la app Archivos. Luego ve a Imagen → Importar y selecciona la carpeta que contiene los .mlmodelc y tokenizer.")
                Text("Ajustes recomendados en iPhone: Compute units = CPU+NE, Reduce memoria = ON, Tamaño 512 o 768 para empezar, Steps 20–30, Guidance 6–9.")
                Text("Si falla al cargar: normalmente es porque la carpeta no tiene los archivos esperados, o porque elegiste una variante “original” que no soporta Neural Engine (prueba split_einsum/_v2 o cambia Compute units a CPU+GPU).")
            }

            Section("Si falla el listado de Hugging Face") {
                Text("Revisa que tengas conexión y, si ves HTTP 429/401, prueba a guardar tu token hf_... en Ajustes → Hugging Face. El error mostrado aquí incluye el código HTTP para identificar la causa.")
            }
        }
        .navigationTitle("Ayuda")
    }
}

/// Presets de catálogo para configurar rápidamente búsqueda/filtros.
private enum HFCatalogPreset: String, CaseIterable, Identifiable {
    case custom
    case llmRecommended
    case stableDiffusion
    case lora
    case topDownloads7B
    case modelsForiPhone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .custom: "Personalizado"
        case .llmRecommended: "LLM recomendados"
        case .stableDiffusion: "Stable Diffusion"
        case .lora: "LoRA"
        case .topDownloads7B: "Top descargados 7B"
        case .modelsForiPhone: "Modelos para iPhone"
        }
    }
}

/// Filtro de tipo de modelo (pipeline) en Hugging Face.
private enum HFTaskFilter: String, CaseIterable, Identifiable {
    case all
    case textGeneration
    case textToImage
    case imageToImage
    case imageClassification
    case embeddings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "Todos"
        case .textGeneration: "Texto (LLM)"
        case .textToImage: "Texto → Imagen"
        case .imageToImage: "Imagen → Imagen"
        case .imageClassification: "Clasificación de imagen"
        case .embeddings: "Embeddings"
        }
    }

    var pipelineTag: String? {
        switch self {
        case .all: nil
        case .textGeneration: "text-generation"
        case .textToImage: "text-to-image"
        case .imageToImage: "image-to-image"
        case .imageClassification: "image-classification"
        case .embeddings: "feature-extraction"
        }
    }
}

/// Criterio de ordenamiento para el endpoint `/api/models` de Hugging Face.
private enum HFSort: String, CaseIterable, Identifiable {
    case trending
    case downloads
    case lastModified
    case upvotes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .trending: "Tendencia"
        case .downloads: "Descargas"
        case .lastModified: "Actualizado"
        case .upvotes: "Upvotes"
        }
    }

    var queryValue: String? {
        switch self {
        case .trending:
            nil
        case .downloads:
            "downloads"
        case .lastModified:
            "lastModified"
        case .upvotes:
            "likes"
        }
    }
}

/// Resumen de modelo retornado por `/api/models`.
private struct HFModelSummary: Identifiable, Decodable, Hashable {
    let modelId: String
    let pipelineTag: String?
    let downloads: Int?
    let likes: Int?

    var id: String { modelId }

    enum CodingKeys: String, CodingKey {
        case modelId
        case pipelineTag = "pipeline_tag"
        case downloads
        case likes
    }
}

/// Detalle de un modelo retornado por `/api/models/{id}`.
///
/// Importante: algunos `siblings` no incluyen tamaño; se completa vía petición `HEAD`
/// cuando es posible para mostrar el peso del archivo antes de descargar.
private struct HFModelInfo: Decodable, Hashable {
    struct Sibling: Decodable, Hashable {
        let rfilename: String
        let size: Int64?
    }

    let modelId: String
    let pipelineTag: String?
    let downloads: Int?
    let likes: Int?
    let siblings: [Sibling]?

    enum CodingKeys: String, CodingKey {
        case modelId
        case pipelineTag = "pipeline_tag"
        case downloads
        case likes
        case siblings
    }
}

/// Cliente mínimo para Hugging Face (sin SDK).
///
/// Se mantiene deliberadamente pequeño:
/// - Búsqueda de repositorios.
/// - Lectura de detalles (lista de archivos).
/// - Resolución de URL “resolve/main” para descargas directas.
private enum HuggingFaceAPI {
    static func searchModels(search: String?, pipelineTag: String?, onlyGGUF: Bool, sort: HFSort, token: String?) async throws -> [HFModelSummary] {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "huggingface.co"
        components.path = "/api/models"

        var items: [URLQueryItem] = []
        items.append(URLQueryItem(name: "limit", value: "30"))
        if let sortValue = sort.queryValue {
            items.append(URLQueryItem(name: "direction", value: "-1"))
            items.append(URLQueryItem(name: "sort", value: sortValue))
        }

        if let search, !search.isEmpty {
            items.append(URLQueryItem(name: "search", value: search))
        }
        if let pipelineTag, !pipelineTag.isEmpty {
            items.append(URLQueryItem(name: "pipeline_tag", value: pipelineTag))
        }
        if onlyGGUF {
            items.append(URLQueryItem(name: "filter", value: "gguf"))
        }

        components.queryItems = items
        guard let url = components.url else { throw URLError(.badURL) }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("LocalLLM/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let data = try await fetchData(request: request)
        do {
            return try JSONDecoder().decode([HFModelSummary].self, from: data)
        } catch {
            throw HFAPIError.decodeFailed(preview: String(data: data.prefix(1200), encoding: .utf8))
        }
    }

    static func modelInfo(modelId: String, token: String?) async throws -> HFModelInfo {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "huggingface.co"
        components.path = "/api/models/\(modelId)"
        guard let url = components.url else { throw URLError(.badURL) }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("LocalLLM/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let data = try await fetchData(request: request)
        do {
            return try JSONDecoder().decode(HFModelInfo.self, from: data)
        } catch {
            throw HFAPIError.decodeFailed(preview: String(data: data.prefix(1200), encoding: .utf8))
        }
    }

    static func resolveURL(modelId: String, filePath: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "huggingface.co"

        let modelParts = modelId.split(separator: "/").map { String($0) }
        let fileParts = filePath.split(separator: "/").map { String($0) }

        var path = ""
        for part in modelParts {
            guard let encoded = part.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
            path += "/\(encoded)"
        }
        path += "/resolve/main"
        for part in fileParts {
            guard let encoded = part.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
            path += "/\(encoded)"
        }

        components.path = path
        return components.url
    }

    static func contentLength(url: URL, token: String?) async throws -> Int64? {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 30
        request.setValue("LocalLLM/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HFAPIError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw HFAPIError.httpError(status: http.statusCode, body: nil)
        }
        if let raw = http.value(forHTTPHeaderField: "Content-Length"), let value = Int64(raw) {
            return value
        }
        return nil
    }

    private static func fetchData(request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HFAPIError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data.prefix(2000), encoding: .utf8)
            throw HFAPIError.httpError(status: http.statusCode, body: body)
        }
        return data
    }
}

/// Errores de red/decodificación para presentar al usuario.
private enum HFAPIError: LocalizedError {
    case invalidResponse
    case httpError(status: Int, body: String?)
    case decodeFailed(preview: String?)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "Respuesta inválida desde Hugging Face."
        case let .httpError(status, body):
            if let body, !body.isEmpty { "HTTP \(status): \(body)" }
            else { "HTTP \(status)" }
        case let .decodeFailed(preview):
            if let preview, !preview.isEmpty { "No se pudo interpretar la respuesta: \(preview)" }
            else { "No se pudo interpretar la respuesta de Hugging Face." }
        }
    }
}

/// Detalle de un repositorio de Hugging Face con acciones de descarga.
///
/// - Si hay archivos `.gguf`, se muestran como “Chat local”.
/// - Si no hay `.gguf`, se asume que el repo puede ser de imagen (Core ML) y se buscan
///   archivos de tipo `.zip`/`.tar.gz` para instalar paquetes de Stable Diffusion.
private struct HuggingFaceModelDetailView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppLogStore.self) private var logs
    @Environment(LocalModelStore.self) private var modelStore
    @Environment(StableDiffusionStore.self) private var stableDiffusion

    let modelId: String

    @State private var info: HFModelInfo?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var fileSizeOverrides: [String: Int64] = [:]
    @State private var stableDownloadTask: Task<Void, Never>?

    var body: some View {
        List {
            Section("Modelo") {
                Text(modelId)
                    .textSelection(.enabled)

                if let info {
                    if let pipeline = info.pipelineTag, !pipeline.isEmpty {
                        LabeledContent("Tipo", value: pipeline)
                    }
                    if let downloads = info.downloads {
                        LabeledContent("Descargas", value: "\(downloads)")
                    }
                    if let likes = info.likes {
                        LabeledContent("Likes", value: "\(likes)")
                    }
                }
            }

            Section("Archivos") {
                if isLoading {
                    ProgressView()
                } else if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                } else {
                    let siblings = info?.siblings ?? []
                    let ggufs = siblings.filter { $0.rfilename.lowercased().hasSuffix(".gguf") }
                    let archives = siblings.filter { isStableDiffusionArchive($0.rfilename) }

                    if !ggufs.isEmpty {
                        Section("GGUF (Chat local)") {
                            ForEach(ggufs, id: \.rfilename) { file in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Text(file.rfilename)
                                            .lineLimit(2)
                                            .textSelection(.enabled)
                                        Spacer(minLength: 8)
                                        if let size = resolvedSize(for: file) {
                                            Text(byteCount(size))
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Text("—")
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    Button {
                                        downloadGGUF(file: file)
                                    } label: {
                                        Text("Descargar")
                                    }
                                    .disabled(modelStore.isDownloading)
                                }
                            }
                        }
                    }

                    if ggufs.isEmpty {
                        Section("Stable Diffusion (Core ML)") {
                            Text("Este repo no tiene .gguf porque es para imágenes. Para usarlo en Imagen necesitas un paquete Core ML (normalmente un .zip “compiled”).")
                                .foregroundStyle(.secondary)

                            if !archives.isEmpty {
                                ForEach(sortedArchives(archives), id: \.rfilename) { file in
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                                            Text(file.rfilename)
                                                .lineLimit(2)
                                                .textSelection(.enabled)
                                            Spacer(minLength: 8)
                                            if let size = resolvedSize(for: file) {
                                                Text(byteCount(size))
                                                    .font(.footnote)
                                                    .foregroundStyle(.secondary)
                                            } else {
                                                Text("—")
                                                    .font(.footnote)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }

                                        Button {
                                            downloadStableDiffusionArchive(file: file)
                                        } label: {
                                            switch stableDiffusion.downloadState {
                                            case let .downloading(fileName, received, expected):
                                                if fileName == (file.rfilename as NSString).lastPathComponent {
                                                    HStack {
                                                        ProgressView(value: progressValue(received: received, expected: expected))
                                                        Text("Descargando…")
                                                    }
                                                } else {
                                                    Text("Descargar paquete")
                                                }
                                            default:
                                                Text("Descargar paquete")
                                            }
                                        }
                                        .disabled(isStableDownloading)

                                        Text("Después: abre Archivos → LocalLLM → StableDiffusion → Downloads, descomprime el .zip y en la app ve a Imagen → Importar (elige la carpeta descomprimida).")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } else {
                                Text("No se encontraron .zip/.tar.gz. Prueba otro repo que ofrezca “compiled” (por ejemplo apple/coreml-stable-diffusion-1-4-palettized).")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Hugging Face")
        .onAppear {
            load()
        }
        .onDisappear {
            stableDownloadTask?.cancel()
            stableDownloadTask = nil
        }
    }

    private func load() {
        isLoading = true
        errorMessage = nil
        let token = settings.getHuggingFaceToken()
        Task {
            do {
                let info = try await HuggingFaceAPI.modelInfo(modelId: modelId, token: token.isEmpty ? nil : token)
                await MainActor.run {
                    self.info = info
                    self.isLoading = false
                }
                await fetchMissingSizes(info: info, token: token.isEmpty ? nil : token)
            } catch {
                await MainActor.run {
                    self.info = nil
                    self.errorMessage = error.localizedDescription
                    self.isLoading = false
                }
                logs.error("Error cargando detalle HF", details: error)
            }
        }
    }

    private func resolvedSize(for file: HFModelInfo.Sibling) -> Int64? {
        if let size = file.size { return size }
        return fileSizeOverrides[file.rfilename]
    }

    private func fetchMissingSizes(info: HFModelInfo, token: String?) async {
        let candidates = (info.siblings ?? []).filter { $0.rfilename.lowercased().hasSuffix(".gguf") || isStableDiffusionArchive($0.rfilename) }
        let missing = candidates.filter { $0.size == nil && fileSizeOverrides[$0.rfilename] == nil }
        guard !missing.isEmpty else { return }

        let urls: [(String, URL)] = missing.compactMap { file in
            guard let url = HuggingFaceAPI.resolveURL(modelId: modelId, filePath: file.rfilename) else { return nil }
            return (file.rfilename, url)
        }
        guard !urls.isEmpty else { return }

        do {
            var collected: [String: Int64] = [:]
            try await withThrowingTaskGroup(of: (String, Int64?).self) { group in
                let maxConcurrent = 4
                var index = 0

                func enqueueNext() {
                    guard index < urls.count else { return }
                    let (name, url) = urls[index]
                    index += 1
                    group.addTask {
                        let length = try? await HuggingFaceAPI.contentLength(url: url, token: token)
                        return (name, length)
                    }
                }

                for _ in 0..<min(maxConcurrent, urls.count) { enqueueNext() }

                while let (name, length) = try await group.next() {
                    if let length {
                        collected[name] = length
                    }
                    enqueueNext()
                }
            }

            if !collected.isEmpty {
                await MainActor.run {
                    for (k, v) in collected {
                        fileSizeOverrides[k] = v
                    }
                }
            }
        } catch {
            logs.warning("No se pudieron obtener tamaños por HEAD", details: error)
        }
    }

    private var isStableDownloading: Bool {
        if case .downloading = stableDiffusion.downloadState { return true }
        return false
    }

    private func progressValue(received: Int64, expected: Int64?) -> Double? {
        guard let expected, expected > 0 else { return nil }
        return min(1.0, Double(received) / Double(expected))
    }

    private func isStableDiffusionArchive(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasSuffix(".zip") { return true }
        if lower.hasSuffix(".tar.gz") { return true }
        if lower.hasSuffix(".tgz") { return true }
        return false
    }

    private func sortedArchives(_ files: [HFModelInfo.Sibling]) -> [HFModelInfo.Sibling] {
        files.sorted { a, b in
            let aName = a.rfilename.lowercased()
            let bName = b.rfilename.lowercased()
            let aScore = (aName.contains("compiled") ? 0 : 1, aName.contains("palett") ? 0 : 1, aName.count)
            let bScore = (bName.contains("compiled") ? 0 : 1, bName.contains("palett") ? 0 : 1, bName.count)
            return aScore < bScore
        }
    }

    private func downloadGGUF(file: HFModelInfo.Sibling) {
        guard let url = HuggingFaceAPI.resolveURL(modelId: modelId, filePath: file.rfilename) else {
            logs.error("URL inválida", details: "\(modelId) / \(file.rfilename)")
            return
        }

        let token = settings.getHuggingFaceToken()
        let fileName = (file.rfilename as NSString).lastPathComponent
        Task {
            await modelStore.downloadModel(from: url, preferredFileName: fileName, bearerToken: token.isEmpty ? nil : token, logs: logs)
        }
    }

    private func downloadStableDiffusionArchive(file: HFModelInfo.Sibling) {
        guard let url = HuggingFaceAPI.resolveURL(modelId: modelId, filePath: file.rfilename) else {
            logs.error("URL inválida", details: "\(modelId) / \(file.rfilename)")
            return
        }
        let token = settings.getHuggingFaceToken()
        let fileName = (file.rfilename as NSString).lastPathComponent
        stableDownloadTask?.cancel()
        stableDownloadTask = Task {
            await stableDiffusion.downloadArchive(from: url, preferredFileName: fileName, bearerToken: token.isEmpty ? nil : token, logs: logs)
        }
    }
}

/// Configuración y control del servidor local OpenAI-compatible.
///
/// Permite iniciar/detener un servidor HTTP local que expone endpoints básicos y
/// redirige la inferencia a `InferenceService` (local o cloud según ajustes).
struct ServerView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppLogStore.self) private var logs
    @Environment(InferenceService.self) private var inference
    @Environment(LocalOpenAIServer.self) private var server

    @State private var isStarting = false
    @State private var portText: String = ""
    @State private var apiKeyText: String = ""

    var body: some View {
        Form {
            Section("Estado") {
                HStack {
                    Text("Ejecutándose")
                    Spacer()
                    Text(server.isRunning ? "Sí" : "No")
                        .foregroundStyle(server.isRunning ? .green : .secondary)
                }
                if let url = server.localURL {
                    LabeledContent("URL local", value: url)
                }
            }

            Section("Configuración") {
                TextField("Puerto", text: $portText)
                    .keyboardType(.numberPad)
                SecureField("API key (opcional)", text: $apiKeyText)
            }

            Section {
                if server.isRunning {
                    Button(role: .destructive) {
                        server.stop(logs: logs)
                    } label: {
                        Text("Detener servidor")
                    }
                } else {
                    Button {
                        start()
                    } label: {
                        if isStarting { ProgressView() } else { Text("Iniciar servidor") }
                    }
                    .disabled(isStarting)
                }
            }
        }
        .navigationTitle("Servidor")
        .onAppear {
            portText = "\(settings.serverPort)"
            apiKeyText = settings.serverApiKey
        }
    }

    private func start() {
        let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? settings.serverPort
        settings.serverPort = port
        settings.serverApiKey = apiKeyText
        isStarting = true

        Task { @MainActor in
            do {
                try await server.start(port: port, apiKey: apiKeyText, inference: inference, logs: logs)
            } catch {
                logs.error("No se pudo iniciar el servidor", details: error)
            }
            isStarting = false
        }
    }
}

/// Pantalla de ejemplo para tareas persistidas con SwiftData.
///
/// No es parte central del flujo LLM, pero sirve como demostración de `@Model` + `@Query`
/// y de operaciones CRUD simples en una lista.
struct TasksView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \AppTask.createdAt, order: .reverse) private var tasks: [AppTask]

    @State private var newTaskTitle = ""

    var body: some View {
        List {
            Section("Nueva") {
                HStack {
                    TextField("Título…", text: $newTaskTitle)
                    Button("Añadir") {
                        add()
                    }
                    .disabled(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section("Tareas") {
                if tasks.isEmpty {
                    Text("No hay tareas.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tasks) { task in
                        Button {
                            task.isDone.toggle()
                        } label: {
                            HStack {
                                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(task.isDone ? .green : .secondary)
                                Text(task.title)
                                    .strikethrough(task.isDone)
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete(perform: delete)
                }
            }
        }
        .navigationTitle("Tareas")
    }

    private func add() {
        let title = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let task = AppTask(title: title)
        modelContext.insert(task)
        newTaskTitle = ""
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            modelContext.delete(tasks[index])
        }
    }
}

/// Ajustes de la app.
///
/// Se apoya en `AppSettings` para valores persistentes y en Keychain para secretos
/// (API key cloud y token de Hugging Face).
struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppLogStore.self) private var logs

    @State private var apiKeyDraft = ""
    @State private var hfTokenDraft = ""

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section("Apariencia") {
                Picker("Tema", selection: $settings.themeMode) {
                    Text("Sistema").tag(AppSettings.ThemeMode.system)
                    Text("Claro").tag(AppSettings.ThemeMode.light)
                    Text("Oscuro").tag(AppSettings.ThemeMode.dark)
                }
            }

            Section("Inferencia") {
                Picker("Modo", selection: $settings.inferenceMode) {
                    Text("Local").tag(AppSettings.InferenceMode.local)
                    Text("Cloud").tag(AppSettings.InferenceMode.cloud)
                }

                Stepper("Máx tokens: \(settings.maxTokens)", value: $settings.maxTokens, in: 64...8192, step: 64)
                HStack {
                    Text("Temperatura")
                    Spacer()
                    Text(String(format: "%.2f", settings.temperature))
                        .foregroundStyle(.secondary)
                }
                Slider(value: $settings.temperature, in: 0...2, step: 0.05)
            }

            Section("Inferencia local") {
                Toggle("Auto (recomendado)", isOn: $settings.localAutoTune)

                if !settings.localAutoTune {
                    Stepper("Hilos: \(settings.localThreads == 0 ? "Auto" : "\(settings.localThreads)")", value: $settings.localThreads, in: 2...8, step: 1)
                    Stepper("Contexto: \(settings.localContextSize == 0 ? "Auto" : "\(settings.localContextSize)")", value: $settings.localContextSize, in: 512...8192, step: 512)
                } else {
                    let cores = ProcessInfo.processInfo.activeProcessorCount
                    let memoryGB = Double(ProcessInfo.processInfo.physicalMemory) / 1024.0 / 1024.0 / 1024.0
                    let recommendedThreads = min(6, max(2, cores - 2))
                    let recommendedContext = memoryGB >= 7.0 ? 4096 : 2048
                    Text("Recomendado: \(recommendedThreads) hilos, contexto \(recommendedContext)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Cloud") {
                TextField("Base URL", text: $settings.cloudBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                TextField("Modelo", text: $settings.cloudModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                SecureField("API key", text: $apiKeyDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button("Guardar API key") {
                    do {
                        try settings.setCloudApiKey(apiKeyDraft)
                        logs.info("API key guardada")
                    } catch {
                        logs.error("No se pudo guardar la API key", details: error)
                    }
                }
            }

            Section("Hugging Face") {
                SecureField("Token (hf_...)", text: $hfTokenDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button("Guardar token") {
                    do {
                        try settings.setHuggingFaceToken(hfTokenDraft)
                        logs.info("Token de Hugging Face guardado")
                        hideKeyboard()
                    } catch {
                        logs.error("No se pudo guardar el token", details: error)
                    }
                }
            }

            Section("Finder (cable)") {
                let fileSharing = Bundle.main.object(forInfoDictionaryKey: "UIFileSharingEnabled") as? Bool
                let openInPlace = Bundle.main.object(forInfoDictionaryKey: "LSSupportsOpeningDocumentsInPlace") as? Bool

                LabeledContent("UIFileSharingEnabled", value: fileSharing?.description ?? "nil")
                LabeledContent("Open in place", value: openInPlace?.description ?? "nil")

                Text("Para que aparezca en Finder: instala esta versión en un iPhone real (no Simulator), desconecta/conecta el cable, y abre Finder → tu iPhone → Archivos → LocalLLM.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Button("Crear carpetas de transferencia") {
                    do {
                        try ensureTransferFolders()
                        logs.info("Carpetas creadas", details: "Documents/Models y Documents/StableDiffusion")
                    } catch {
                        logs.error("No se pudieron crear carpetas", details: error)
                    }
                }
            }
        }
        .navigationTitle("Ajustes")
        .onAppear {
            apiKeyDraft = settings.getCloudApiKey()
            hfTokenDraft = settings.getHuggingFaceToken()
        }
    }

    private func ensureTransferFolders() throws {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let models = base.appendingPathComponent("Models", isDirectory: true)
        let sd = base.appendingPathComponent("StableDiffusion", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sd, withIntermediateDirectories: true)
    }
}

/// Visor de logs internos (útil para depurar en dispositivo).
///
/// Incluye acciones para copiar logs importantes al portapapeles y para limpiar el buffer.
struct LogsView: View {
    @Environment(AppLogStore.self) private var logs

    var body: some View {
        List {
            if logs.entries.isEmpty {
                Text("Sin logs.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(logs.entries) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(entry.level.rawValue)
                                .font(.caption)
                                .foregroundStyle(entry.level == .error ? .red : (entry.level == .warning ? .orange : .secondary))
                            Spacer()
                            Text(entry.timestamp, style: .time)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.message)
                        if let details = entry.details, !details.isEmpty {
                            Text(details)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Logs")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Copiar") { logs.copyImportantLogs() }
                Button("Limpiar") { logs.clear() }
            }
        }
    }
}

/// Formatea bytes como tamaño legible (KB/MB/GB) usando `ByteCountFormatter`.
private func byteCount(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
