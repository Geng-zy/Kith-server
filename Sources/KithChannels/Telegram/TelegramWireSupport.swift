// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

// MARK: - Inbound Bot API Wire DTOs (Decoded via `.convertFromSnakeCase`)

struct TGRawAPIEnvelope<ResultPayload: Sendable & Decodable>: Sendable, Decodable {
    let ok: Bool
    let result: ResultPayload?
    let errorCode: Int?
    let description: String?
    let parameters: TGRawResponseParameters?
}

struct TGRawResponseParameters: Sendable, Decodable {
    let retryAfter: Int?
}

struct TGRawUpdate: Sendable, Decodable {
    let updateId: Int64
    let message: TGRawMessage?
    let editedMessage: TGRawMessage?
    let channelPost: TGRawMessage?
}

struct TGRawMessage: Sendable, Decodable {
    let messageId: Int64
    let messageThreadId: Int64?
    let from: TGRawUser?
    let chat: TGRawChat
    let date: Int64
    let text: String?
    let caption: String?
    let entities: [TGRawEntity]?
    let captionEntities: [TGRawEntity]?
    let replyToMessage: TGRawReplyMessage?
    let forwardOrigin: TGRawMessageOrigin?
    let forwardFrom: TGRawUser?
    let forwardSenderName: String?
    let forwardDate: Int64?
    let photo: [TGRawPhotoSize]?
    let voice: TGRawVoice?
    let audio: TGRawAudio?
    let video: TGRawVideo?
    let document: TGRawDocument?
}

struct TGRawReplyMessage: Sendable, Decodable {
    let messageId: Int64
    let from: TGRawUser?
    let text: String?
    let caption: String?
    let date: Int64?
}

struct TGRawChat: Sendable, Decodable {
    let id: Int64
    let type: String
    let title: String?
    let username: String?
    let firstName: String?
    let lastName: String?
}

struct TGRawUser: Sendable, Decodable {
    let id: Int64
    let isBot: Bool?
    let firstName: String?
    let lastName: String?
    let username: String?
}

struct TGRawEntity: Sendable, Decodable {
    let type: String
    let offset: Int
    let length: Int
    let user: TGRawUser?
}

struct TGRawMessageOrigin: Sendable, Decodable {
    let type: String
    let date: Int64?
    let senderUser: TGRawUser?
    let senderUserName: String?
    let senderChat: TGRawChat?
    let chat: TGRawChat?
    let authorSignature: String?
}

struct TGRawPhotoSize: Sendable, Decodable {
    let fileId: String
    let fileUniqueId: String?
    let width: Int?
    let height: Int?
    let fileSize: Int64?
}

struct TGRawVoice: Sendable, Decodable {
    let fileId: String
    let fileUniqueId: String?
    let duration: Int?
    let mimeType: String?
    let fileSize: Int64?
}

struct TGRawAudio: Sendable, Decodable {
    let fileId: String
    let fileUniqueId: String?
    let duration: Int?
    let fileName: String?
    let mimeType: String?
    let fileSize: Int64?
}

struct TGRawVideo: Sendable, Decodable {
    let fileId: String
    let fileUniqueId: String?
    let duration: Int?
    let fileName: String?
    let mimeType: String?
    let fileSize: Int64?
}

struct TGRawDocument: Sendable, Decodable {
    let fileId: String
    let fileUniqueId: String?
    let fileName: String?
    let mimeType: String?
    let fileSize: Int64?
}

struct TGRawFile: Sendable, Decodable {
    let fileId: String
    let filePath: String?
    let fileSize: Int64?
}

struct TGRawSentMessage: Sendable, Decodable {
    let messageId: Int64
}

// MARK: - Outbound Control JSON Wire Structs

struct TGSendChatActionWire: Sendable, Encodable {
    let chatID: Int64
    let messageThreadID: Int64?
    let action: String

    enum CodingKeys: String, CodingKey {
        case chatID = "chat_id"
        case messageThreadID = "message_thread_id"
        case action
    }
}

struct TGDeleteMessageWire: Sendable, Encodable {
    let chatID: Int64
    let messageID: Int64

    enum CodingKeys: String, CodingKey {
        case chatID = "chat_id"
        case messageID = "message_id"
    }
}

struct TGGetFileWire: Sendable, Encodable {
    let fileID: String

    enum CodingKeys: String, CodingKey {
        case fileID = "file_id"
    }
}

struct TGGetUpdatesWire: Sendable, Encodable {
    let offset: Int64?
    let limit: Int
    let timeout: Int
    let allowedUpdates: [String]

    enum CodingKeys: String, CodingKey {
        case offset
        case limit
        case timeout
        case allowedUpdates = "allowed_updates"
    }
}

// MARK: - Safe RFC 7578 Multipart Form-Data Builder

/// Builds deterministic RFC 7578 `multipart/form-data` bodies with strict CRLF/quote/control
/// stripping to block header injection via untrusted filenames or MIME types.
enum TelegramMultipartBuilder: Sendable {
    static func build(
        fields: [(name: String, value: String)],
        fileFieldName: String,
        fileName: String,
        mimeType: String,
        fileData: Data,
        boundary: String = "KithBoundary-\(UUID().uuidString)",
    ) -> (contentType: String, body: Data) {
        let safeBoundary = sanitizeHeaderToken(boundary, fallback: "KithBoundary-Default")
        let safeField = sanitizeHeaderToken(fileFieldName, fallback: "document")
        let safeFileName = sanitizeHeaderToken(fileName, fallback: "attachment.bin")
        let safeMime = sanitizeHeaderToken(mimeType, fallback: "application/octet-stream")

        var body = Data()
        for (name, value) in fields {
            let safeName = sanitizeHeaderToken(name, fallback: "field")
            body.append(Data("--\(safeBoundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(safeName)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        body.append(Data("--\(safeBoundary)\r\n".utf8))
        let disposition = "Content-Disposition: form-data; name=\"\(safeField)\"; filename=\"\(safeFileName)\"\r\n"
        body.append(Data(disposition.utf8))
        body.append(Data("Content-Type: \(safeMime)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(safeBoundary)--\r\n".utf8))

        return ("multipart/form-data; boundary=\(safeBoundary)", body)
    }

    private static func sanitizeHeaderToken(_ raw: String, fallback: String) -> String {
        let cleaned = raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) { return false }
            if scalar == "\"" || scalar == "\\" { return false }
            return true
        }
        let result = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? fallback : result
    }
}
