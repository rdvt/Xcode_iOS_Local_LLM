//
//  LocalModelStore.swift
//  LocalLLM
//
//  Created by rdvt
//

import Foundation

/// Gestión de modelos locales para chat (GGUF).
///
/// Directorios:
/// - Modelos instalados: `Documents/Models`
/// - “Finder inbox” (cuando Finder no deja escribir en subcarpetas): `Documents/` raíz
///
/// La app puede detectar `.gguf` en el raíz y ofrecer moverlos a `Models`.
@MainActor
@Observable
final class LocalModelStore {
    /// Archivo de modelo detectado en el filesystem.
    struct ModelFile: Identifiable, Hashable {
        let id: String
        let fileName: String
        let fileURL: URL
        let fileSizeBytes: Int64

        var fileExtension: String { fileURL.pathExtension.lowercased() }
    }

    private let fileManager: FileManager
    private let defaults: UserDefaults

    private(set) var models: [ModelFile] = []
    /// Modelos `.gguf` colocados en `Documents/` (típicamente por Finder).
    private(set) var finderModels: [ModelFile] = []
    private(set) var downloadState: DownloadState = .idle

    /// Modelo GGUF actualmente seleccionado para inferencia local.
    var selectedModelURL: URL? {
        didSet { defaults.set(selectedModelURL?.path, forKey: Keys.selectedModelPath) }
    }

    init(fileManager: FileManager = .default, defaults: UserDefaults = .standard) {
        self.fileManager = fileManager
        self.defaults = defaults
        self.selectedModelURL = defaults.string(forKey: Keys.selectedModelPath).map(URL.init(fileURLWithPath:))
        refresh()
    }

    enum DownloadState: Equatable {
        case idle
        case downloading(fileName: String, receivedBytes: Int64, expectedBytes: Int64?)
        case failed(message: String)
    }

    var isDownloading: Bool {
        if case .downloading = downloadState { return true }
        return false
    }

    var downloadFileName: String? {
        if case let .downloading(fileName, _, _) = downloadState { return fileName }
        return nil
    }

    var downloadProgress: Double? {
        guard case let .downloading(_, received, expected) = downloadState else { return nil }
        guard let expected, expected > 0 else { return nil }
        return min(1.0, Double(received) / Double(expected))
    }

    func clearDownloadMessage() {
        if case .failed = downloadState {
            downloadState = .idle
        }
    }

    func refresh() {
        /// Asegura el directorio y refresca listas (Models y Finder inbox).
        let docs = documentsDirectoryURL()
        let dir = modelsDirectoryURL()
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

        let modelURLs = (try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let mappedModels: [ModelFile] = modelURLs.compactMap { url in
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return nil }
            if url.pathExtension.lowercased() != "gguf" { return nil }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return ModelFile(id: url.path, fileName: url.lastPathComponent, fileURL: url, fileSizeBytes: size)
        }
        .sorted { $0.fileName.localizedCaseInsensitiveCompare($1.fileName) == .orderedAscending }

        let finderURLs = (try? fileManager.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let mappedFinder: [ModelFile] = finderURLs.compactMap { url in
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return nil }
            if url.pathExtension.lowercased() != "gguf" { return nil }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return ModelFile(id: url.path, fileName: url.lastPathComponent, fileURL: url, fileSizeBytes: size)
        }
        .sorted { $0.fileName.localizedCaseInsensitiveCompare($1.fileName) == .orderedAscending }

        models = mappedModels
        finderModels = mappedFinder

        if let selected = selectedModelURL {
            let normalized = selected.standardizedFileURL
            let existsInModels = models.contains(where: { $0.fileURL.standardizedFileURL == normalized })
            let existsInFinder = finderModels.contains(where: { $0.fileURL.standardizedFileURL == normalized })
            if !existsInModels && !existsInFinder {
                selectedModelURL = nil
            }
        }
    }

