import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct IMAPLoadResult: Sendable {
    let messages: [MailMessage]
    let reusedSession: Bool
}

struct IMAPClient {
    static func validateLogin(_ config: IMAPConfig) async throws {
        try await Task.detached {
            let connection = try IMAPConnection(config: config)
            defer { connection.close() }
            try connection.login()
            try? connection.logout()
        }.value
    }

    static func listMessages(config: IMAPConfig, top: Int, pages: Int) async throws -> IMAPLoadResult {
        let identity = IMAPSessionPool.sessionIdentity(for: config)
        let session = await IMAPSessionPool.shared.session(for: identity)
        return try await session.listMessages(config: config, top: top, pages: pages)
    }

}

private actor IMAPSessionPool {
    static let shared = IMAPSessionPool()
    static let maximumRetainedSessions = 6

    private var sessions: [String: IMAPSession] = [:]
    private var identitiesByRecentUse: [String] = []

    static func sessionIdentity(for config: IMAPConfig) -> String {
        let authentication: String
        switch config.authentication {
        case .oauth2:
            authentication = "oauth2"
        case .password(let password):
            authentication = "password:\(password.hashValue)"
        }
        return "\(config.server.lowercased()):\(config.port)|\(config.emailAddress.lowercased())|\(authentication)"
    }

    func session(for identity: String) -> IMAPSession {
        identitiesByRecentUse.removeAll { $0 == identity }
        identitiesByRecentUse.append(identity)

        if let existing = sessions[identity] {
            return existing
        }

        let created = IMAPSession()
        sessions[identity] = created
        while identitiesByRecentUse.count > Self.maximumRetainedSessions {
            let evicted = identitiesByRecentUse.removeFirst()
            sessions.removeValue(forKey: evicted)?.closeWhenIdle()
        }
        return created
    }
}

/// One mailbox identity per session. State is confined to `queue`, so distinct
/// mailboxes read in parallel while the same mailbox stays strictly serialized
/// and can never reuse another mailbox's authenticated connection.
private final class IMAPSession: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "com.evans.microsoft-mail-reader.imap-session",
        qos: .userInitiated
    )
    private var connection: IMAPConnection?
    private var selectedMailbox = ""

    func listMessages(config: IMAPConfig, top: Int, pages: Int) async throws -> IMAPLoadResult {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(
                        returning: try self.listMessagesOnQueue(config: config, top: top, pages: pages)
                    )
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func closeWhenIdle() {
        queue.async {
            self.reset()
        }
    }

    private func listMessagesOnQueue(config: IMAPConfig, top: Int, pages: Int) throws -> IMAPLoadResult {
        do {
            return try performList(config: config, top: top, pages: pages)
        } catch {
            reset()
            guard Self.shouldRetry(error) else {
                throw error
            }
            return try performList(config: config, top: top, pages: pages)
        }
    }

    private static func shouldRetry(_ error: Error) -> Bool {
        if let mailError = error as? MailReaderError,
           case .authentication = mailError {
            return false
        }
        return true
    }

    private func performList(config: IMAPConfig, top: Int, pages: Int) throws -> IMAPLoadResult {
        let reusedConnection = connection != nil
        let activeConnection: IMAPConnection
        if let connection {
            activeConnection = connection
        } else {
            reset()
            let newConnection = try IMAPConnection(config: config)
            try newConnection.login()
            connection = newConnection
            activeConnection = newConnection
        }

        if selectedMailbox != config.mailbox {
            try activeConnection.selectMailbox(config.mailbox)
            selectedMailbox = config.mailbox
        }

        let uids = try activeConnection.searchUIDs(unreadOnly: config.unreadOnly)
        guard !uids.isEmpty else {
            return IMAPLoadResult(messages: [], reusedSession: reusedConnection)
        }

        let limit = max(1, min(top, 50)) * max(1, min(pages, 5))
        let selectedUIDs = Array(uids.suffix(limit).reversed())
        let messages = try activeConnection.fetchMessages(uids: selectedUIDs, includeBody: config.includeBody)
        return IMAPLoadResult(messages: messages, reusedSession: reusedConnection)
    }

    private func reset() {
        connection?.close()
        connection = nil
        selectedMailbox = ""
    }
}

private struct IMAPResponse {
    var lines: [String]
    var literals: [Data]

    var text: String {
        lines.joined(separator: "\n")
    }
}

private final class IMAPConnection {
    private let config: IMAPConfig
    private let input: InputStream
    private let output: OutputStream
    private var commandIndex = 0
    private var isClosed = false

