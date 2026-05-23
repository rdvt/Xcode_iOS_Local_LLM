//
//  Item.swift
//  LocalLLM
//
//  Created by rdvt
//

import Foundation
import SwiftData

/// Sesión de chat (conversación) persistida en SwiftData.
///
/// - `messages` usa deleteRule `.cascade`, así que al borrar una sesión se borran sus mensajes.
@Model
final class ChatSession {
    @Attribute(.unique) var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date

    @Relationship(deleteRule: .cascade, inverse: \ChatMessage.session)
    var messages: [ChatMessage]

    init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        messages: [ChatMessage] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
    }
}

/// Rol de un mensaje en la conversación.
///
/// Se usa para:
/// - Construir historial (user/assistant).
/// - Renderizar burbujas en UI.
enum ChatRole: String, Codable, CaseIterable {
    case system
    case user
    case assistant
}

/// Mensaje persistido asociado a una sesión de chat.
///
/// Incluye soporte básico de adjuntos (por ahora: imagen como `Data`).
@Model
final class ChatMessage {
    @Attribute(.unique) var id: UUID
    var roleRaw: String
    var text: String
    var createdAt: Date
    var attachmentKind: String?
    var attachmentData: Data?

    var session: ChatSession?

    /// Acceso tipado al rol, almacenado internamente como `String` para compatibilidad con SwiftData.
    var role: ChatRole {
        get { ChatRole(rawValue: roleRaw) ?? .user }
        set { roleRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        role: ChatRole,
        text: String,
        createdAt: Date = Date(),
        attachmentKind: String? = nil,
        attachmentData: Data? = nil
    ) {
        self.id = id
        self.roleRaw = role.rawValue
        self.text = text
        self.createdAt = createdAt
        self.attachmentKind = attachmentKind
        self.attachmentData = attachmentData
    }
}

/// Ejemplo de entidad simple para mostrar CRUD con SwiftData.
@Model
final class AppTask {
    @Attribute(.unique) var id: UUID
    var title: String
    var isDone: Bool
    var createdAt: Date

    init(id: UUID = UUID(), title: String, isDone: Bool = false, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.isDone = isDone
        self.createdAt = createdAt
    }
}
