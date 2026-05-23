//
//  AppSettings.swift
//  LocalLLM
//
//  Created by rdvt
//

import Foundation
import Security
import SwiftUI

/// Preferencias de la app (UserDefaults) y secretos (Keychain).
///
/// Diseño:
/// - Valores no sensibles: `UserDefaults` (rápido y simple).
/// - Tokens/keys: `Keychain` (persistencia segura).
///
/// Nota: es `@MainActor` porque se consume directamente desde SwiftUI.
@MainActor
@Observable
final class AppSettings {
    /// Tema visual preferido.
    enum ThemeMode: String, CaseIterable, Identifiable {
        case system
        case light
        case dark

        var id: String { rawValue }
    }

    /// Modo de inferencia principal del chat (local vs cloud).
    enum InferenceMode: String, CaseIterable, Identifiable {
        case local
        case cloud

        var id: String { rawValue }
    }

    /// Proveedor cloud (en la práctica se usa OpenAI-compatible).
    enum CloudProvider: String, CaseIterable, Identifiable {
        case openAI = "openai"
        case openAICompatible = "openai_compatible"

        var id: String { rawValue }
    }

    private let defaults: UserDefaults
    private let keychain: KeychainStore

    var themeMode: ThemeMode {
        didSet { defaults.set(themeMode.rawValue, forKey: Keys.themeMode) }
    }

    var inferenceMode: InferenceMode {
        didSet { defaults.set(inferenceMode.rawValue, forKey: Keys.inferenceMode) }
    }

    var cloudProvider: CloudProvider {
        didSet { defaults.set(cloudProvider.rawValue, forKey: Keys.cloudProvider) }
    }

    var cloudBaseURL: String {
        didSet { defaults.set(cloudBaseURL, forKey: Keys.cloudBaseURL) }
    }

    var cloudModel: String {
        didSet { defaults.set(cloudModel, forKey: Keys.cloudModel) }
    }

    /// Temperatura para sampling (aplica a cloud y local).
    var temperature: Double {
        didSet { defaults.set(temperature, forKey: Keys.temperature) }
    }

    /// Límite de tokens de salida (se usa como tope en ambos modos).
    var maxTokens: Int {
        didSet { defaults.set(maxTokens, forKey: Keys.maxTokens) }
    }

    /// Puerto del servidor local OpenAI-compatible.
    var serverPort: Int {
        didSet { defaults.set(serverPort, forKey: Keys.serverPort) }
    }

    /// API key opcional para proteger endpoints `/v1/*` del servidor local.
    var serverApiKey: String {
        didSet { defaults.set(serverApiKey, forKey: Keys.serverApiKey) }
    }

    /// Ajuste automático recomendado para inferencia local (threads y contexto).
    var localAutoTune: Bool {
        didSet { defaults.set(localAutoTune, forKey: Keys.localAutoTune) }
    }

    var localThreads: Int {
        didSet { defaults.set(localThreads, forKey: Keys.localThreads) }
    }

    var localContextSize: Int {
        didSet { defaults.set(localContextSize, forKey: Keys.localContextSize) }
    }

    init(defaults: UserDefaults = .standard, keychain: KeychainStore = KeychainStore()) {
        self.defaults = defaults
        self.keychain = keychain

        self.themeMode = ThemeMode(rawValue: defaults.string(forKey: Keys.themeMode) ?? "") ?? .system
        self.inferenceMode = InferenceMode(rawValue: defaults.string(forKey: Keys.inferenceMode) ?? "") ?? .cloud
        self.cloudProvider = CloudProvider(rawValue: defaults.string(forKey: Keys.cloudProvider) ?? "") ?? .openAICompatible
        self.cloudBaseURL = defaults.string(forKey: Keys.cloudBaseURL) ?? "https://api.openai.com"
        self.cloudModel = defaults.string(forKey: Keys.cloudModel) ?? "gpt-4o-mini"
        self.temperature = defaults.object(forKey: Keys.temperature) as? Double ?? 0.7
        self.maxTokens = defaults.object(forKey: Keys.maxTokens) as? Int ?? 1024
        self.serverPort = defaults.object(forKey: Keys.serverPort) as? Int ?? 8080
        self.serverApiKey = defaults.string(forKey: Keys.serverApiKey) ?? ""
        self.localAutoTune = defaults.object(forKey: Keys.localAutoTune) as? Bool ?? true
        self.localThreads = defaults.object(forKey: Keys.localThreads) as? Int ?? 0
        self.localContextSize = defaults.object(forKey: Keys.localContextSize) as? Int ?? 0
    }

    var colorSchemePreference: ColorScheme? {
        switch themeMode {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    func getCloudApiKey() -> String {
        (try? keychain.read(account: Keys.cloudApiKeyAccount)) ?? ""
    }

    /// Guarda la API key cloud en Keychain. Si el valor está vacío, borra la entrada.
    func setCloudApiKey(_ value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try keychain.delete(account: Keys.cloudApiKeyAccount)
        } else {
            try keychain.write(trimmed, account: Keys.cloudApiKeyAccount)
        }
    }

    func getHuggingFaceToken() -> String {
        (try? keychain.read(account: Keys.huggingFaceTokenAccount)) ?? ""
    }

    /// Guarda el token de Hugging Face en Keychain. Si el valor está vacío, borra la entrada.
    func setHuggingFaceToken(_ value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try keychain.delete(account: Keys.huggingFaceTokenAccount)
        } else {
            try keychain.write(trimmed, account: Keys.huggingFaceTokenAccount)
        }
    }

    private enum Keys {
        static let themeMode = "settings.themeMode"
        static let inferenceMode = "settings.inferenceMode"
        static let cloudProvider = "settings.cloudProvider"
        static let cloudBaseURL = "settings.cloudBaseURL"
        static let cloudModel = "settings.cloudModel"
        static let cloudApiKeyAccount = "settings.cloudApiKey"
        static let huggingFaceTokenAccount = "settings.huggingFaceToken"
        static let temperature = "settings.temperature"
        static let maxTokens = "settings.maxTokens"
        static let serverPort = "settings.serverPort"
        static let serverApiKey = "settings.serverApiKey"
        static let localAutoTune = "settings.localAutoTune"
        static let localThreads = "settings.localThreads"
        static let localContextSize = "settings.localContextSize"
    }
}

/// Wrapper mínimo para Keychain (Generic Password).
///
/// Se usa para guardar tokens sensibles como API keys.
struct KeychainStore {
    enum KeychainError: Error {
        case unexpectedStatus(OSStatus)
        case invalidData
    }

    private let service = Bundle.main.bundleIdentifier ?? "LocalLLM"

    func write(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        let add: [String: Any] = query.merging([kSecValueData as String: data]) { $1 }
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    func read(account: String) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let data = out as? Data else { throw KeychainError.invalidData }
        guard let value = String(data: data, encoding: .utf8) else { throw KeychainError.invalidData }
        return value
    }

    func delete(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