    init(config: IMAPConfig) throws {
        self.config = config
        var inputStream: InputStream?
        var outputStream: OutputStream?
        Stream.getStreamsToHost(withName: config.server, port: config.port, inputStream: &inputStream, outputStream: &outputStream)
        guard let inputStream, let outputStream else {
            throw MailReaderError.api("无法创建 IMAP 连接")
        }
        input = inputStream
        output = outputStream
        input.setProperty(StreamSocketSecurityLevel.negotiatedSSL.rawValue, forKey: .socketSecurityLevelKey)
        output.setProperty(StreamSocketSecurityLevel.negotiatedSSL.rawValue, forKey: .socketSecurityLevelKey)
        input.open()
        output.open()

        let greeting = try readLine()
        guard greeting.hasPrefix("* OK") || greeting.hasPrefix("* PREAUTH") else {
            throw MailReaderError.api("IMAP 服务器拒绝连接: \(greeting)")
        }
    }

    func close() {
        guard !isClosed else {
            return
        }
        input.close()
        output.close()
        isClosed = true
    }

    func login() throws {
        switch config.authentication {
        case .oauth2(let accessToken):
            let payload = "user=\(config.emailAddress)\u{01}auth=Bearer \(accessToken)\u{01}\u{01}"
            let encoded = Data(payload.utf8).base64EncodedString()
            let response = try sendCommand("AUTHENTICATE XOAUTH2 \(encoded)", abortOnContinuation: true)
            guard responseSucceeded(response) else {
                throw MailReaderError.authentication("IMAP OAuth2 登录失败。请确认 Refresh Token 已授权 IMAP.AccessAsUser.All，并在 Outlook 设置中启用 IMAP。")
            }
        case .password(let password):
            let response = try sendCommand("LOGIN \(quote(config.emailAddress)) \(quote(password))")
            guard responseSucceeded(response) else {
                throw MailReaderError.authentication("服务器已连接，但拒绝账号密码登录。Microsoft 邮箱请改选 OAuth2；其他邮箱请确认密码或应用专用密码正确。")
            }
        }
    }

    func logout() throws {
        _ = try sendCommand("LOGOUT")
    }

    func selectMailbox(_ mailbox: String) throws {
        let response = try sendCommand("SELECT \(quote(mailbox))")
        try requireOK(response, action: "选择邮箱文件夹")
    }

    func searchUIDs(unreadOnly: Bool) throws -> [Int] {
        let response = try sendCommand("UID SEARCH \(unreadOnly ? "UNSEEN" : "ALL")")
        try requireOK(response, action: "搜索邮件")
        guard let searchLine = response.lines.first(where: { $0.uppercased().hasPrefix("* SEARCH") }) else {
            return []
        }
        return searchLine
            .split(separator: " ")
            .dropFirst(2)
            .compactMap { Int($0) }
    }

    func fetchMessages(uids: [Int], includeBody: Bool) throws -> [MailMessage] {
        guard !uids.isEmpty else {
            return []
        }
        let fetchItems = includeBody
            ? "UID FLAGS INTERNALDATE BODY.PEEK[]<0.500000>"
            : "UID FLAGS INTERNALDATE BODY.PEEK[HEADER]"
        let uidSet = uids.map(String.init).joined(separator: ",")
        let response = try sendCommand("UID FETCH \(uidSet) (\(fetchItems))")
        try requireOK(response, action: "读取邮件")

        let metadataLines = response.lines.filter { line in
            line.uppercased().contains(" FETCH (") && uid(fromFetchLine: line) != nil
        }
        guard metadataLines.count == response.literals.count else {
            throw MailReaderError.api("IMAP 批量读取返回不完整：收到 \(metadataLines.count) 条元数据和 \(response.literals.count) 封邮件内容")
        }

        var messagesByUID: [Int: MailMessage] = [:]
        for (metadata, literal) in zip(metadataLines, response.literals) {
            guard let uid = uid(fromFetchLine: metadata) else {
                continue
            }
            let split = includeBody ? MailMIME.splitRawMessage(literal) : nil
            let headerData = split?.headerData ?? literal
            let bodyData = split?.body ?? Data()
            let headerText = MailMIME.string(from: headerData, charset: "utf-8")
            let headers = MailMIME.headers(from: headerText)
            let subject = MailMIME.decodeHeaderValue(headers["subject"] ?? "")
            let sender = MailMIME.decodeHeaderValue(headers["from"] ?? "")
            let content = includeBody
                ? MailMIME.messageContent(
                    headerText: headerText,
                    bodyData: bodyData,
                    allowRemoteImages: config.allowRemoteImages
                )
                : (text: "", html: "")
            let preview = includeBody ? MailMIME.compactText(content.text, limit: 220) : ""
            let received = MailMIME.isoDate(responseText: metadata, headerDate: headers["date"])

            messagesByUID[uid] = MailMessage(
                id: "imap-\(config.emailAddress)-\(uid)",
                receivedDateTime: received,
                subject: subject.isEmpty ? "(no subject)" : subject,
                sender: sender,
                isRead: metadata.uppercased().contains("\\SEEN"),
                webLink: "",
                bodyPreview: preview,
                body: includeBody ? content.text : "",
                bodyHTML: includeBody ? content.html : ""
            )
        }
        return uids.compactMap { messagesByUID[$0] }
    }

