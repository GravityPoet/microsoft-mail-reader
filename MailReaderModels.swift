import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Shared defaults for the whole app target.
let appName = "Microsoft Mail Reader"
let thirdPartyDisclaimer = "独立第三方工具，与 Microsoft 无隶属、授权或背书关系"
let defaultScope = "https://graph.microsoft.com/Mail.Read"
let defaultIMAPScope = "https://outlook.office.com/IMAP.AccessAsUser.All offline_access"
let graphBaseURL = "https://graph.microsoft.com/v1.0"
let defaultIMAPServer = "outlook.office365.com"
let defaultIMAPPort = 993
let defaultClientID = "9e5f94bc-e8a4-4e73-b8be-63364c29d753"
let placeholderClientID = "00000000-0000-0000-0000-000000000000"
let placeholderRefreshToken = "PASTE_REFRESH_TOKEN_HERE"

func runtimeCredential(_ value: String) -> String {
    value
}

enum MailReadMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case graph
    case imap

    var id: String { rawValue }

    var label: String {
        switch self {
        case .graph:
            return "Graph"
        case .imap:
            return "IMAP"
        }
    }
}

enum MailReadPreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case graph
    case imap

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic:
            return "自动"
        case .graph:
            return "仅 Graph"
        case .imap:
            return "仅 IMAP"
        }
    }
}

enum IMAPAuthenticationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case oauth2
    case password

    var id: String { rawValue }

    var label: String {
        switch self {
        case .oauth2:
            return "OAuth2"
        case .password:
            return "账号密码"
        }
    }
}

enum MicrosoftSignInBrowser: String, Codable, CaseIterable, Identifiable, Sendable {
    case systemDefault = "system-default"
    case cloakPicker = "cloak-picker"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .systemDefault:
            return "系统默认浏览器"
        case .cloakPicker:
            return "Cloak Picker 账号"
        }
    }

    var systemImage: String {
        switch self {
        case .systemDefault:
            return "safari"
        case .cloakPicker:
            return "person.crop.circle.badge.checkmark"
        }
    }

    var unavailableMessage: String {
        switch self {
        case .systemDefault:
            return "仍未能打开 Microsoft 登录网页，请检查默认浏览器后重试"
        case .cloakPicker:
            return "未能通过 Cloak Picker 账号启动授权页；请确认 Cloak Picker、NoTrace 启动器和所选账号仍可用"
        }
    }
}

struct MicrosoftAuthorizationOpenPolicy {
    static let primaryBrowser = MicrosoftSignInBrowser.cloakPicker
    static let fallbackBrowsers = [MicrosoftSignInBrowser.systemDefault]

    static func shouldChooseCloakAccount(requiresInteractiveSignIn: Bool) -> Bool {
        requiresInteractiveSignIn && primaryBrowser == .cloakPicker
    }

    static func browserForSelectedCloakAccount(
        _ accountName: String?
    ) -> MicrosoftSignInBrowser? {
        accountName == nil ? nil : .cloakPicker
    }
}

enum AccountHealthStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case unknown
    case checking
    case healthy
    case authorizationRequired
    case expired
    case permissionMismatch
    case invalid
    case failed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .unknown: return "未检查"
        case .checking: return "检查中"
        case .healthy: return "正常"
        case .authorizationRequired: return "需要授权"
        case .expired: return "授权过期"
        case .permissionMismatch: return "权限不匹配"
        case .invalid: return "配置无效"
        case .failed: return "失败"
        }
    }

    var requiresInteractiveReauthentication: Bool {
        self == .authorizationRequired || self == .expired || self == .permissionMismatch
    }
}

struct MailConfig: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let clientID: String
    let refreshToken: String
    let tenant: String
    let scope: String
    let clientSecret: String?
    let cacheFile: URL

    var description: String {
        "MailConfig(clientID: \(clientID), refreshToken: <已隐藏>, tenant: \(tenant), scope: \(scope), clientSecret: <已隐藏>)"
    }

    var debugDescription: String { description }
}

