//
//  StableDiffusionStore.swift
//  LocalLLM
//
//  Created by rdvt
//

import Foundation
import SwiftUI
import UniformTypeIdentifiers
import CoreML
import ZIPFoundation

#if canImport(StableDiffusion)
import StableDiffusion
#endif

/// Gestión de Stable Diffusion local usando Core ML.
///
/// Conceptos:
/// - “Pack”: carpeta con recursos Core ML ya compilados (`.mlmodelc`) + tokenizer (`vocab.json`, `merges.txt`).
/// - “Archive”: archivo descargable (típicamente `.zip`) que contiene un pack.
///
/// Directorios:
/// - Packs instalados: `Documents/StableDiffusion/<pack>`
/// - Descargas: `Documents/StableDiffusion/Downloads`
///
/// Nota: muchos repos distribuyen estructuras diferentes; por eso existe `normalizePack(...)`
/// para mover/renombrar archivos a una estructura esperada por el pipeline.
@Observable
final class StableDiffusionStore {
    /// Paquete instalado listo para usar por el pipeline.
    struct Pack: Identifiable, Hashable {
        let id: String
        let name: String
        let url: URL
    }

    /// Archivo comprimido detectado (Finder o descargas) que puede instalarse como pack.
    struct ArchiveFile: Identifiable, Hashable {
        let id: String
        let fileName: String
        let url: URL
        let fileSizeBytes: Int64
    }

    enum GenerationState: Equatable {
        case idle
        case generating(step: Int, stepCount: Int)
        case failed(String)
    }

    enum DownloadState: Equatable {
        case idle
        case downloading(fileName: String, receivedBytes: Int64, expectedBytes: Int64?)
        case failed(String)
    }

    private let selectedPackKey = "stableDiffusion.selectedPackPath"
    private let computeUnitsKey = "stableDiffusion.computeUnits"
    private let reduceMemoryKey = "stableDiffusion.reduceMemory"
    private let disableSafetyKey = "stableDiffusion.disableSafety"
    private let pendingArchiveDownloadKey = "stableDiffusion.pendingArchiveDownload"

    var packs: [Pack] = []
    var archives: [ArchiveFile] = []
    var selectedPackURL: URL? {
        didSet {
            UserDefaults.standard.set(selectedPackURL?.path, forKey: selectedPackKey)
        }
    }

    var computeUnits: MLComputeUnits {
        didSet { UserDefaults.standard.set(computeUnits.rawValue, forKey: computeUnitsKey) }
    }

    var reduceMemory: Bool {
        didSet { UserDefaults.standard.set(reduceMemory, forKey: reduceMemoryKey) }
    }

    var disableSafety: Bool {
        didSet { UserDefaults.standard.set(disableSafety, forKey: disableSafetyKey) }
    }

    var generationState: GenerationState = .idle
    var outputImage: UIImage?
    var downloadState: DownloadState = .idle

    init() {
        let rawPath = UserDefaults.standard.string(forKey: selectedPackKey)
        if let rawPath, !rawPath.isEmpty {
            selectedPackURL = URL(fileURLWithPath: rawPath)
        } else {
            selectedPackURL = nil
        }

        let unitsRaw = UserDefaults.standard.integer(forKey: computeUnitsKey)
        computeUnits = MLComputeUnits(rawValue: unitsRaw) ?? .cpuAndNeuralEngine

        if UserDefaults.standard.object(forKey: reduceMemoryKey) == nil {
            reduceMemory = true
        } else {
            reduceMemory = UserDefaults.standard.bool(forKey: reduceMemoryKey)
        }

        disableSafety = UserDefaults.standard.bool(forKey: disableSafetyKey)

        refresh()
    }