    func importModel(from sourceURL: URL) throws {
        /// Importa a `Documents/Models`, resolviendo colisiones de nombre.
        let dir = modelsDirectoryURL()
        let destination = uniqueDestinationURL(in: dir, fileName: sourceURL.lastPathComponent)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: sourceURL, to: destination)
        refresh()
    }

    func downloadModel(from url: URL, preferredFileName: String?, bearerToken: String?, logs: AppLogStore?) async {
        guard url.scheme?.lowercased() == "https" else {
            downloadState = .failed(message: "La URL debe ser https.")
            logs?.error("Descarga bloqueada", details: "URL no-https: \(url.absoluteString)")
            return
        }

        let dir = modelsDirectoryURL()
        do {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            downloadState = .failed(message: "No se pudo crear el directorio de modelos.")
            logs?.error("No se pudo preparar el directorio de modelos", details: error)
            return
        }

        do {
            let (finalURL, resumeDataURL) = prepareDownloadDestination(
                url: url,
                preferredFileName: preferredFileName,
                directory: dir
            )

            downloadState = .downloading(fileName: finalURL.lastPathComponent, receivedBytes: 0, expectedBytes: nil)

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 60 * 60
            request.setValue("LocalLLM/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            if let bearerToken, !bearerToken.isEmpty {
                request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
            }

            let downloader = ResumableDownloader(
                request: request,
                destinationURL: finalURL,
                resumeDataURL: resumeDataURL,
                onProgress: { [weak self] received, expected in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if case let .downloading(fileName, _, _) = self.downloadState {
                            self.downloadState = .downloading(fileName: fileName, receivedBytes: received, expectedBytes: expected)
                        }
                    }
                }
            )

            try await withTaskCancellationHandler {
                try await downloader.start()
            } onCancel: {
                downloader.cancel()
            }

            downloadState = .idle
            clearPendingDownload()
            refresh()
            logs?.info("Modelo descargado", details: finalURL.lastPathComponent)
        } catch is CancellationError {
            downloadState = .idle
            logs?.info("Descarga cancelada")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "No se pudo descargar el modelo."
            downloadState = .failed(message: message)
            logs?.error("Error descargando modelo", details: error)
        }
    }

    func delete(_ model: ModelFile) throws {
        try fileManager.removeItem(at: model.fileURL)
        refresh()
    }

    func moveFinderModelToModels(_ model: ModelFile) throws {
        /// Mueve un `.gguf` del raíz de Documents a `Documents/Models`.
        let dir = modelsDirectoryURL()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let destination = uniqueDestinationURL(in: dir, fileName: model.fileName)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: model.fileURL, to: destination)
        if selectedModelURL?.standardizedFileURL == model.fileURL.standardizedFileURL {
            selectedModelURL = destination
        }
        refresh()
    }

    func deleteFinderModel(_ model: ModelFile) throws {
        try fileManager.removeItem(at: model.fileURL)
        if selectedModelURL?.standardizedFileURL == model.fileURL.standardizedFileURL {
            selectedModelURL = nil
        }
        refresh()
    }

    func modelsDirectoryURL() -> URL {
        documentsDirectoryURL().appendingPathComponent("Models", isDirectory: true)
    }

    private func documentsDirectoryURL() -> URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
    }

    private func uniqueDestinationURL(in directory: URL, fileName: String) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = directory.appendingPathComponent(fileName)
        var i = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let next = "\(base) (\(i))"
            candidate = directory.appendingPathComponent(next).appendingPathExtension(ext)
            i += 1
        }
        return candidate
    }

    private enum Keys {
        static let selectedModelPath = "models.selectedModelPath"
        static let pendingDownload = "models.pendingDownload"
    }

    private struct PendingDownload: Codable, Hashable {
        let url: String
        let finalPath: String
        let resumeDataPath: String
    }

    private func loadPendingDownload() -> PendingDownload? {
        guard let data = defaults.data(forKey: Keys.pendingDownload) else { return nil }
        return try? JSONDecoder().decode(PendingDownload.self, from: data)
    }

    private func savePendingDownload(_ pending: PendingDownload) {
        if let data = try? JSONEncoder().encode(pending) {
            defaults.set(data, forKey: Keys.pendingDownload)
        }
    }

    private func clearPendingDownload() {
        defaults.removeObject(forKey: Keys.pendingDownload)
    }

    private func prepareDownloadDestination(url: URL, preferredFileName: String?, directory: URL) -> (finalURL: URL, resumeDataURL: URL) {
        let urlString = url.absoluteString
        if let pending = loadPendingDownload() {
            if pending.url == urlString {
                let finalURL = URL(fileURLWithPath: pending.finalPath)
                let resumeDataURL = URL(fileURLWithPath: pending.resumeDataPath)
                return (finalURL, resumeDataURL)
            } else {
                try? FileManager.default.removeItem(atPath: pending.resumeDataPath)
                clearPendingDownload()
            }
        }

        let baseName: String = {
            let trimmed = (preferredFileName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            let candidate = url.lastPathComponent
            if !candidate.isEmpty { return candidate }
            return "model.gguf"
        }()

        let finalURL = uniqueDestinationURL(in: directory, fileName: baseName)
        let resumeDataURL = finalURL.appendingPathExtension("resumeData")
        savePendingDownload(PendingDownload(url: urlString, finalPath: finalURL.path, resumeDataPath: resumeDataURL.path))
        return (finalURL, resumeDataURL)
    }
}