enum IMAPAuthentication: Sendable {
    case oauth2(accessToken: String)
    case password(String)
}

struct IMAPConfig: Sendable {
    let emailAddress: String
    let authentication: IMAPAuthentication
    let server: String
    let port: Int
    let mailbox: String
    let unreadOnly: Bool
    let includeBody: Bool
    let allowRemoteImages: Bool
}

struct MailAccountProfile: Identifiable, Codable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    var id: String
    var name: String
    var readPreference: MailReadPreference
    var readMode: MailReadMode
    var clientID: String
    var tenant: String
    var scope: String
    var clientSecret: String
    var refreshToken: String
    var emailAddress: String
    var imapAuthenticationMode: IMAPAuthenticationMode
    var imapPassword: String
    var imapServer: String
    var imapPort: Int
    var healthStatus: AccountHealthStatus
    var lastCheckedAt: Date?
    var lastErrorSummary: String
    var lastMessageCount: Int?

    var displayName: String {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEmail = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanEmail.isEmpty,
           cleanName.isEmpty || AccountNamePolicy.isAutoGeneratedPlaceholder(cleanName) {
            return cleanEmail
        }
        if !cleanName.isEmpty {
            return cleanName
        }
        return clientID.isEmpty ? "未命名账号" : String(clientID.prefix(8))
    }

    var description: String {
        "MailAccountProfile(id: \(id), name: \(displayName), emailAddress: \(emailAddress), clientSecret: <已隐藏>, refreshToken: <已隐藏>, imapPassword: <已隐藏>, healthStatus: \(healthStatus.rawValue))"
    }

    var debugDescription: String { description }

    init(
        id: String,
        name: String,
        readPreference: MailReadPreference = .automatic,
        readMode: MailReadMode = .graph,
        clientID: String,
        tenant: String,
        scope: String,
        clientSecret: String,
        refreshToken: String,
        emailAddress: String = "",
        imapAuthenticationMode: IMAPAuthenticationMode = .oauth2,
        imapPassword: String = "",
        imapServer: String = defaultIMAPServer,
        imapPort: Int = defaultIMAPPort,
        healthStatus: AccountHealthStatus = .unknown,
        lastCheckedAt: Date? = nil,
        lastErrorSummary: String = "",
        lastMessageCount: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.readPreference = readPreference
        self.readMode = readMode
        self.clientID = clientID
        self.tenant = tenant
        self.scope = scope
        self.clientSecret = clientSecret
        self.refreshToken = refreshToken
        self.emailAddress = emailAddress
        self.imapAuthenticationMode = imapAuthenticationMode
        self.imapPassword = imapPassword
        self.imapServer = imapServer
        self.imapPort = imapPort
        self.healthStatus = healthStatus
        self.lastCheckedAt = lastCheckedAt
        self.lastErrorSummary = lastErrorSummary
        self.lastMessageCount = lastMessageCount
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case readPreference
        case readMode
        case clientID
        case tenant
        case scope
        case clientSecret
        case refreshToken
        case emailAddress
        case imapAuthenticationMode
        case imapPassword
        case imapServer
        case imapPort
        case healthStatus
        case lastCheckedAt
        case lastErrorSummary
        case lastMessageCount
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        readPreference = try container.decodeIfPresent(MailReadPreference.self, forKey: .readPreference) ?? .automatic
        readMode = try container.decodeIfPresent(MailReadMode.self, forKey: .readMode) ?? .graph
        clientID = try container.decodeIfPresent(String.self, forKey: .clientID) ?? ""
        tenant = try container.decodeIfPresent(String.self, forKey: .tenant) ?? "common"
        scope = try container.decodeIfPresent(String.self, forKey: .scope) ?? defaultScope
        clientSecret = try container.decodeIfPresent(String.self, forKey: .clientSecret) ?? ""
        refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken) ?? ""
        emailAddress = try container.decodeIfPresent(String.self, forKey: .emailAddress) ?? ""
        imapPassword = try container.decodeIfPresent(String.self, forKey: .imapPassword) ?? ""
        imapServer = try container.decodeIfPresent(String.self, forKey: .imapServer) ?? defaultIMAPServer
        imapPort = try container.decodeIfPresent(Int.self, forKey: .imapPort) ?? defaultIMAPPort
        healthStatus = try container.decodeIfPresent(AccountHealthStatus.self, forKey: .healthStatus) ?? .unknown
        lastCheckedAt = try container.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        lastErrorSummary = try container.decodeIfPresent(String.self, forKey: .lastErrorSummary) ?? ""
        lastMessageCount = try container.decodeIfPresent(Int.self, forKey: .lastMessageCount)
        if let savedMode = try container.decodeIfPresent(IMAPAuthenticationMode.self, forKey: .imapAuthenticationMode) {
            imapAuthenticationMode = savedMode
        } else if readMode == .imap,
                  imapServer.lowercased() == defaultIMAPServer,
                  UUID(uuidString: clientID) != nil,
                  refreshToken.count >= 40 {
            imapAuthenticationMode = .oauth2
        } else {
            imapAuthenticationMode = .password
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(readPreference, forKey: .readPreference)
        try container.encode(readMode, forKey: .readMode)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(tenant, forKey: .tenant)
        try container.encode(scope, forKey: .scope)
        try container.encode(emailAddress, forKey: .emailAddress)
        try container.encode(imapAuthenticationMode, forKey: .imapAuthenticationMode)
        try container.encode(imapServer, forKey: .imapServer)
        try container.encode(imapPort, forKey: .imapPort)
        try container.encode(healthStatus, forKey: .healthStatus)
        try container.encodeIfPresent(lastCheckedAt, forKey: .lastCheckedAt)
        try container.encode(lastErrorSummary, forKey: .lastErrorSummary)
        try container.encodeIfPresent(lastMessageCount, forKey: .lastMessageCount)
    }
}