    var stableDiffusionRootURL: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("StableDiffusion", isDirectory: true)
    }

    var downloadsRootURL: URL {
        stableDiffusionRootURL.appendingPathComponent("Downloads", isDirectory: true)
    }

    func refresh() {
        /// Refresca:
        /// - packs instalados en raíz
        /// - packs dentro de Downloads (si el zip expandió allí)
        /// - archivos comprimidos detectados (Downloads + Documents raíz)
        let root = stableDiffusionRootURL
        if !FileManager.default.fileExists(atPath: root.path) {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        if !FileManager.default.fileExists(atPath: downloadsRootURL.path) {
            try? FileManager.default.createDirectory(at: downloadsRootURL, withIntermediateDirectories: true)
        }

        let urls = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let packURLs = urls.filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }.filter { $0.lastPathComponent != "Downloads" }

        let downloadDirs = (try? FileManager.default.contentsOfDirectory(at: downloadsRootURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let packDownloadURLs = downloadDirs.filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }

        packs = (packURLs + packDownloadURLs)
            .sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending })
            .map { url in
                Pack(id: url.path, name: url.lastPathComponent, url: url)
            }

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let archiveCandidates = (try? FileManager.default.contentsOfDirectory(
            at: downloadsRootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        let rootCandidates = (try? FileManager.default.contentsOfDirectory(
            at: docs,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        let allCandidates = archiveCandidates + rootCandidates
        let mappedArchives: [ArchiveFile] = allCandidates.compactMap { url in
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return nil }
            guard isSupportedArchive(url) else { return nil }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return ArchiveFile(id: url.path, fileName: url.lastPathComponent, url: url, fileSizeBytes: size)
        }
        archives = mappedArchives.sorted { $0.fileName.localizedCaseInsensitiveCompare($1.fileName) == .orderedAscending }

        if let selected = selectedPackURL {
            let normalized = selected.standardizedFileURL
            if !packs.contains(where: { $0.url.standardizedFileURL == normalized }) {
                selectedPackURL = nil
            }
        }
    }

    func importPack(from url: URL) throws {
        /// Importa una carpeta ya preparada como pack (sin descomprimir).
        let root = stableDiffusionRootURL
        if !FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        var baseName = url.lastPathComponent
        if baseName.isEmpty { baseName = "StableDiffusion" }
        let destination = uniqueDestinationURL(in: root, preferredName: baseName)

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: url, to: destination)
        refresh()
        selectedPackURL = destination
    }

    @MainActor
    func importArchive(from url: URL, logs: AppLogStore?) async {
        /// Instalación completa desde `.zip` (o similar):
        /// - mover a Downloads si venía de Documents raíz
        /// - descomprimir en un destino único
        /// - normalizar estructura (nombres y ubicación)
        /// - eliminar el archivo comprimido
        let fileName = url.lastPathComponent
        downloadState = .downloading(fileName: fileName, receivedBytes: 0, expectedBytes: nil)

        let stableRoot = stableDiffusionRootURL
        let downloadsRoot = downloadsRootURL

        do {
            let installedPackURL = try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                try fm.createDirectory(at: stableRoot, withIntermediateDirectories: true)
                try fm.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)

                let zipURL = try Self.moveArchiveIntoDownloadsIfNeeded(url: url, downloadsRootURL: downloadsRoot)
                let preferredName = ((zipURL.lastPathComponent as NSString).deletingPathExtension)
                let destination = try Self.uniqueDestinationURL(in: stableRoot, preferredName: preferredName.isEmpty ? "StableDiffusion" : preferredName)
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)

                try fm.unzipItem(at: zipURL, to: destination)
                try? fm.removeItem(at: zipURL)

                try Self.normalizePack(at: destination)
                return destination
            }.value

            selectedPackURL = installedPackURL
            downloadState = .idle
            refresh()
            logs?.info("Paquete instalado", details: installedPackURL.lastPathComponent)
        } catch {
            downloadState = .failed("No se pudo instalar el paquete.")
            logs?.error("Instalación de paquete falló", details: error)
        }
    }

    func deletePack(_ pack: Pack) throws {
        try FileManager.default.removeItem(at: pack.url)
        if selectedPackURL?.standardizedFileURL == pack.url.standardizedFileURL {
            selectedPackURL = nil
        }
        refresh()
    }

    func deleteArchive(_ archive: ArchiveFile) throws {
        try FileManager.default.removeItem(at: archive.url)
        refresh()
    }

    @MainActor
    func downloadArchive(from url: URL, preferredFileName: String?, bearerToken: String?, logs: AppLogStore?) async {
        guard url.scheme?.lowercased() == "https" else {
            downloadState = .failed("La URL debe ser https.")
            logs?.error("Descarga bloqueada", details: "URL no-https: \(url.absoluteString)")
            return
        }

        do {
            try FileManager.default.createDirectory(at: downloadsRootURL, withIntermediateDirectories: true)
        } catch {
            downloadState = .failed("No se pudo crear el directorio de descargas.")
            logs?.error("No se pudo preparar el directorio de descargas", details: error)
            return
        }

        do {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 60 * 60
            if let bearerToken, !bearerToken.isEmpty {
                request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
            }
            request.setValue("LocalLLM/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

            let (finalURL, resumeDataURL) = prepareArchiveDownloadDestination(url: url, preferredFileName: preferredFileName)
            downloadState = .downloading(fileName: finalURL.lastPathComponent, receivedBytes: 0, expectedBytes: nil)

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
            clearPendingArchiveDownload()
            refresh()
            logs?.info("Paquete descargado", details: finalURL.lastPathComponent)
        } catch is CancellationError {
            downloadState = .idle
            logs?.info("Descarga cancelada")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "No se pudo descargar el paquete."
            downloadState = .failed(message)
            logs?.error("Error descargando paquete", details: error)
        }
    }

    private struct PendingArchiveDownload: Codable, Hashable {
        let url: String
        let finalPath: String
        let resumeDataPath: String
    }

    private func loadPendingArchiveDownload() -> PendingArchiveDownload? {
        guard let data = UserDefaults.standard.data(forKey: pendingArchiveDownloadKey) else { return nil }
        return try? JSONDecoder().decode(PendingArchiveDownload.self, from: data)
    }

    private func savePendingArchiveDownload(_ pending: PendingArchiveDownload) {
        if let data = try? JSONEncoder().encode(pending) {
            UserDefaults.standard.set(data, forKey: pendingArchiveDownloadKey)
        }
    }

    private func clearPendingArchiveDownload() {
        UserDefaults.standard.removeObject(forKey: pendingArchiveDownloadKey)
    }

    private func prepareArchiveDownloadDestination(url: URL, preferredFileName: String?) -> (finalURL: URL, resumeDataURL: URL) {
        let urlString = url.absoluteString
        if let pending = loadPendingArchiveDownload() {
            if pending.url == urlString {
                let finalURL = URL(fileURLWithPath: pending.finalPath)
                let resumeDataURL = URL(fileURLWithPath: pending.resumeDataPath)
                return (finalURL, resumeDataURL)
            } else {
                try? FileManager.default.removeItem(atPath: pending.resumeDataPath)
                clearPendingArchiveDownload()
            }
        }

        let baseName: String = {
            let trimmed = (preferredFileName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            let candidate = url.lastPathComponent
            if !candidate.isEmpty { return candidate }
            return "StableDiffusion.zip"
        }()

        let finalURL = uniqueDestinationFileURL(in: downloadsRootURL, fileName: baseName)
        let resumeDataURL = finalURL.appendingPathExtension("resumeData")
        savePendingArchiveDownload(PendingArchiveDownload(url: urlString, finalPath: finalURL.path, resumeDataPath: resumeDataURL.path))
        return (finalURL, resumeDataURL)
    }

    @MainActor
    func generate(
        prompt: String,
        negativePrompt: String,
        stepCount: Int,
        guidanceScale: Float,
        seed: UInt32,
        targetSize: Float32,
        scheduler: StableDiffusionSchedulerChoice,
        logs: AppLogStore?
    ) {
        outputImage = nil
        generationState = .idle

        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            generationState = .failed("Prompt vacío.")
            return
        }
        guard let resourcesURL = selectedPackURL else {
            generationState = .failed("Selecciona un paquete de recursos de Stable Diffusion.")
            return
        }

#if canImport(StableDiffusion)
        generationState = .generating(step: 0, stepCount: max(1, stepCount))
        let computeUnits = self.computeUnits
        let reduceMemory = self.reduceMemory
        let disableSafety = self.disableSafety
        let schedulerType = scheduler.schedulerType
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try Self.normalizePack(at: resourcesURL)

                let config: MLModelConfiguration = {
                    let value = MLModelConfiguration()
                    value.computeUnits = computeUnits
                    return value
                }()

                let pipeline = try StableDiffusionPipeline(
                    resourcesAt: resourcesURL,
                    controlNet: [],
                    configuration: config,
                    disableSafety: disableSafety,
                    reduceMemory: reduceMemory
                )
                try pipeline.loadResources()

                var sdConfig = PipelineConfiguration(prompt: trimmed)
                sdConfig.negativePrompt = negativePrompt
                sdConfig.stepCount = max(1, stepCount)
                sdConfig.seed = seed
                sdConfig.guidanceScale = guidanceScale
                sdConfig.schedulerType = schedulerType
                sdConfig.targetSize = targetSize
                sdConfig.originalSize = targetSize
                sdConfig.disableSafety = disableSafety

                let images = try pipeline.generateImages(configuration: sdConfig) { progress in
                    Task { @MainActor [weak self] in
                        self?.generationState = .generating(step: progress.step + 1, stepCount: progress.stepCount)
                    }
                    return true
                }

                let cgImage = images.first ?? nil
                let uiImage = cgImage.map { UIImage(cgImage: $0) }
                await MainActor.run { [weak self] in
                    self?.outputImage = uiImage
                    self?.generationState = .idle
                    logs?.info("Stable Diffusion completado", details: resourcesURL.lastPathComponent)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.generationState = .failed("Error generando imagen.")
                    logs?.error("Stable Diffusion falló", details: error)
                }
            }
        }