    private func uid(fromFetchLine line: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)\bUID\s+(\d+)\b"#) else {
            return nil
        }
        let nsLine = line as NSString
        guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)) else {
            return nil
        }
        return Int(nsLine.substring(with: match.range(at: 1)))
    }

    private func sendCommand(_ command: String, abortOnContinuation: Bool = false) throws -> IMAPResponse {
        commandIndex += 1
        let tag = String(format: "A%04d", commandIndex)
        try write("\(tag) \(command)\r\n")
        return try readTaggedResponse(tag: tag, abortOnContinuation: abortOnContinuation)
    }

    private func readTaggedResponse(tag: String, abortOnContinuation: Bool = false) throws -> IMAPResponse {
        var lines: [String] = []
        var literals: [Data] = []

        while true {
            let line = try readLine()
            lines.append(line)
            if abortOnContinuation && line.hasPrefix("+") {
                try write("\r\n")
                continue
            }
            if let length = literalLength(in: line) {
                literals.append(try readData(byteCount: length))
            }
            if line.hasPrefix("\(tag) ") {
                return IMAPResponse(lines: lines, literals: literals)
            }
        }
    }

    private func requireOK(_ response: IMAPResponse, action: String) throws {
        guard responseSucceeded(response) else {
            throw MailReaderError.api("\(action)失败: \(response.lines.last ?? response.text)")
        }
    }

    private func responseSucceeded(_ response: IMAPResponse) -> Bool {
        guard let tagged = response.lines.last else {
            return false
        }
        return tagged.uppercased().contains(" OK")
    }

    private func write(_ text: String) throws {
        let data = Data(text.utf8)
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return
            }
            var sent = 0
            while sent < data.count {
                let written = output.write(base.advanced(by: sent), maxLength: data.count - sent)
                if written < 0 {
                    throw MailReaderError.api("IMAP 写入失败: \(output.streamError?.localizedDescription ?? "unknown")")
                }
                if written == 0 {
                    throw MailReaderError.api("IMAP 写入中断")
                }
                sent += written
            }
        }
    }

    private func readLine() throws -> String {
        var bytes: [UInt8] = []
        while true {
            let byte = try readByte()
            bytes.append(byte)
            if byte == 10 {
                break
            }
            if bytes.count > 16_384 {
                throw MailReaderError.api("IMAP 响应行过长")
            }
        }
        return String(decoding: bytes, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
    }

    private func readByte() throws -> UInt8 {
        var byte: UInt8 = 0
        let count = input.read(&byte, maxLength: 1)
        if count < 0 {
            throw MailReaderError.api("IMAP 读取失败: \(input.streamError?.localizedDescription ?? "unknown")")
        }
        if count == 0 {
            throw MailReaderError.api("IMAP 连接已关闭")
        }
        return byte
    }

    private func readData(byteCount: Int) throws -> Data {
        var data = Data(count: byteCount)
        try data.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return
            }
            var received = 0
            while received < byteCount {
                let count = input.read(base.advanced(by: received), maxLength: byteCount - received)
                if count < 0 {
                    throw MailReaderError.api("IMAP literal 读取失败: \(input.streamError?.localizedDescription ?? "unknown")")
                }
                if count == 0 {
                    throw MailReaderError.api("IMAP literal 读取中断")
                }
                received += count
            }
        }
        return data
    }

    private func quote(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private func literalLength(in line: String) -> Int? {
        guard line.hasSuffix("}"), let open = line.lastIndex(of: "{") else {
            return nil
        }
        let raw = line[line.index(after: open)..<line.index(before: line.endIndex)]
        return Int(raw)
    }
}