struct MailAccountStorePayload: Codable, Sendable {
    var selectedAccountID: String?
    var accounts: [MailAccountProfile]
}

enum CredentialStorageMode: String, CaseIterable, Identifiable, Sendable {
    case localFile = "local-file"
    case keychain

    var id: String { rawValue }

    var label: String {
        switch self {
        case .localFile: return "本地文件"
        case .keychain: return "钥匙串"
        }
    }
}

struct MailMessage: Identifiable, Hashable, Sendable {
    let id: String
    let receivedDateTime: String
    let subject: String
    let sender: String
    let isRead: Bool
    let webLink: String
    let bodyPreview: String
    let body: String
    let bodyHTML: String
}

struct MessageSelectionPolicy {
    static func selectionAfterReload(previousID: String?, loadedIDs: Set<String>) -> String? {
        guard let previousID, loadedIDs.contains(previousID) else {
            return nil
        }
        return previousID
    }
}

private enum MailTimeFormatter {
    static func utc8Display(_ rawValue: String) -> String {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            return "时间未知"
        }
        guard let date = parseISO8601(value) else {
            return value
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 8 * 60 * 60)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "UTC+8 \(formatter.string(from: date))"
    }

    private static func parseISO8601(_ value: String) -> Date? {
        let formats: [ISO8601DateFormatter.Options] = [
            [.withInternetDateTime, .withFractionalSeconds],
            [.withInternetDateTime]
        ]

        for options in formats {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }
}

extension MailMessage {
    var receivedUTC8Text: String {
        MailTimeFormatter.utc8Display(receivedDateTime)
    }

    var senderText: String {
        sender.isEmpty ? "发件人未知" : sender
    }

    var previewText: String {
        MailMIME.compactText(bodyPreview, limit: 220)
    }
}