#else
        generationState = .failed("Stable Diffusion (Core ML) no está habilitado en el build.")
        logs?.warning("Stable Diffusion no disponible", details: "Agrega el paquete Swift 'StableDiffusion' (apple/ml-stable-diffusion).")
#endif
    }

    private func isSupportedArchive(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "zip"
    }

    nonisolated private static func moveArchiveIntoDownloadsIfNeeded(url: URL, downloadsRootURL: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: downloadsRootURL, withIntermediateDirectories: true)
        if url.deletingLastPathComponent().standardizedFileURL == downloadsRootURL.standardizedFileURL {
            return url
        }
        let destination = uniqueDestinationFileURL(in: downloadsRootURL, fileName: url.lastPathComponent)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: url, to: destination)
        return destination
    }

    nonisolated private static func uniqueDestinationURL(in directory: URL, preferredName: String) throws -> URL {
        let base = preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitized = base.isEmpty ? "StableDiffusion" : base
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(sanitized, isDirectory: true)
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(sanitized) (\(counter))", isDirectory: true)
            counter += 1
        }
        return candidate
    }

    nonisolated private static func uniqueDestinationFileURL(in directory: URL, fileName: String) -> URL {
        let fm = FileManager.default
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = directory.appendingPathComponent(fileName)
        var i = 2
        while fm.fileExists(atPath: candidate.path) {
            let next = "\(base) (\(i))"
            candidate = directory.appendingPathComponent(next).appendingPathExtension(ext)
            i += 1
        }
        return candidate
    }

    nonisolated private static func findPackRoot(startingAt root: URL) -> URL? {
        let fm = FileManager.default
        if looksLikePack(url: root) { return root }

        let maxDepth = 4
        var queue: [(url: URL, depth: Int)] = [(root, 0)]
        var visited = Set<String>()

        while !queue.isEmpty {
            let (current, depth) = queue.removeFirst()
            if depth > maxDepth { continue }
            let key = current.standardizedFileURL.path
            if visited.contains(key) { continue }
            visited.insert(key)

            if looksLikePack(url: current) { return current }

            let children = (try? fm.contentsOfDirectory(at: current, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for child in children {
                if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    queue.append((child, depth + 1))
                }
            }
        }

        return nil
    }

    nonisolated private static func looksLikePack(url: URL) -> Bool {
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let hasAnyMLModelC = entries.contains(where: { $0.pathExtension.lowercased() == "mlmodelc" })
        if !hasAnyMLModelC { return false }

        let vocabAnywhere = fm.fileExists(atPath: url.appendingPathComponent("vocab.json").path) || findFirstFile(named: "vocab.json", under: url) != nil
        let mergesAnywhere = fm.fileExists(atPath: url.appendingPathComponent("merges.txt").path) || findFirstFile(named: "merges.txt", under: url) != nil
        return vocabAnywhere && mergesAnywhere
    }

    nonisolated private static func ensureTokenizerFiles(at packURL: URL) throws {
        let fm = FileManager.default
        let vocabURL = packURL.appendingPathComponent("vocab.json")
        let mergesURL = packURL.appendingPathComponent("merges.txt")

        if !fm.fileExists(atPath: vocabURL.path) {
            if let found = findFirstFile(named: "vocab.json", under: packURL) {
                if fm.fileExists(atPath: vocabURL.path) == false {
                    try? fm.removeItem(at: vocabURL)
                }
                try fm.copyItem(at: found, to: vocabURL)
            }
        }

        if !fm.fileExists(atPath: mergesURL.path) {
            if let found = findFirstFile(named: "merges.txt", under: packURL) {
                if fm.fileExists(atPath: mergesURL.path) == false {
                    try? fm.removeItem(at: mergesURL)
                }
                try fm.copyItem(at: found, to: mergesURL)
            }
        }

        if !fm.fileExists(atPath: vocabURL.path) || !fm.fileExists(atPath: mergesURL.path) {
            throw NSError(
                domain: "StableDiffusionStore",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Faltan vocab.json/merges.txt en el paquete. Descarga una variante “compiled” que incluya tokenizer."]
            )
        }
    }

    nonisolated private static func normalizePack(at packURL: URL) throws {
        try ensureTokenizerFiles(at: packURL)
        try ensureModelBundles(at: packURL)
    }

    nonisolated private static func ensureModelBundles(at packURL: URL) throws {
        let fm = FileManager.default

        func ensureDirectory(named name: String, from candidates: [URL]) throws {
            let target = packURL.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: target.path) { return }
            guard let source = candidates.first else { return }
            if fm.fileExists(atPath: target.path) {
                try? fm.removeItem(at: target)
            }
            try fm.copyItem(at: source, to: target)
        }

        let all = findAllMLModelCDirectories(under: packURL)

        let textEncoder = bestMatch(in: all, anyOf: ["textencoder", "text_encoder", "text-encoder"])
            ?? bestMatch(in: all, requiringAll: ["text", "encoder"])

        let vaeDecoder = bestMatch(in: all, anyOf: ["vaedecoder", "vae_decoder", "vae-decoder"])
            ?? bestMatch(in: all, requiringAll: ["vae", "decoder"])

        let unetChunk1 = bestMatch(in: all, anyOf: ["unetchunk1", "unet_chunk1", "unet-chunk1"])
        let unetChunk2 = bestMatch(in: all, anyOf: ["unetchunk2", "unet_chunk2", "unet-chunk2"])
        let unet = bestMatch(in: all, anyOf: ["unet", "u-net", "u_net"])

        var missing: [String] = []

        if textEncoder == nil { missing.append("TextEncoder.mlmodelc") }
        if vaeDecoder == nil { missing.append("VAEDecoder.mlmodelc") }
        if unetChunk1 != nil || unetChunk2 != nil {
            if unetChunk1 == nil { missing.append("UnetChunk1.mlmodelc") }
            if unetChunk2 == nil { missing.append("UnetChunk2.mlmodelc") }
        } else if unet == nil {
            missing.append("Unet.mlmodelc")
        }

        if !missing.isEmpty {
            throw NSError(
                domain: "StableDiffusionStore",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "El paquete no incluye modelos Core ML compilados requeridos: \(missing.joined(separator: ", "))."]
            )
        }

        try ensureDirectory(named: "TextEncoder.mlmodelc", from: textEncoder.map { [$0] } ?? [])
        try ensureDirectory(named: "VAEDecoder.mlmodelc", from: vaeDecoder.map { [$0] } ?? [])
        if let unetChunk1, let unetChunk2 {
            try ensureDirectory(named: "UnetChunk1.mlmodelc", from: [unetChunk1])
            try ensureDirectory(named: "UnetChunk2.mlmodelc", from: [unetChunk2])
        } else if let unet {
            try ensureDirectory(named: "Unet.mlmodelc", from: [unet])
        }
    }

    nonisolated private static func findAllMLModelCDirectories(under root: URL) -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []

        let rootChildren = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for item in rootChildren {
            if item.pathExtension.lowercased() == "mlmodelc" {
                results.append(item)
            }
        }

        let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        if let enumerator {
            for case let url as URL in enumerator {
                if url.pathExtension.lowercased() == "mlmodelc" {
                    results.append(url)
                }
            }
        }

        var seen = Set<String>()
        return results.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    nonisolated private static func bestMatch(in items: [URL], anyOf needles: [String]) -> URL? {
        let loweredNeedles = needles.map { $0.lowercased() }
        return items
            .sorted(by: { $0.path.count < $1.path.count })
            .first(where: { url in
                let base = ((url.lastPathComponent as NSString).deletingPathExtension).lowercased()
                return loweredNeedles.contains(where: { base.contains($0) })
            })
    }

    nonisolated private static func bestMatch(in items: [URL], requiringAll needles: [String]) -> URL? {
        let loweredNeedles = needles.map { $0.lowercased() }
        return items
            .sorted(by: { $0.path.count < $1.path.count })
            .first(where: { url in
                let base = ((url.lastPathComponent as NSString).deletingPathExtension).lowercased()
                return loweredNeedles.allSatisfy { base.contains($0) }
            })
    }

    nonisolated private static func findFirstFile(named fileName: String, under root: URL) -> URL? {
        let fm = FileManager.default
        let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        if let enumerator {
            for case let url as URL in enumerator {
                if url.lastPathComponent == fileName {
                    return url
                }
            }
        }
        return nil
    }

    private func uniqueDestinationURL(in directory: URL, preferredName: String) -> URL {
        let base = preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitized = base.isEmpty ? "StableDiffusion" : base
        var candidate = directory.appendingPathComponent(sanitized, isDirectory: true)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(sanitized) (\(counter))", isDirectory: true)
            counter += 1
        }
        return candidate
    }

    private func uniqueDestinationFileURL(in directory: URL, fileName: String) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = directory.appendingPathComponent(fileName)
        var i = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = "\(base) (\(i))"
            candidate = directory.appendingPathComponent(next).appendingPathExtension(ext)
            i += 1
        }
        return candidate
    }
}

enum StableDiffusionSchedulerChoice: String, CaseIterable, Identifiable {
    case pndm
    case dpmSolver

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pndm: "PNDM"
        case .dpmSolver: "DPM-Solver++"
        }
    }

#if canImport(StableDiffusion)
    var schedulerType: StableDiffusionScheduler {
        switch self {
        case .pndm: .pndmScheduler
        case .dpmSolver: .dpmSolverMultistepScheduler
        }
    }
#endif
}
