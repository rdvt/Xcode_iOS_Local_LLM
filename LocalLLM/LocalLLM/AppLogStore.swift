//
//  AppLogStore.swift
//  LocalLLM
//
//  Created by rdvt
//

import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Almacén de logs en memoria para diagnóstico y soporte.
///
/// - Mantiene un buffer acotado (200 entradas) para no crecer sin límite.
/// - Puede reflejar los logs a la consola (útil para copiar/pegar en soporte).
/// - Sanitiza tokens para evitar filtrar credenciales.
@MainActor
@Observable
final class AppLogStore {
    /// Entrada de log.
    struct Entry: Identifiable, Hashable {
        /// Severidad del log.
        enum Level: String, Hashable {
            case info = "INFO"
            case warning = "WARNING"
            case error = "ERROR"
        }

        let id: UUID
        let timestamp: Date
        let level: Level
        let message: String
        let details: String?

        init(level: Level, message: String, details: String? = nil, timestamp: Date = Date()) {
            self.id = UUID()
            self.timestamp = timestamp
            self.level = level
            self.message = message
            self.details = details
        }

        var isImportant: Bool { level == .error || level == .warning }

        func format() -> String {
            var base = "[\(timestamp.ISO8601Format())] \(level.rawValue): \(message)"
            if let details, !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                base += "\n\(details)"
            }
            return base
        }
    }

    private(set) var entries: [Entry] = []
    /// Si está activo, imprime en consola cada entrada (sanitizada).
    var mirrorToConsole: Bool = true

    /// Log informativo.
    func info(_ message: String, details: Any? = nil) {
        add(level: .info, message: message, details: details)
    }

    /// Log de advertencia.
    func warning(_ message: String, details: Any? = nil) {
        add(level: .warning, message: message, details: details)
    }

    /// Log de error.
    func error(_ message: String, details: Any? = nil) {
        add(level: .error, message: message, details: details)
    }

    func clear() {
        entries.removeAll()
    }

    var importantEntries: [Entry] {
        entries.filter(\.isImportant)
    }

    var shareText: String {
        let selected = importantEntries.isEmpty ? entries : importantEntries
        return selected.map { $0.format() }.joined(separator: "\n\n")
    }

    func copyImportantLogs() {
        #if os(iOS)
        UIPasteboard.general.string = shareText
        #endif
    }

    /// Inserta la entrada al inicio y aplica:
    /// - límite de tamaño
    /// - sanitizado opcional a consola
    private func add(level: Entry.Level, message: String, details: Any?) {
        let entry = Entry(level: level, message: message, details: details.map { "\($0)" })
        entries.insert(entry, at: 0)
        if entries.count > 200 {
            entries.removeLast(entries.count - 200)
        }
        if mirrorToConsole {
            Swift.print(Self.sanitize(entry.format()))
        }
    }

    private static func sanitize(_ text: String) -> String {
        var out = text
        out = replace(out, pattern: #"Bearer\s+[A-Za-z0-9_\-\.]+"#, replacement: "Bearer ***")
        out = replace(out, pattern: #"hf_[A-Za-z0-9]+"#, replacement: "hf_***")
        out = replace(out, pattern: #"sk-[A-Za-z0-9]+"#, replacement: "sk-***")
        return out
    }

    private static func replace(_ text: String, pattern: String, replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}