final class ResumableDownloader: NSObject, URLSessionDownloadDelegate {
    enum DownloadError: LocalizedError {
        case httpError(status: Int, body: String?)

        var errorDescription: String? {
            switch self {
            case let .httpError(status, body):
                if let body, !body.isEmpty { "HTTP \(status): \(body)" }
                else { "HTTP \(status)" }
            }
        }
    }

    private let request: URLRequest
    private let destinationURL: URL
    private let resumeDataURL: URL
    private let onProgress: @Sendable (Int64, Int64?) -> Void

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false
    private let lock = NSLock()

    init(
        request: URLRequest,
        destinationURL: URL,
        resumeDataURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) {
        self.request = request
        self.destinationURL = destinationURL
        self.resumeDataURL = resumeDataURL
        self.onProgress = onProgress
    }

    func start() async throws {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session

        let task: URLSessionDownloadTask = {
            if let data = try? Data(contentsOf: resumeDataURL), !data.isEmpty {
                return session.downloadTask(withResumeData: data)
            }
            return session.downloadTask(with: request)
        }()
        self.task = task

        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            continuation = cont
            lock.unlock()
            task.resume()
        }
    }

    func cancel() {
        guard let task else { return }
        task.cancel(byProducingResumeData: { [resumeDataURL] data in
            guard let data, !data.isEmpty else { return }
            try? data.write(to: resumeDataURL, options: [.atomic])
        })
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let expected: Int64? = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        onProgress(totalBytesWritten, expected)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let body = (try? Data(contentsOf: location)).flatMap { String(data: $0.prefix(2000), encoding: .utf8) }
            finish(with: DownloadError.httpError(status: http.statusCode, body: body))
            return
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: location, to: destinationURL)
            try? fm.removeItem(at: resumeDataURL)
            finish(with: nil)
        } catch {
            finish(with: error)
        }
    }

    func urlSession(_ session: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finish(with: CancellationError())
            return
        }
        if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data, !data.isEmpty {
            try? data.write(to: resumeDataURL, options: [.atomic])
        }
        finish(with: error)
    }

    private func finish(with error: Error?) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        lock.unlock()

        session?.invalidateAndCancel()
        session = nil
        task = nil

        if let error {
            cont?.resume(throwing: error)
        } else {
            cont?.resume()
        }
    }
}
