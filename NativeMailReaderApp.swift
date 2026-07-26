import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

private let appName = "Microsoft Mail Reader"
private let thirdPartyDisclaimer = "独立第三方工具，与 Microsoft 无隶属、授权或背书关系"
private let defaultScope = "https://graph.microsoft.com/Mail.Read"
private let defaultIMAPScope = "https://outlook.office.com/IMAP.AccessAsUser.All offline_access"
private let graphBaseURL = "https://graph.microsoft.com/v1.0"
private let defaultIMAPServer = "outlook.office365.com"
private let defaultIMAPPort = 993
private let defaultClientID = "9e5f94bc-e8a4-4e73-b8be-63364c29d753"
private let placeholderClientID = "00000000-0000-0000-0000-000000000000"
private let placeholderRefreshToken = "PASTE_REFRESH_TOKEN_HERE"

private func runtimeCredential(_ value: String) -> String {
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
        if !cleanName.isEmpty {
            return cleanName
        }
        if !emailAddress.isEmpty {
            return emailAddress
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

struct TokenResponse: Decodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }

    var description: String {
        "TokenResponse(accessToken: <已隐藏>, refreshToken: <已隐藏>, expiresIn: \(expiresIn.map(String.init) ?? "nil"))"
    }

    var debugDescription: String { description }
}

struct DeviceAuthorizationResponse: Decodable, Sendable {
    let deviceCode: String
    let userCode: String
    let verificationURI: String
    let expiresIn: Int
    let interval: Int?

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case expiresIn = "expires_in"
        case interval
    }
}

struct MicrosoftSignInPrompt: Equatable, Sendable {
    let userCode: String
    let verificationURL: URL
    let emailAddress: String?
}

enum MicrosoftSignInClipboardItem: Equatable, Sendable {
    case verificationCode
    case emailAddress

    var copiedStatusText: String {
        switch self {
        case .verificationCode:
            return "验证码已复制"
        case .emailAddress:
            return "邮箱已复制"
        }
    }
}

struct MicrosoftSignInClipboardPolicy {
    static func shouldClear(contents: String?, prompt: MicrosoftSignInPrompt) -> Bool {
        guard let contents else {
            return false
        }
        return contents == prompt.userCode || prompt.emailAddress == contents
    }
}

@MainActor
final class MicrosoftSignInFloatingPanelController {
    private let panelSize = NSSize(width: 470, height: 196)
    private var panel: NSPanel?
    private var hostingView: NSHostingView<MicrosoftSignInFloatingPanelView>?

    func show(
        prompt: MicrosoftSignInPrompt,
        copyCode: @escaping () -> Void,
        copyEmail: @escaping () -> Void,
        reopenPage: @escaping () -> Void,
        cancel: @escaping () -> Void
    ) {
        let rootView = MicrosoftSignInFloatingPanelView(
            prompt: prompt,
            copyCode: copyCode,
            copyEmail: copyEmail,
            reopenPage: reopenPage,
            cancel: cancel
        )
        let hostingView: NSHostingView<MicrosoftSignInFloatingPanelView>
        if let existing = self.hostingView {
            existing.rootView = rootView
            hostingView = existing
        } else {
            let created = NSHostingView(rootView: rootView)
            self.hostingView = created
            hostingView = created
        }

        let panel = self.panel ?? makePanel()
        panel.contentView = hostingView
        panel.setContentSize(panelSize)
        position(panel)
        panel.orderFrontRegardless()
    }

    func close() {
        panel?.close()
        panel = nil
        hostingView = nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.worksWhenModal = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.animationBehavior = .utilityWindow
        panel.isMovableByWindowBackground = true
        panel.isExcludedFromWindowsMenu = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel) {
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else {
            return
        }
        let visibleFrame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(
            x: visibleFrame.maxX - panelSize.width - 24,
            y: visibleFrame.maxY - panelSize.height - 24
        ))
    }
}

private struct OAuthErrorResponse: Decodable, Sendable {
    let error: String
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}

struct GraphMessagesResponse: Decodable, Sendable {
    let value: [GraphMessage]
    let nextLink: String?

    enum CodingKeys: String, CodingKey {
        case value
        case nextLink = "@odata.nextLink"
    }
}

struct GraphUserProfile: Decodable, Sendable {
    let mail: String?
    let userPrincipalName: String?

    var authenticatedEmails: [String] {
        var seen: Set<String> = []
        return [mail, userPrincipalName].compactMap { $0 }.compactMap { value in
            guard let normalized = AccountImportParser.normalizedEmail(value),
                  seen.insert(normalized).inserted else {
                return nil
            }
            return normalized
        }
    }
}

struct GraphMessage: Decodable, Sendable {
    let id: String?
    let receivedDateTime: String?
    let subject: String?
    let from: GraphSender?
    let isRead: Bool?
    let webLink: String?
    let bodyPreview: String?
    let body: GraphBody?
}

struct GraphSender: Decodable, Sendable {
    let emailAddress: GraphEmailAddress?
}

struct GraphEmailAddress: Decodable, Sendable {
    let name: String?
    let mailbox: String?

    enum CodingKeys: String, CodingKey {
        case name
        case mailbox = "address"
    }
}

struct GraphBody: Decodable, Sendable {
    let contentType: String?
    let content: String?
}

enum MailReaderError: LocalizedError {
    case config(String)
    case api(String)
    case authentication(String)
    case authorizationRequired(String)
    case modeUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .config(let message), .api(let message), .authentication(let message),
             .authorizationRequired(let message), .modeUnavailable(let message):
            return message
        }
    }

    var allowsAutomaticFallback: Bool {
        if case .modeUnavailable = self {
            return true
        }
        return false
    }
}

enum MicrosoftAPIErrorDisposition: Equatable, Sendable {
    case authentication
    case modeUnavailable
    case api
}

struct MicrosoftAPIErrorClassifier {
    static func disposition(statusCode: Int, code: String, message: String) -> MicrosoftAPIErrorDisposition {
        let normalizedCode = code.lowercased()
        let normalizedMessage = message.lowercased()
        let permissionCodes: Set<String> = [
            "consent_required",
            "insufficient_scope",
            "invalid_scope",
            "authorization_requestdenied",
            "erroraccessdenied",
            "accessdenied",
            "mailboxnotenabledforrestapi"
        ]
        let consentSignals = [
            "aadsts65001",
            "consent required",
            "has not consented",
            "grant the client application access to the requested scope",
            "insufficient privileges",
            "insufficient scope"
        ]

        if permissionCodes.contains(normalizedCode)
            || normalizedMessage.contains("aadsts70011")
            || consentSignals.contains(where: normalizedMessage.contains) {
            return .modeUnavailable
        }

        let authenticationCodes: Set<String> = [
            "invalid_grant",
            "invalid_client",
            "invalidauthenticationtoken",
            "interaction_required",
            "login_required",
            "unauthorized_client"
        ]
        if statusCode == 401 || authenticationCodes.contains(normalizedCode) {
            return .authentication
        }

        if statusCode == 403 {
            return .modeUnavailable
        }

        return .api
    }
}

struct AutomaticReadPolicy {
    static func initialMode(
        authenticationMode: IMAPAuthenticationMode,
        lastSuccessfulMode: MailReadMode,
        hasIMAPEmail: Bool
    ) -> MailReadMode {
        if authenticationMode == .password {
            return .imap
        }
        if lastSuccessfulMode == .imap && hasIMAPEmail {
            return .imap
        }
        return .graph
    }

    static func shouldFallback(after error: MailReaderError) -> Bool {
        error.allowsAutomaticFallback
    }
}

enum DeviceAuthorizationPollingDisposition: Equatable, Sendable {
    case pending
    case slowDown
    case declined
    case expired
    case invalidCode
    case fatal
}

enum MicrosoftAccountIdentityDecision: Equatable, Sendable {
    case matched(email: String)
    case mismatch(expected: String, authenticated: String?)
    case missingAuthenticatedEmail(expected: String?)
}

struct MicrosoftAccountIdentityPolicy {
    static func expectedEmail(accountName: String, emailAddress: String) -> String? {
        AccountImportParser.normalizedEmail(accountName)
            ?? AccountImportParser.normalizedEmail(emailAddress)
    }

    static func decision(
        accountName: String,
        emailAddress: String,
        authenticatedEmails: [String]
    ) -> MicrosoftAccountIdentityDecision {
        let expected = expectedEmail(accountName: accountName, emailAddress: emailAddress)
        let authenticated = authenticatedEmails.compactMap(AccountImportParser.normalizedEmail)
        guard let firstAuthenticated = authenticated.first else {
            return .missingAuthenticatedEmail(expected: expected)
        }
        guard let expected else {
            return .matched(email: firstAuthenticated)
        }
        guard authenticated.contains(expected) else {
            return .mismatch(expected: expected, authenticated: firstAuthenticated)
        }
        return .matched(email: expected)
    }

    static func verifiedEmail(
        accountName: String,
        emailAddress: String,
        authenticatedEmails: [String]
    ) throws -> String {
        switch decision(
            accountName: accountName,
            emailAddress: emailAddress,
            authenticatedEmails: authenticatedEmails
        ) {
        case .matched(let email):
            return email
        case .mismatch(let expected, let authenticated):
            throw MailReaderError.authentication(
                "Microsoft 账号不匹配：本机记录是 \(expected)，当前 Token 属于 \(authenticated ?? "无法识别")。请重新授权正确账号。"
            )
        case .missingAuthenticatedEmail(let expected):
            let target = expected.map { "（本机记录：\($0)）" } ?? ""
            throw MailReaderError.authentication(
                "Microsoft 当前用户资料没有可核对的邮箱地址\(target)，已停止读取。"
            )
        }
    }
}

struct MicrosoftSignInBinding: Equatable, Sendable {
    let accountID: String
    let accountName: String
    let emailAddress: String

    func isStillSelected(accountID currentAccountID: String) -> Bool {
        accountID == currentAccountID
    }

    func identityDecision(authenticatedEmails: [String]) -> MicrosoftAccountIdentityDecision {
        MicrosoftAccountIdentityPolicy.decision(
            accountName: accountName,
            emailAddress: emailAddress,
            authenticatedEmails: authenticatedEmails
        )
    }
}

struct AccountOperationBinding: Equatable, Sendable {
    let accountID: String

    func isStillSelected(accountID currentAccountID: String) -> Bool {
        accountID == currentAccountID
    }
}

struct AccountOperationMutationPolicy {
    static func canApply(
        binding: AccountOperationBinding,
        selectedAccountID: String,
        operationID: UUID,
        currentOperationID: UUID?
    ) -> Bool {
        binding.isStillSelected(accountID: selectedAccountID)
            && operationID == currentOperationID
    }
}

struct MicrosoftAuthenticationPolicy {
    private static let passwordUnsupportedServers: Set<String> = [
        "outlook.office365.com",
        "imap-mail.outlook.com"
    ]

    static func passwordAuthenticationIsSupported(server: String) -> Bool {
        let normalized = server.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !passwordUnsupportedServers.contains(normalized)
    }

    static func graphAccessScope(graphScope: String) -> String {
        var scopes = graphScope
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let userReadScope = "https://graph.microsoft.com/User.Read"
        if !scopes.contains(where: { $0.caseInsensitiveCompare(userReadScope) == .orderedSame }) {
            scopes.append(userReadScope)
        }
        return scopes.joined(separator: " ")
    }

    static func graphRefreshScope(
        graphScope: String,
        mailboxUserPrincipalName: String?
    ) -> String {
        guard mailboxUserPrincipalName == nil else {
            return graphScope
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
                .joined(separator: " ")
        }
        return graphAccessScope(graphScope: graphScope)
    }

    static func deviceAuthorizationScope(graphScope: String) -> String {
        var scopes = graphAccessScope(graphScope: graphScope)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        if !scopes.contains(where: { $0.caseInsensitiveCompare("offline_access") == .orderedSame }) {
            scopes.append("offline_access")
        }
        return scopes.joined(separator: " ")
    }

    static func trustedVerificationURL(_ rawValue: String) -> URL? {
        guard let url = URL(string: rawValue),
              url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased(),
              host == "microsoft.com" || host.hasSuffix(".microsoft.com") else {
            return nil
        }
        return url
    }

    static func pollingDisposition(errorCode: String) -> DeviceAuthorizationPollingDisposition {
        switch errorCode.lowercased() {
        case "authorization_pending":
            return .pending
        case "slow_down":
            return .slowDown
        case "authorization_declined":
            return .declined
        case "expired_token":
            return .expired
        case "bad_verification_code":
            return .invalidCode
        default:
            return .fatal
        }
    }

    static func shouldStartWebSignIn(
        authenticationMode: IMAPAuthenticationMode,
        server: String,
        refreshToken: String
    ) -> Bool {
        let hasRefreshToken = hasUsableRefreshToken(refreshToken)
        switch authenticationMode {
        case .oauth2:
            return !hasRefreshToken
        case .password:
            return !passwordAuthenticationIsSupported(server: server) && !hasRefreshToken
        }
    }

    static func hasUsableRefreshToken(_ refreshToken: String) -> Bool {
        refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).count >= 40
    }

    static func effectiveAuthenticationMode(
        readPreference: MailReadPreference,
        configuredMode: IMAPAuthenticationMode
    ) -> IMAPAuthenticationMode {
        readPreference == .graph ? .oauth2 : configuredMode
    }

    static func requiresInteractiveSignIn(
        readPreference: MailReadPreference,
        authenticationMode: IMAPAuthenticationMode,
        server: String,
        refreshToken: String
    ) -> Bool {
        if readPreference == .graph {
            return !hasUsableRefreshToken(refreshToken)
        }
        return shouldStartWebSignIn(
            authenticationMode: authenticationMode,
            server: server,
            refreshToken: refreshToken
        )
    }

    static func requiresInteractiveSignIn(
        healthStatus: AccountHealthStatus?,
        readPreference: MailReadPreference,
        authenticationMode: IMAPAuthenticationMode,
        server: String,
        storedRefreshToken: String,
        enteredRefreshToken: String
    ) -> Bool {
        let enteredToken = enteredRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if requiresInteractiveSignIn(
            readPreference: readPreference,
            authenticationMode: authenticationMode,
            server: server,
            refreshToken: enteredToken
        ) {
            return true
        }

        let storedToken = storedRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if enteredToken != storedToken {
            return false
        }
        return healthStatus == .expired || healthStatus == .permissionMismatch
    }

    static func authorizationStatusLabel(refreshToken: String) -> String {
        hasUsableRefreshToken(refreshToken) ? "已保存" : "需要授权"
    }

    static func authorizationStatusLabel(
        healthStatus: AccountHealthStatus?,
        storedRefreshToken: String,
        enteredRefreshToken: String
    ) -> String {
        let enteredToken = enteredRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasUsableRefreshToken(enteredToken) else {
            return "需要授权"
        }

        let storedToken = storedRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if enteredToken != storedToken || healthStatus == .authorizationRequired {
            return "待验证"
        }
        switch healthStatus {
        case .expired:
            return "需要重新授权"
        case .permissionMismatch:
            return "需要补充授权"
        default:
            return "已保存"
        }
    }
}

extension MailAccountProfile {
    var requiresMicrosoftInteractiveSignIn: Bool {
        MicrosoftAuthenticationPolicy.requiresInteractiveSignIn(
            healthStatus: healthStatus,
            readPreference: readPreference,
            authenticationMode: imapAuthenticationMode,
            server: imapServer,
            storedRefreshToken: refreshToken,
            enteredRefreshToken: refreshToken
        )
    }
}

struct CloakPickerAccount: Identifiable, Hashable, Sendable {
    let name: String

    var id: String { name }
}

struct CloakPickerPolicy {
    static let pickerBundleIdentifier = "local.cloak.picker"

    static func suggestedAccountName(accountName: String, emailAddress: String) -> String? {
        for candidate in [accountName, emailAddress] {
            guard AccountImportParser.normalizedEmail(candidate) != nil,
                  let normalized = normalizedAccountName(candidate) else {
                continue
            }
            return normalized
        }
        return nil
    }

    static func normalizedAccountName(_ rawValue: String?) -> String? {
        guard let rawValue else {
            return nil
        }
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._@+-".unicodeScalars)
        guard !value.isEmpty,
              value != "main",
              !value.hasPrefix("."),
              !value.hasSuffix("."),
              !value.contains(".."),
              value.unicodeScalars.allSatisfy(allowed.contains) else {
            return nil
        }
        return value
    }

    static func accountBaseURL(homeDirectory: URL) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("NoTrace Browser/Accounts", isDirectory: true)
    }

    static func launcherScriptURL(homeDirectory: URL) -> URL {
        homeDirectory
            .appendingPathComponent("Tools/AI-tools/notrace-browser", isDirectory: true)
            .appendingPathComponent("packaging/launch-account.sh", isDirectory: false)
    }

    static func launchArguments(
        accountName: String,
        verificationURL: URL,
        launcherScriptURL: URL
    ) -> [String]? {
        guard let normalizedName = normalizedAccountName(accountName),
              MicrosoftAuthenticationPolicy.trustedVerificationURL(verificationURL.absoluteString) != nil else {
            return nil
        }
        return [launcherScriptURL.path, normalizedName, verificationURL.absoluteString]
    }

    static func launchEnvironment(
        source: [String: String],
        homeDirectory: URL,
        repositoryURL: URL,
        accountBaseURL: URL
    ) -> [String: String] {
        let allowedKeys = [
            "LANG",
            "LC_ALL",
            "LOGNAME",
            "TMPDIR",
            "TZ",
            "USER",
            "CLOAK_ALLOW_PRIVACY_FAIL",
            "CLOAK_BROWSER_BIN",
            "CLOAK_BROWSER_ROOT",
            "CLOAK_COMPANION_PAGE_SPOOF",
            "CLOAK_EXTRA_EXTENSIONS",
            "CLOAK_EXTRA_EXTENSIONS_DIR",
            "CLOAK_JS_FINGERPRINT",
            "CLOAK_PREFLIGHT",
            "CLOAK_RELAY_SUPERVISOR_BIN",
            "CLOAK_SKIP_GEO",
            "LOCALE"
        ]
        var environment = source.filter { allowedKeys.contains($0.key) }
        environment["HOME"] = homeDirectory.path
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        environment["CLOAK_REPO_ROOT"] = repositoryURL.path
        environment["CLOAK_ACCOUNT_BASE"] = accountBaseURL.path
        return environment
    }
}

enum CloakPickerIntegrationError: LocalizedError {
    case accountStoreUnavailable
    case accountUnavailable
    case launcherUnavailable
    case untrustedVerificationURL

    var errorDescription: String? {
        switch self {
        case .accountStoreUnavailable:
            return "未找到 Cloak Picker 账号目录"
        case .accountUnavailable:
            return "所选 Cloak Picker 账号不存在、已归档或名称不合法"
        case .launcherUnavailable:
            return "未找到 NoTrace 的 Cloak 账号启动器"
        case .untrustedVerificationURL:
            return "Microsoft 登录地址未通过安全校验"
        }
    }
}

struct CloakPickerIntegration {
    static func listAccounts(
        fileManager: FileManager = .default,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> [CloakPickerAccount] {
        let accountBaseURL = CloakPickerPolicy.accountBaseURL(homeDirectory: homeDirectory)
        var isDirectory: ObjCBool = false
        let accountBaseValues = try? accountBaseURL.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard fileManager.fileExists(atPath: accountBaseURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              accountBaseValues?.isSymbolicLink != true else {
            throw CloakPickerIntegrationError.accountStoreUnavailable
        }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey]
        return try fileManager
            .contentsOfDirectory(
                at: accountBaseURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            )
            .compactMap { url -> CloakPickerAccount? in
                let values = try? url.resourceValues(forKeys: keys)
                guard values?.isDirectory == true,
                      values?.isSymbolicLink != true,
                      values?.isHidden != true,
                      let name = CloakPickerPolicy.normalizedAccountName(url.lastPathComponent),
                      !fileManager.fileExists(atPath: url.appendingPathComponent(".cloak-trashed").path),
                      !fileManager.fileExists(atPath: url.appendingPathComponent(".cloak-archived").path) else {
                    return nil
                }
                return CloakPickerAccount(name: name)
            }
            .sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    @MainActor
    static func openPicker(fileManager: FileManager = .default) -> Bool {
        let canonicalURL = URL(fileURLWithPath: "/Applications/Cloak Picker.app", isDirectory: true)
        let applicationURL = fileManager.fileExists(atPath: canonicalURL.path)
            ? canonicalURL
            : NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: CloakPickerPolicy.pickerBundleIdentifier
            )
        guard let applicationURL else {
            return false
        }
        return NSWorkspace.shared.open(applicationURL)
    }

    @MainActor
    static func makeLaunchProcess(
        accountName: String,
        verificationURL: URL,
        fileManager: FileManager = .default,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> Process {
        guard MicrosoftAuthenticationPolicy.trustedVerificationURL(verificationURL.absoluteString) != nil else {
            throw CloakPickerIntegrationError.untrustedVerificationURL
        }

        let accountBaseURL = CloakPickerPolicy.accountBaseURL(homeDirectory: homeDirectory)
        let accountBaseValues = try? accountBaseURL.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard accountBaseValues?.isSymbolicLink != true else {
            throw CloakPickerIntegrationError.accountStoreUnavailable
        }
        guard let normalizedName = CloakPickerPolicy.normalizedAccountName(accountName) else {
            throw CloakPickerIntegrationError.accountUnavailable
        }
        let accountURL = accountBaseURL.appendingPathComponent(normalizedName, isDirectory: true)
        var isDirectory: ObjCBool = false
        let accountValues = try? accountURL.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard fileManager.fileExists(atPath: accountURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              accountValues?.isSymbolicLink != true,
              !fileManager.fileExists(atPath: accountURL.appendingPathComponent(".cloak-trashed").path),
              !fileManager.fileExists(atPath: accountURL.appendingPathComponent(".cloak-archived").path) else {
            throw CloakPickerIntegrationError.accountUnavailable
        }

        let launcherURL = CloakPickerPolicy.launcherScriptURL(homeDirectory: homeDirectory)
        let launcherValues = try? launcherURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        )
        guard launcherValues?.isRegularFile == true,
              launcherValues?.isSymbolicLink != true,
              fileManager.isExecutableFile(atPath: launcherURL.path),
              let arguments = CloakPickerPolicy.launchArguments(
                accountName: normalizedName,
                verificationURL: verificationURL,
                launcherScriptURL: launcherURL
              ) else {
            throw CloakPickerIntegrationError.launcherUnavailable
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = arguments
        let repositoryURL = launcherURL.deletingLastPathComponent().deletingLastPathComponent()
        process.currentDirectoryURL = repositoryURL
        process.environment = CloakPickerPolicy.launchEnvironment(
            source: ProcessInfo.processInfo.environment,
            homeDirectory: homeDirectory,
            repositoryURL: repositoryURL,
            accountBaseURL: accountBaseURL
        )
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }
}

struct MicrosoftBrowserLauncher {
    @MainActor
    static func open(_ url: URL, using browser: MicrosoftSignInBrowser) async -> Bool {
        guard MicrosoftAuthenticationPolicy.trustedVerificationURL(url.absoluteString) != nil else {
            return false
        }
        guard browser == .systemDefault else {
            return false
        }
        return NSWorkspace.shared.open(url)
    }
}

struct SaveAndLoadWorkflow {
    static func run<Result>(
        validate: () async throws -> Void,
        load: () async throws -> Result
    ) async rethrows -> Result {
        try await validate()
        return try await load()
    }
}

struct AccountNamePolicy {
    static let maximumLength = 80

    static func normalized(_ value: String) -> String? {
        let cleanName = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty,
              cleanName.count <= maximumLength,
              !cleanName.contains("\n"),
              !cleanName.contains("\r"),
              !cleanName.contains("\0") else {
            return nil
        }
        return cleanName
    }
}

struct AccountCredentialPayload: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    var clientSecret: String
    var refreshToken: String
    var imapPassword: String

    static let empty = AccountCredentialPayload(clientSecret: "", refreshToken: "", imapPassword: "")

    init(clientSecret: String, refreshToken: String, imapPassword: String) {
        self.clientSecret = clientSecret
        self.refreshToken = refreshToken
        self.imapPassword = imapPassword
    }

    init(account: MailAccountProfile) {
        self.init(
            clientSecret: account.clientSecret,
            refreshToken: account.refreshToken,
            imapPassword: account.imapPassword
        )
    }

    var isEmpty: Bool {
        clientSecret.isEmpty && refreshToken.isEmpty && imapPassword.isEmpty
    }

    var description: String {
        "AccountCredentialPayload(clientSecret: <已隐藏>, refreshToken: <已隐藏>, imapPassword: <已隐藏>)"
    }

    var debugDescription: String { description }

    func applying(to account: MailAccountProfile) -> MailAccountProfile {
        var hydrated = account
        hydrated.clientSecret = clientSecret
        hydrated.refreshToken = refreshToken
        hydrated.imapPassword = imapPassword
        return hydrated
    }

    func mergingNonEmpty(_ newer: AccountCredentialPayload) -> AccountCredentialPayload {
        AccountCredentialPayload(
            clientSecret: newer.clientSecret.isEmpty ? clientSecret : newer.clientSecret,
            refreshToken: newer.refreshToken.isEmpty ? refreshToken : newer.refreshToken,
            imapPassword: newer.imapPassword.isEmpty ? imapPassword : newer.imapPassword
        )
    }
}

protocol AccountCredentialVault: AnyObject {
    func loadCredentials(accountID: String) throws -> AccountCredentialPayload?
    func saveCredentials(_ credentials: AccountCredentialPayload, accountID: String) throws
    func deleteCredentials(accountID: String) throws
    func loadCredentials(accountIDs: Set<String>) throws -> [String: AccountCredentialPayload]
    func replaceCredentials(
        _ credentials: [String: AccountCredentialPayload],
        accountIDs: Set<String>
    ) throws
}

extension AccountCredentialVault {
    func loadCredentials(accountIDs: Set<String>) throws -> [String: AccountCredentialPayload] {
        var values: [String: AccountCredentialPayload] = [:]
        for accountID in accountIDs.sorted() {
            if let credentials = try loadCredentials(accountID: accountID) {
                values[accountID] = credentials
            }
        }
        return values
    }

    func replaceCredentials(
        _ credentials: [String: AccountCredentialPayload],
        accountIDs: Set<String>
    ) throws {
        for accountID in accountIDs.sorted() {
            if let value = credentials[accountID], !value.isEmpty {
                try saveCredentials(value, accountID: accountID)
            } else {
                try deleteCredentials(accountID: accountID)
            }
        }
    }
}

enum AccountCredentialVaultError: LocalizedError {
    case keychain(OSStatus)
    case invalidData
    case localFile(String)

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "无法访问 macOS 钥匙串：\(message)"
        case .invalidData:
            return "账号凭据格式无效"
        case .localFile(let message):
            return "无法访问本地凭据文件：\(message)"
        }
    }
}

final class FileAccountCredentialVault: AccountCredentialVault {
    private static let maximumFileSize = 64 * 1_024 * 1_024
    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func loadCredentials(accountID: String) throws -> AccountCredentialPayload? {
        try loadAll()[accountID]
    }

    func saveCredentials(_ credentials: AccountCredentialPayload, accountID: String) throws {
        var values = try loadAll()
        if credentials.isEmpty {
            values.removeValue(forKey: accountID)
        } else {
            values[accountID] = credentials
        }
        try writeAll(values)
    }

    func deleteCredentials(accountID: String) throws {
        var values = try loadAll()
        guard values.removeValue(forKey: accountID) != nil else {
            return
        }
        try writeAll(values)
    }

    func loadCredentials(accountIDs: Set<String>) throws -> [String: AccountCredentialPayload] {
        let values = try loadAll()
        return values.filter { accountIDs.contains($0.key) }
    }

    func replaceCredentials(
        _ credentials: [String: AccountCredentialPayload],
        accountIDs: Set<String>
    ) throws {
        var values = try loadAll()
        for accountID in accountIDs {
            if let value = credentials[accountID], !value.isEmpty {
                values[accountID] = value
            } else {
                values.removeValue(forKey: accountID)
            }
        }
        try writeAll(values)
    }

    private func loadAll() throws -> [String: AccountCredentialPayload] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return [:]
        }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            if let size = attributes[.size] as? NSNumber,
               size.intValue > Self.maximumFileSize {
                throw AccountCredentialVaultError.localFile("文件超过 64 MB 限制")
            }
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder().decode([String: AccountCredentialPayload].self, from: data)
        } catch let error as AccountCredentialVaultError {
            throw error
        } catch {
            throw AccountCredentialVaultError.localFile("内容损坏或无法读取")
        }
    }

    private func writeAll(_ values: [String: AccountCredentialPayload]) throws {
        do {
            let fileManager = FileManager.default
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(values)
            let temporaryURL = fileURL.deletingLastPathComponent()
                .appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
            defer { try? fileManager.removeItem(at: temporaryURL) }
            guard fileManager.createFile(
                atPath: temporaryURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ) else {
                throw AccountCredentialVaultError.localFile("无法创建安全临时文件")
            }
            let handle = try FileHandle(forWritingTo: temporaryURL)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            if fileManager.fileExists(atPath: fileURL.path) {
                try fileManager.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: fileURL.path
                )
                _ = try fileManager.replaceItemAt(fileURL, withItemAt: temporaryURL)
            } else {
                try fileManager.moveItem(at: temporaryURL, to: fileURL)
            }
            try fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
        } catch {
            throw AccountCredentialVaultError.localFile("写入失败")
        }
    }
}

final class KeychainAccountCredentialVault: AccountCredentialVault {
    private let service: String

    init(service: String = "com.evans.microsoft-mail-reader.native.accounts") {
        self.service = service
    }

    func loadCredentials(accountID: String) throws -> AccountCredentialPayload? {
        var query = baseQuery(accountID: accountID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw AccountCredentialVaultError.keychain(status)
        }
        guard let data = result as? Data,
              let payload = try? JSONDecoder().decode(AccountCredentialPayload.self, from: data) else {
            throw AccountCredentialVaultError.invalidData
        }
        return payload
    }

    func saveCredentials(_ credentials: AccountCredentialPayload, accountID: String) throws {
        let data = try JSONEncoder().encode(credentials)
        let query = baseQuery(accountID: accountID)
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw AccountCredentialVaultError.keychain(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw AccountCredentialVaultError.keychain(addStatus)
        }
    }

    func deleteCredentials(accountID: String) throws {
        let status = SecItemDelete(baseQuery(accountID: accountID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AccountCredentialVaultError.keychain(status)
        }
    }

    private func baseQuery(accountID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID
        ]
    }
}

final class BundledKeychainAccountCredentialVault: AccountCredentialVault {
    private static let maximumBundleSize = 64 * 1_024 * 1_024
    private let service: String
    private let bundleAccount: String

    init(
        service: String = "com.evans.microsoft-mail-reader.native.credentials.bundle",
        bundleAccount: String = "all-accounts-v1"
    ) {
        self.service = service
        self.bundleAccount = bundleAccount
    }

    func loadCredentials(accountID: String) throws -> AccountCredentialPayload? {
        try loadAll()[accountID]
    }

    func saveCredentials(_ credentials: AccountCredentialPayload, accountID: String) throws {
        var values = try loadAll()
        if credentials.isEmpty {
            values.removeValue(forKey: accountID)
        } else {
            values[accountID] = credentials
        }
        try writeAll(values)
    }

    func deleteCredentials(accountID: String) throws {
        var values = try loadAll()
        guard values.removeValue(forKey: accountID) != nil else {
            return
        }
        try writeAll(values)
    }

    func loadCredentials(accountIDs: Set<String>) throws -> [String: AccountCredentialPayload] {
        let values = try loadAll()
        return values.filter { accountIDs.contains($0.key) }
    }

    func replaceCredentials(
        _ credentials: [String: AccountCredentialPayload],
        accountIDs: Set<String>
    ) throws {
        var values = try loadAll()
        for accountID in accountIDs {
            if let value = credentials[accountID], !value.isEmpty {
                values[accountID] = value
            } else {
                values.removeValue(forKey: accountID)
            }
        }
        try writeAll(values)
    }

    private func loadAll() throws -> [String: AccountCredentialPayload] {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return [:]
        }
        guard status == errSecSuccess else {
            throw AccountCredentialVaultError.keychain(status)
        }
        guard let data = result as? Data,
              data.count <= Self.maximumBundleSize,
              let values = try? JSONDecoder().decode(
                [String: AccountCredentialPayload].self,
                from: data
              ) else {
            throw AccountCredentialVaultError.invalidData
        }
        return values
    }

    private func writeAll(_ values: [String: AccountCredentialPayload]) throws {
        let query = baseQuery()
        if values.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw AccountCredentialVaultError.keychain(status)
            }
            return
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(values)
        guard data.count <= Self.maximumBundleSize else {
            throw AccountCredentialVaultError.invalidData
        }
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw AccountCredentialVaultError.keychain(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw AccountCredentialVaultError.keychain(addStatus)
        }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: bundleAccount
        ]
    }
}

struct ImportedAccountCredential: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let emailAddress: String
    let password: String
    let clientID: String
    let refreshToken: String

    var description: String {
        "ImportedAccountCredential(emailAddress: \(emailAddress), password: <已隐藏>, clientID: \(clientID), refreshToken: <已隐藏>)"
    }

    var debugDescription: String { description }
}

enum AccountImportDisposition: String, Sendable {
    case new
    case existing
    case duplicate
    case invalid

    var label: String {
        switch self {
        case .new: return "新增"
        case .existing: return "已存在"
        case .duplicate: return "文件内重复"
        case .invalid: return "无效"
        }
    }
}

struct AccountImportRow: Identifiable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let lineNumber: Int
    let emailAddress: String
    let disposition: AccountImportDisposition
    let reason: String
    let credential: ImportedAccountCredential?

    var id: Int { lineNumber }

    var description: String {
        "AccountImportRow(lineNumber: \(lineNumber), emailAddress: \(emailAddress), disposition: \(disposition.rawValue), reason: \(reason))"
    }

    var debugDescription: String { description }
}

struct AccountImportPreview: Sendable {
    let rows: [AccountImportRow]

    var recordCount: Int { rows.count }
    var newCount: Int { rows.filter { $0.disposition == .new }.count }
    var existingCount: Int { rows.filter { $0.disposition == .existing }.count }
    var duplicateCount: Int { rows.filter { $0.disposition == .duplicate }.count }
    var invalidCount: Int { rows.filter { $0.disposition == .invalid }.count }
    var uniqueValidCount: Int { newCount + existingCount }
}

struct AccountImportParser {
    static let maximumInputBytes = 2_000_000
    static let maximumRecordCount = 2_000

    static func preview(text: String, existingAccounts: [MailAccountProfile]) -> AccountImportPreview {
        guard text.utf8.count <= maximumInputBytes else {
            return AccountImportPreview(rows: [
                AccountImportRow(
                    lineNumber: 1,
                    emailAddress: "",
                    disposition: .invalid,
                    reason: "文件超过 2 MB 限制",
                    credential: nil
                )
            ])
        }

        let existingEmails = Set(existingAccounts.compactMap { normalizedEmail($0.emailAddress) })
        var firstCredentialByEmail: [String: ImportedAccountCredential] = [:]
        var rows: [AccountImportRow] = []
        let lineTrimmingCharacters = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "\u{FEFF}"))

        for (offset, rawLine) in text.components(separatedBy: .newlines).enumerated() {
            let lineNumber = offset + 1
            let line = rawLine.trimmingCharacters(in: lineTrimmingCharacters)
            if line.isEmpty || line == "卡密导出" {
                continue
            }
            if rows.count >= maximumRecordCount {
                rows.append(AccountImportRow(
                    lineNumber: lineNumber,
                    emailAddress: "",
                    disposition: .invalid,
                    reason: "记录数超过 \(maximumRecordCount) 条限制",
                    credential: nil
                ))
                break
            }

            guard let firstSeparator = line.range(of: "----") else {
                rows.append(invalidRow(lineNumber: lineNumber, emailAddress: "", reason: "应包含邮箱、密码、Client ID、Refresh Token 四段"))
                continue
            }
            let emailAddress = line[..<firstSeparator.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var remainingStart = firstSeparator.upperBound
            if line[remainingStart...].hasPrefix("----") {
                remainingStart = line.index(remainingStart, offsetBy: 4)
            }
            let credentialComponents = line[remainingStart...].components(separatedBy: "----")
            guard credentialComponents.count >= 3 else {
                rows.append(invalidRow(lineNumber: lineNumber, emailAddress: emailAddress, reason: "应包含邮箱、密码、Client ID、Refresh Token 四段"))
                continue
            }
            let mailboxCredential = credentialComponents[0]
            let clientID = credentialComponents[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let refreshToken = credentialComponents.dropFirst(2)
                .joined(separator: "----")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard let normalized = normalizedEmail(emailAddress) else {
                rows.append(invalidRow(lineNumber: lineNumber, emailAddress: emailAddress, reason: "邮箱地址格式不正确"))
                continue
            }
            guard validSecret(mailboxCredential, maximumLength: 4_096), !mailboxCredential.isEmpty else {
                rows.append(invalidRow(lineNumber: lineNumber, emailAddress: emailAddress, reason: "密码为空、过长或包含控制字符"))
                continue
            }
            guard UUID(uuidString: clientID) != nil else {
                rows.append(invalidRow(lineNumber: lineNumber, emailAddress: emailAddress, reason: "Client ID 不是有效 GUID"))
                continue
            }
            guard refreshToken.count >= 40,
                  validSecret(refreshToken, maximumLength: 16_384) else {
                rows.append(invalidRow(lineNumber: lineNumber, emailAddress: emailAddress, reason: "Refresh Token 为空、过短、过长或包含控制字符"))
                continue
            }

            let credential = ImportedAccountCredential(
                emailAddress: emailAddress,
                password: mailboxCredential,
                clientID: clientID,
                refreshToken: refreshToken
            )
            if let firstCredential = firstCredentialByEmail[normalized] {
                rows.append(AccountImportRow(
                    lineNumber: lineNumber,
                    emailAddress: emailAddress,
                    disposition: .duplicate,
                    reason: firstCredential == credential
                        ? "与文件中较早的同邮箱记录重复"
                        : "同邮箱凭据不同；已保留较早记录",
                    credential: credential
                ))
                continue
            }
            firstCredentialByEmail[normalized] = credential
            rows.append(AccountImportRow(
                lineNumber: lineNumber,
                emailAddress: emailAddress,
                disposition: existingEmails.contains(normalized) ? .existing : .new,
                reason: existingEmails.contains(normalized) ? "本机已有同邮箱账号" : "可导入",
                credential: credential
            ))
        }
        return AccountImportPreview(rows: rows)
    }

    private static func invalidRow(lineNumber: Int, emailAddress: String, reason: String) -> AccountImportRow {
        AccountImportRow(
            lineNumber: lineNumber,
            emailAddress: emailAddress,
            disposition: .invalid,
            reason: reason,
            credential: nil
        )
    }

    static func normalizedEmail(_ value: String) -> String? {
        let email = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard email.count <= 254,
              email.range(of: #"^[^@\s]{1,64}@[^@\s]{1,189}$"#, options: .regularExpression) != nil,
              !email.contains("\0") else {
            return nil
        }
        return email
    }

    private static func validSecret(_ value: String, maximumLength: Int) -> Bool {
        value.count <= maximumLength
            && !value.contains("\n")
            && !value.contains("\r")
            && !value.contains("\0")
    }
}

struct AccountImportMergeResult: Sendable {
    let accounts: [MailAccountProfile]
    let addedCount: Int
    let updatedCount: Int
    let skippedExistingCount: Int
    let skippedDuplicateCount: Int
    let invalidCount: Int
}

struct AccountImportPlanner {
    static func merge(
        preview: AccountImportPreview,
        into existingAccounts: [MailAccountProfile],
        updateExisting: Bool,
        idFactory: () -> String = { UUID().uuidString }
    ) -> AccountImportMergeResult {
        var accounts = existingAccounts
        var addedCount = 0
        var updatedCount = 0
        var skippedExistingCount = 0

        for row in preview.rows {
            guard let credential = row.credential else {
                continue
            }
            switch row.disposition {
            case .new:
                accounts.append(profile(credential: credential, id: idFactory()))
                addedCount += 1
            case .existing:
                guard updateExisting,
                      let normalized = AccountImportParser.normalizedEmail(credential.emailAddress),
                      let index = accounts.firstIndex(where: {
                          AccountImportParser.normalizedEmail($0.emailAddress) == normalized
                      }) else {
                    skippedExistingCount += 1
                    continue
                }
                var account = accounts[index]
                account.clientID = credential.clientID
                account.refreshToken = credential.refreshToken
                account.imapPassword = credential.password
                account.imapAuthenticationMode = .oauth2
                account.healthStatus = .unknown
                account.lastCheckedAt = nil
                account.lastErrorSummary = ""
                account.lastMessageCount = nil
                accounts[index] = account
                updatedCount += 1
            case .duplicate, .invalid:
                continue
            }
        }

        return AccountImportMergeResult(
            accounts: accounts,
            addedCount: addedCount,
            updatedCount: updatedCount,
            skippedExistingCount: skippedExistingCount,
            skippedDuplicateCount: preview.duplicateCount,
            invalidCount: preview.invalidCount
        )
    }

    private static func profile(credential: ImportedAccountCredential, id: String) -> MailAccountProfile {
        MailAccountProfile(
            id: id,
            name: credential.emailAddress,
            readPreference: .automatic,
            readMode: .graph,
            clientID: credential.clientID,
            tenant: "common",
            scope: defaultScope,
            clientSecret: "",
            refreshToken: credential.refreshToken,
            emailAddress: credential.emailAddress,
            imapAuthenticationMode: .oauth2,
            imapPassword: credential.password,
            imapServer: defaultIMAPServer,
            imapPort: defaultIMAPPort
        )
    }
}

struct AccountSmartPastePlan: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let account: MailAccountProfile
    let replacesExisting: Bool

    var validationAccount: MailAccountProfile {
        var validationAccount = account
        validationAccount.name = account.emailAddress
        return validationAccount
    }

    var description: String {
        "AccountSmartPastePlan(accountID: \(account.id), emailAddress: \(account.emailAddress), replacesExisting: \(replacesExisting), credentials: <已隐藏>)"
    }

    var debugDescription: String { description }
}

struct AccountSmartPastePlanner {
    static func plan(
        text: String,
        existingAccounts: [MailAccountProfile],
        preferredPlaceholderID: String? = nil,
        idFactory: () -> String = { UUID().uuidString }
    ) throws -> AccountSmartPastePlan {
        let preview = AccountImportParser.preview(text: text, existingAccounts: existingAccounts)
        guard preview.recordCount > 0 else {
            throw MailReaderError.config("剪贴板中没有识别到四段账号凭据")
        }
        guard preview.recordCount == 1 else {
            throw MailReaderError.config(
                "检测到 \(preview.recordCount) 条记录；这里一次只读取一个账号，请使用“管理 → 导入 TXT”批量导入"
            )
        }
        guard let row = preview.rows.first,
              let credential = row.credential,
              row.disposition == .new || row.disposition == .existing else {
            let reason = preview.rows.first?.reason ?? "格式无法识别"
            throw MailReaderError.config("无法识别四段账号凭据：\(reason)")
        }
        guard let normalizedEmail = AccountImportParser.normalizedEmail(credential.emailAddress) else {
            throw MailReaderError.config("无法识别四段账号凭据：邮箱地址格式不正确")
        }

        let existingAccount = existingAccounts.first {
            AccountImportParser.normalizedEmail($0.emailAddress) == normalizedEmail
        }
        let preferredPlaceholder = preferredPlaceholderID.flatMap { accountID in
            existingAccounts.first { account in
                account.id == accountID
                    && account.emailAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && account.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && account.imapPassword.isEmpty
                    && account.clientSecret.isEmpty
            }
        }
        let merged = AccountImportPlanner.merge(
            preview: preview,
            into: existingAccounts,
            updateExisting: true,
            idFactory: idFactory
        )
        guard var account = merged.accounts.first(where: {
            AccountImportParser.normalizedEmail($0.emailAddress) == normalizedEmail
        }) else {
            throw MailReaderError.config("账号凭据已识别，但无法生成待验证账号")
        }
        account.clientSecret = ""
        if let existingAccount,
           existingAccount.clientID.caseInsensitiveCompare(credential.clientID) != .orderedSame {
            account.tenant = "common"
            account.scope = defaultScope
        }
        if account.readPreference == .automatic {
            account.readMode = .graph
        }
        if existingAccount == nil, let preferredPlaceholder {
            account.id = preferredPlaceholder.id
        }
        return AccountSmartPastePlan(
            account: account,
            replacesExisting: existingAccount != nil
        )
    }
}

struct AccountSmartPasteCommitResult: Sendable {
    let accounts: [MailAccountProfile]
    let account: MailAccountProfile
}

struct AccountSmartPasteCommitter {
    static func apply(
        plan: AccountSmartPastePlan,
        outcome: AccountFetchOutcome,
        to inputAccounts: [MailAccountProfile],
        checkedAt: Date
    ) -> AccountSmartPasteCommitResult {
        var accounts = inputAccounts
        var account = plan.account
        account.readMode = outcome.readMode
        account.refreshToken = outcome.refreshToken
        account.healthStatus = .healthy
        account.lastCheckedAt = checkedAt
        account.lastErrorSummary = ""
        account.lastMessageCount = outcome.messages.count

        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        return AccountSmartPasteCommitResult(accounts: accounts, account: account)
    }
}

struct AccountCredentialExporter {
    static func exportableAccounts(from accounts: [MailAccountProfile]) -> [MailAccountProfile] {
        accounts.filter { credentialLine(account: $0) != nil }
    }

    static func text(accounts: [MailAccountProfile]) -> String {
        let lines = accounts.compactMap(credentialLine)
        return (["卡密导出", ""] + lines + [""]).joined(separator: "\n")
    }

    @discardableResult
    static func write(accounts: [MailAccountProfile], to url: URL) throws -> Int {
        let exportableAccounts = exportableAccounts(from: accounts)
        guard !exportableAccounts.isEmpty else {
            throw MailReaderError.config("所选账号没有可导出的完整四段凭据")
        }
        let fileManager = FileManager.default
        let temporaryURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: temporaryURL) }
        guard fileManager.createFile(
            atPath: temporaryURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw MailReaderError.config("无法创建安全导出临时文件")
        }
        let handle = try FileHandle(forWritingTo: temporaryURL)
        do {
            try handle.write(contentsOf: Data(text(accounts: exportableAccounts).utf8))
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            _ = try fileManager.replaceItemAt(url, withItemAt: temporaryURL)
        } else {
            try fileManager.moveItem(at: temporaryURL, to: url)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return exportableAccounts.count
    }

    private static func credentialLine(account: MailAccountProfile) -> String? {
        guard AccountImportParser.normalizedEmail(account.emailAddress) != nil,
              !account.imapPassword.isEmpty,
              !account.imapPassword.contains("----"),
              UUID(uuidString: account.clientID) != nil,
              account.refreshToken.count >= 40,
              ![account.emailAddress, account.imapPassword, account.clientID, account.refreshToken].contains(where: {
                  $0.contains("\n") || $0.contains("\r") || $0.contains("\0")
              }) else {
            return nil
        }
        return [account.emailAddress, account.imapPassword, account.clientID, account.refreshToken]
            .joined(separator: "----")
    }
}

struct AccountBatchExecutionResult<Value: Sendable>: Sendable {
    let accountID: String
    let value: Value?
    let errorSummary: String?
    let failureStatus: AccountHealthStatus?

    var succeeded: Bool { value != nil && errorSummary == nil }
}

private struct IndexedAccountBatchResult<Value: Sendable>: Sendable {
    let index: Int
    let result: AccountBatchExecutionResult<Value>
}

struct AccountBatchRunner {
    static let defaultMaximumConcurrent = 5

    static func run<Value: Sendable>(
        accounts: [MailAccountProfile],
        maximumConcurrent: Int = defaultMaximumConcurrent,
        onCompletion: @escaping @Sendable (String) -> Void = { _ in },
        operation: @escaping @Sendable (MailAccountProfile) async throws -> Value
    ) async -> [AccountBatchExecutionResult<Value>] {
        guard !accounts.isEmpty else { return [] }
        let concurrency = min(max(1, maximumConcurrent), accounts.count)

        return await withTaskGroup(
            of: IndexedAccountBatchResult<Value>.self,
            returning: [AccountBatchExecutionResult<Value>].self
        ) { group in
            var nextIndex = 0
            var ordered = Array<AccountBatchExecutionResult<Value>?>(repeating: nil, count: accounts.count)

            func addTask(index: Int) {
                let account = accounts[index]
                group.addTask {
                    let result: IndexedAccountBatchResult<Value>
                    do {
                        try Task.checkCancellation()
                        let value = try await operation(account)
                        result = IndexedAccountBatchResult(
                            index: index,
                            result: AccountBatchExecutionResult(
                                accountID: account.id,
                                value: value,
                                errorSummary: nil,
                                failureStatus: nil
                            )
                        )
                    } catch {
                        result = IndexedAccountBatchResult(
                            index: index,
                            result: AccountBatchExecutionResult(
                                accountID: account.id,
                                value: nil,
                                errorSummary: AccountErrorSanitizer.summary(error: error, account: account),
                                failureStatus: AccountHealthClassifier.status(for: error)
                            )
                        )
                    }
                    onCompletion(account.id)
                    return result
                }
            }

            for _ in 0..<concurrency {
                addTask(index: nextIndex)
                nextIndex += 1
            }
            while let completed = await group.next() {
                ordered[completed.index] = completed.result
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if nextIndex < accounts.count {
                    addTask(index: nextIndex)
                    nextIndex += 1
                }
            }
            return ordered.compactMap { $0 }
        }
    }
}

struct AccountErrorSanitizer {
    static func summary(error: Error, account: MailAccountProfile) -> String {
        if error is CancellationError {
            return "任务已取消"
        }
        var value = error.localizedDescription
        let secrets = [account.refreshToken, account.imapPassword, account.clientSecret]
            .filter { $0.count >= 4 }
            .sorted { $0.count > $1.count }
        for secret in secrets {
            value = value.replacingOccurrences(of: secret, with: "<已隐藏>")
        }
        value = value.replacingOccurrences(
            of: #"(?i)(refresh[_ -]?token|password|client[_ -]?secret)\s*[:=]\s*[^\s,;]+"#,
            with: "$1=<已隐藏>",
            options: .regularExpression
        )
        value = value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            return "未知错误"
        }
        return String(value.prefix(240))
    }
}

struct AccountHealthClassifier {
    static func status(for error: Error) -> AccountHealthStatus {
        if error is CancellationError {
            return .unknown
        }
        guard let mailError = error as? MailReaderError else {
            return .failed
        }
        switch mailError {
        case .config:
            return .invalid
        case .authentication:
            return .expired
        case .authorizationRequired:
            return .authorizationRequired
        case .modeUnavailable:
            return .permissionMismatch
        case .api:
            return .failed
        }
    }
}

struct HTTPRetryPolicy {
    static let maximumRetryCount = 2

    static func delay(
        statusCode: Int,
        retryAfter: String?,
        attempt: Int,
        now: Date = Date()
    ) -> TimeInterval? {
        guard statusCode == 429, attempt < maximumRetryCount else {
            return nil
        }
        if let retryAfter,
           let seconds = TimeInterval(retryAfter.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return min(max(seconds, 0), 60)
        }
        if let retryAfter {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
            if let date = formatter.date(from: retryAfter) {
                return min(max(date.timeIntervalSince(now), 0), 60)
            }
        }
        return min(pow(2, Double(attempt)), 8)
    }
}

struct AccountFetchOptions: Sendable {
    let folder: String
    let top: Int
    let pages: Int
    let unreadOnly: Bool
    let includeBody: Bool
    let allowRemoteImages: Bool

    static let validation = AccountFetchOptions(
        folder: "inbox",
        top: 1,
        pages: 1,
        unreadOnly: false,
        includeBody: false,
        allowRemoteImages: false
    )
}

struct AccountFetchOutcome: Sendable {
    let messages: [MailMessage]
    let readMode: MailReadMode
    let refreshToken: String
    let timingDetail: String
}

enum AccountBatchPurpose: String, Sendable {
    case validation
    case fetch

    var label: String {
        switch self {
        case .validation: return "批量验证"
        case .fetch: return "批量取件"
        }
    }
}

struct AccountBatchRecoveryPolicy {
    static func errorMessage(
        failureCount: Int,
        failureStatuses: [AccountHealthStatus]
    ) -> String? {
        guard failureCount > 0 else { return nil }
        let reauthorizationCount = failureStatuses.filter(\.requiresInteractiveReauthentication).count
        guard reauthorizationCount > 0 else {
            return "部分账号失败；可在账号管理表中查看脱敏错误。"
        }
        return "\(failureCount) 个账号失败，其中 \(reauthorizationCount) 个需要重新授权；请选择一个失败账号并点击“重新授权”。"
    }
}

enum AccountReauthorizationLaunchDecision: Equatable, Sendable {
    case start
    case busy
    case notRequired
}

struct AccountReauthorizationLaunchPolicy {
    static func decision(
        isBusy: Bool,
        isAccountBatchRunning: Bool,
        status: AccountHealthStatus,
        requiresInteractiveSignIn: Bool = false
    ) -> AccountReauthorizationLaunchDecision {
        guard status.requiresInteractiveReauthentication || requiresInteractiveSignIn else {
            return .notRequired
        }
        guard !isBusy, !isAccountBatchRunning else {
            return .busy
        }
        return .start
    }
}

struct AccountBatchStateReduction: Sendable {
    let accounts: [MailAccountProfile]
    let fetchedMessagesByAccountID: [String: [MailMessage]]
    let successCount: Int
    let failureCount: Int
}

struct AccountBatchStateReducer {
    static func apply(
        accounts inputAccounts: [MailAccountProfile],
        results: [AccountBatchExecutionResult<AccountFetchOutcome>],
        purpose: AccountBatchPurpose,
        checkedAt: Date
    ) -> AccountBatchStateReduction {
        var accounts = inputAccounts
        var fetchedMessagesByAccountID: [String: [MailMessage]] = [:]
        var successCount = 0
        var failureCount = 0
        let processedIDs = Set(results.map(\.accountID))

        for result in results {
            guard let index = accounts.firstIndex(where: { $0.id == result.accountID }) else {
                continue
            }
            accounts[index].lastCheckedAt = checkedAt
            if let outcome = result.value {
                successCount += 1
                accounts[index].healthStatus = .healthy
                accounts[index].lastErrorSummary = ""
                accounts[index].readMode = outcome.readMode
                accounts[index].refreshToken = outcome.refreshToken
                if purpose == .fetch {
                    accounts[index].lastMessageCount = outcome.messages.count
                    fetchedMessagesByAccountID[result.accountID] = outcome.messages
                }
            } else {
                failureCount += 1
                accounts[index].healthStatus = result.failureStatus ?? .failed
                accounts[index].lastErrorSummary = result.errorSummary ?? "未知错误"
            }
        }

        for index in accounts.indices
        where accounts[index].healthStatus == .checking && !processedIDs.contains(accounts[index].id) {
            accounts[index].healthStatus = .unknown
        }
        return AccountBatchStateReduction(
            accounts: accounts,
            fetchedMessagesByAccountID: fetchedMessagesByAccountID,
            successCount: successCount,
            failureCount: failureCount
        )
    }
}

struct AccountMailService {
    static func fetch(
        account: MailAccountProfile,
        options: AccountFetchOptions,
        cacheFile: URL
    ) async throws -> AccountFetchOutcome {
        switch account.readPreference {
        case .graph:
            return try await fetchGraph(account: account, options: options, cacheFile: cacheFile)
        case .imap:
            return try await fetchIMAP(account: account, options: options, cacheFile: cacheFile)
        case .automatic:
            let initialMode = AutomaticReadPolicy.initialMode(
                authenticationMode: account.imapAuthenticationMode,
                lastSuccessfulMode: account.readMode,
                hasIMAPEmail: AccountImportParser.normalizedEmail(account.emailAddress) != nil
            )
            do {
                return try await fetch(
                    mode: initialMode,
                    account: account,
                    options: options,
                    cacheFile: cacheFile
                )
            } catch let error as MailReaderError where AutomaticReadPolicy.shouldFallback(after: error) {
                let fallbackMode: MailReadMode = initialMode == .graph ? .imap : .graph
                return try await fetch(
                    mode: fallbackMode,
                    account: account,
                    options: options,
                    cacheFile: cacheFile
                )
            }
        }
    }

    private static func fetch(
        mode: MailReadMode,
        account: MailAccountProfile,
        options: AccountFetchOptions,
        cacheFile: URL
    ) async throws -> AccountFetchOutcome {
        switch mode {
        case .graph:
            return try await fetchGraph(account: account, options: options, cacheFile: cacheFile)
        case .imap:
            return try await fetchIMAP(account: account, options: options, cacheFile: cacheFile)
        }
    }

    private static func fetchGraph(
        account: MailAccountProfile,
        options: AccountFetchOptions,
        cacheFile: URL
    ) async throws -> AccountFetchOutcome {
        let mailboxUserPrincipalName = MicrosoftAccountIdentityPolicy.expectedEmail(
            accountName: account.name,
            emailAddress: account.emailAddress
        )
        let graphScope = MicrosoftAuthenticationPolicy.graphRefreshScope(
            graphScope: normalizedGraphScope(account.scope),
            mailboxUserPrincipalName: mailboxUserPrincipalName
        )
        let config = try graphConfig(account: account, cacheFile: cacheFile, scope: graphScope)
        let token = try await GraphClient.exchangeRefreshToken(config)
        let rotatedRefreshToken = token.refreshToken.flatMap { $0.isEmpty ? nil : $0 } ?? config.refreshToken
        if mailboxUserPrincipalName == nil {
            let profile = try await GraphClient.signedInUserProfile(accessToken: token.accessToken)
            _ = try MicrosoftAccountIdentityPolicy.verifiedEmail(
                accountName: account.name,
                emailAddress: account.emailAddress,
                authenticatedEmails: profile.authenticatedEmails
            )
        }
        let messages = try await GraphClient.listMessages(
            accessToken: token.accessToken,
            folder: try normalizedGraphFolder(options.folder),
            top: options.top,
            pages: options.pages,
            includeBody: options.includeBody,
            unreadOnly: options.unreadOnly,
            allowRemoteImages: options.allowRemoteImages,
            mailboxUserPrincipalName: mailboxUserPrincipalName
        )
        return AccountFetchOutcome(
            messages: messages,
            readMode: .graph,
            refreshToken: rotatedRefreshToken,
            timingDetail: "Graph"
        )
    }

    private static func fetchIMAP(
        account: MailAccountProfile,
        options: AccountFetchOptions,
        cacheFile: URL
    ) async throws -> AccountFetchOutcome {
        guard let emailAddress = AccountImportParser.normalizedEmail(account.emailAddress) else {
            throw MailReaderError.config("邮箱地址格式不正确")
        }
        let server = account.imapServer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? defaultIMAPServer
            : account.imapServer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...65_535).contains(account.imapPort),
              server.count <= 253,
              server.range(of: #"^[A-Za-z0-9][A-Za-z0-9.-]*[A-Za-z0-9]$"#, options: .regularExpression) != nil else {
            throw MailReaderError.config("IMAP 服务器或端口不合法")
        }

        let authentication: IMAPAuthentication
        var rotatedRefreshToken = account.refreshToken
        switch account.imapAuthenticationMode {
        case .oauth2:
            let oauthConfig = try graphConfig(account: account, cacheFile: cacheFile, scope: defaultIMAPScope)
            let token = try await GraphClient.exchangeRefreshToken(oauthConfig)
            rotatedRefreshToken = token.refreshToken.flatMap { $0.isEmpty ? nil : $0 } ?? oauthConfig.refreshToken
            authentication = .oauth2(accessToken: token.accessToken)
        case .password:
            guard MicrosoftAuthenticationPolicy.passwordAuthenticationIsSupported(server: server) else {
                throw MailReaderError.modeUnavailable("Microsoft 邮箱不支持 IMAP 账号密码登录，请使用 OAuth2")
            }
            guard !account.imapPassword.isEmpty else {
                throw MailReaderError.config("缺少 IMAP 密码")
            }
            authentication = .password(account.imapPassword)
        }

        let mailbox = normalizedIMAPMailbox(options.folder)
        guard validCommandValue(mailbox, maximumLength: 1_024) else {
            throw MailReaderError.config("IMAP 邮件文件夹名称不合法")
        }
        let config = IMAPConfig(
            emailAddress: emailAddress,
            authentication: authentication,
            server: server,
            port: account.imapPort,
            mailbox: mailbox,
            unreadOnly: options.unreadOnly,
            includeBody: options.includeBody,
            allowRemoteImages: options.allowRemoteImages
        )
        let result = try await IMAPClient.listMessages(config: config, top: options.top, pages: options.pages)
        return AccountFetchOutcome(
            messages: result.messages,
            readMode: .imap,
            refreshToken: rotatedRefreshToken,
            timingDetail: result.reusedSession ? "IMAP · 已复用登录" : "IMAP · 首次连接"
        )
    }

    private static func graphConfig(
        account: MailAccountProfile,
        cacheFile: URL,
        scope: String
    ) throws -> MailConfig {
        guard UUID(uuidString: account.clientID.trimmingCharacters(in: .whitespacesAndNewlines)) != nil else {
            throw MailReaderError.config("Client ID 不是有效 GUID")
        }
        let refreshToken = account.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard refreshToken.count >= 40 else {
            throw MailReaderError.authorizationRequired("缺少有效 Refresh Token，请授权 Microsoft 账号")
        }
        let tenant = account.tenant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "common"
            : account.tenant.trimmingCharacters(in: .whitespacesAndNewlines)
        let tenantPattern = #"^[A-Za-z0-9][A-Za-z0-9.-]{1,250}[A-Za-z0-9]$"#
        guard ["common", "organizations", "consumers"].contains(tenant)
            || tenant.range(of: tenantPattern, options: .regularExpression) != nil else {
            throw MailReaderError.config("Tenant 不合法")
        }
        guard scope.count <= 1_024, validCommandValue(scope, maximumLength: 1_024) else {
            throw MailReaderError.config("Scope 不合法")
        }
        return MailConfig(
            clientID: account.clientID.trimmingCharacters(in: .whitespacesAndNewlines),
            refreshToken: refreshToken,
            tenant: tenant,
            scope: scope,
            clientSecret: account.clientSecret.isEmpty ? nil : account.clientSecret,
            cacheFile: cacheFile
        )
    }

    private static func normalizedGraphScope(_ value: String) -> String {
        let scope = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return scope.hasPrefix("https://graph.microsoft.com/") ? scope : defaultScope
    }

    private static func normalizedGraphFolder(_ value: String) throws -> String {
        let folder = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validCommandValue(folder, maximumLength: 1_024) else {
            throw MailReaderError.config("Graph 邮件文件夹名称不合法")
        }
        return folder.isEmpty || folder.lowercased() == "inbox" ? "inbox" : folder
    }

    private static func normalizedIMAPMailbox(_ value: String) -> String {
        let folder = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return folder.isEmpty || folder.lowercased() == "inbox" ? "INBOX" : folder
    }

    private static func validCommandValue(_ value: String, maximumLength: Int) -> Bool {
        value.count <= maximumLength
            && !value.contains("\n")
            && !value.contains("\r")
            && !value.contains("\0")
    }
}

final class ConfigStore {
    let appSupportDirectory: URL
    let envFile: URL
    let cacheFile: URL
    let accountsFile: URL
    let credentialsFile: URL
    let credentialStorageModeFile: URL
    private let localCredentialVault: any AccountCredentialVault
    private let keychainCredentialVault: any AccountCredentialVault
    private let legacyKeychainCredentialVault: any AccountCredentialVault
    private var credentialVault: any AccountCredentialVault
    private(set) var credentialStorageMode: CredentialStorageMode

    init(
        appSupportDirectory overrideDirectory: URL? = nil,
        credentialVault: (any AccountCredentialVault)? = nil,
        keychainCredentialVault: (any AccountCredentialVault)? = nil,
        legacyKeychainCredentialVault: (any AccountCredentialVault)? = nil
    ) throws {
        if let overrideDirectory {
            appSupportDirectory = overrideDirectory
        } else {
            let base = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            appSupportDirectory = base.appendingPathComponent(appName, isDirectory: true)
        }
        envFile = appSupportDirectory.appendingPathComponent(".env")
        cacheFile = appSupportDirectory.appendingPathComponent(".ms-mail-token-cache.json")
        accountsFile = appSupportDirectory.appendingPathComponent(".mail-accounts.json")
        credentialsFile = appSupportDirectory.appendingPathComponent(".mail-account-credentials.json")
        credentialStorageModeFile = appSupportDirectory.appendingPathComponent(".credential-storage-mode")
        let localVault = credentialVault ?? FileAccountCredentialVault(fileURL: credentialsFile)
        let keychainVault = keychainCredentialVault ?? BundledKeychainAccountCredentialVault()
        let legacyKeychainVault = legacyKeychainCredentialVault ?? KeychainAccountCredentialVault()
        let storedMode = Self.readCredentialStorageMode(from: credentialStorageModeFile) ?? .localFile
        localCredentialVault = localVault
        self.keychainCredentialVault = keychainVault
        self.legacyKeychainCredentialVault = legacyKeychainVault
        credentialStorageMode = storedMode
        self.credentialVault = storedMode == .localFile ? localVault : keychainVault
    }

    func ensureFiles() throws {
        try FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: envFile.path) else {
            try setPrivatePermissions(envFile)
            return
        }

        if let template = Bundle.main.resourceURL?.appendingPathComponent(".env.example"),
           FileManager.default.fileExists(atPath: template.path) {
            try FileManager.default.copyItem(at: template, to: envFile)
        } else {
            let fallback = [
                "MS_CLIENT_ID=\(defaultClientID)",
                "MS_TENANT=common",
                "MS_SCOPE=\(defaultScope)",
                "MS_REFRESH_TOKEN=PASTE_REFRESH_TOKEN_HERE",
                ""
            ].joined(separator: "\n")
            try fallback.write(to: envFile, atomically: true, encoding: .utf8)
        }
        try setPrivatePermissions(envFile)
    }

    func loadEnv() throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: envFile.path) else {
            return [:]
        }

        let text = try String(contentsOf: envFile, encoding: .utf8)
        var values: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            guard let separator = line.firstIndex(of: "=") else {
                continue
            }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }

        for (key, value) in ProcessInfo.processInfo.environment where key.hasPrefix("MS_") {
            values[key] = value
        }
        return values
    }

    func saveLegacyMetadata(clientID: String, tenant: String, scope: String) throws {
        let lines = [
            "MS_CLIENT_ID=\(clientID)",
            "MS_TENANT=\(tenant)",
            "MS_SCOPE=\(scope)",
            "MS_REFRESH_TOKEN=",
            "MS_CLIENT_SECRET=",
            ""
        ]
        try lines.joined(separator: "\n").write(to: envFile, atomically: true, encoding: .utf8)
        try setPrivatePermissions(envFile)
    }

    func loadAccountState() throws -> MailAccountStorePayload {
        if FileManager.default.fileExists(atPath: accountsFile.path) {
            let data = try Data(contentsOf: accountsFile)
            var payload = try JSONDecoder().decode(MailAccountStorePayload.self, from: data)
            try validateAccountMetadata(payload)
            if !FileManager.default.fileExists(atPath: credentialStorageModeFile.path) {
                return try migrateLegacyKeychainCredentials(payload, originalMetadataData: data)
            }

            let accountIDs = Set(payload.accounts.map(\.id))
            let storedCredentials = try credentialVault.loadCredentials(accountIDs: accountIDs)
            var hydratedCredentials: [String: AccountCredentialPayload] = [:]
            var migratedInlineSecrets = false
            for index in payload.accounts.indices {
                let account = payload.accounts[index]
                let inlineCredentials = AccountCredentialPayload(account: account)
                let credentials = (storedCredentials[account.id] ?? .empty).mergingNonEmpty(inlineCredentials)
                if !inlineCredentials.isEmpty {
                    migratedInlineSecrets = true
                }
                if !credentials.isEmpty {
                    hydratedCredentials[account.id] = credentials
                }
                payload.accounts[index] = credentials.applying(to: account)
            }
            if migratedInlineSecrets {
                try credentialVault.replaceCredentials(hydratedCredentials, accountIDs: accountIDs)
                try writeAccountMetadata(payload)
            }
            if migratedInlineSecrets || legacyCredentialFilesNeedRetirement() {
                try retireLegacyCredentialFiles(using: payload.accounts.first)
            }
            return payload
        }
        let payload = try legacyAccountState()
        if !payload.accounts.isEmpty {
            try saveAccountState(payload)
            try retireLegacyCredentialFiles(using: payload.accounts.first)
        }
        return payload
    }

    func saveAccountState(_ payload: MailAccountStorePayload) throws {
        try validateAccountMetadata(payload)
        try FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
        let previousFileData = try existingFileData(at: accountsFile)
        let previousModeFileData = try existingFileData(at: credentialStorageModeFile)
        let previousPayload = previousFileData.flatMap {
            try? JSONDecoder().decode(MailAccountStorePayload.self, from: $0)
        }
        let previousIDs = Set(previousPayload?.accounts.map(\.id) ?? [])
        let nextIDs = Set(payload.accounts.map(\.id))
        let allIDs = previousIDs.union(nextIDs)
        let credentialSnapshot = try credentialVault.loadCredentials(accountIDs: allIDs)
        let nextCredentials = credentialsByAccountID(payload.accounts)

        do {
            try credentialVault.replaceCredentials(nextCredentials, accountIDs: allIDs)
            try writeAccountMetadata(payload)
            try writeCredentialStorageMode(credentialStorageMode)
        } catch {
            try? credentialVault.replaceCredentials(credentialSnapshot, accountIDs: allIDs)
            restoreFile(at: accountsFile, data: previousFileData)
            restoreFile(at: credentialStorageModeFile, data: previousModeFileData)
            throw error
        }
    }

    func setCredentialStorageMode(
        _ mode: CredentialStorageMode,
        payload: MailAccountStorePayload
    ) throws {
        try validateAccountMetadata(payload)
        guard mode != credentialStorageMode else {
            return
        }

        let accountIDs = Set(payload.accounts.map(\.id))
        let sourceVault = vault(for: credentialStorageMode)
        let targetVault = vault(for: mode)
        let sourceSnapshot = try sourceVault.loadCredentials(accountIDs: accountIDs)
        let targetSnapshot = try targetVault.loadCredentials(accountIDs: accountIDs)
        let payloadCredentials = credentialsByAccountID(payload.accounts)
        var migratedCredentials: [String: AccountCredentialPayload] = [:]
        for accountID in accountIDs {
            let merged = (sourceSnapshot[accountID] ?? .empty)
                .mergingNonEmpty(payloadCredentials[accountID] ?? .empty)
            if !merged.isEmpty {
                migratedCredentials[accountID] = merged
            }
        }
        let previousModeFileData = try existingFileData(at: credentialStorageModeFile)

        do {
            try targetVault.replaceCredentials(migratedCredentials, accountIDs: accountIDs)
            let verification = try targetVault.loadCredentials(accountIDs: accountIDs)
            guard verification == migratedCredentials else {
                throw AccountCredentialVaultError.invalidData
            }
            try writeCredentialStorageMode(mode)
            try sourceVault.replaceCredentials([:], accountIDs: accountIDs)
            credentialStorageMode = mode
            credentialVault = targetVault
        } catch {
            try? sourceVault.replaceCredentials(sourceSnapshot, accountIDs: accountIDs)
            try? targetVault.replaceCredentials(targetSnapshot, accountIDs: accountIDs)
            restoreFile(at: credentialStorageModeFile, data: previousModeFileData)
            throw error
        }
    }

    func removeLegacyCredentialFiles() throws {
        let state = try? loadMetadataOnly()
        try retireLegacyCredentialFiles(using: state?.accounts.first)
    }

    private func migrateLegacyKeychainCredentials(
        _ originalPayload: MailAccountStorePayload,
        originalMetadataData: Data
    ) throws -> MailAccountStorePayload {
        var payload = originalPayload
        let accountIDs = Set(payload.accounts.map(\.id))
        let localSnapshot = try localCredentialVault.loadCredentials(accountIDs: accountIDs)
        let needsLegacyKeychainLookup = payload.accounts.contains { account in
            (localSnapshot[account.id] ?? .empty)
                .mergingNonEmpty(AccountCredentialPayload(account: account))
                .isEmpty
        }
        let keychainSnapshot = needsLegacyKeychainLookup
            ? try legacyKeychainCredentialVault.loadCredentials(accountIDs: accountIDs)
            : [:]
        var migratedCredentials: [String: AccountCredentialPayload] = [:]
        for account in payload.accounts {
            let credentials = (keychainSnapshot[account.id] ?? .empty)
                .mergingNonEmpty(localSnapshot[account.id] ?? .empty)
                .mergingNonEmpty(AccountCredentialPayload(account: account))
            if !credentials.isEmpty {
                migratedCredentials[account.id] = credentials
            }
        }

        let previousModeFileData = try existingFileData(at: credentialStorageModeFile)
        do {
            try localCredentialVault.replaceCredentials(migratedCredentials, accountIDs: accountIDs)
            let verification = try localCredentialVault.loadCredentials(accountIDs: accountIDs)
            guard verification == migratedCredentials else {
                throw AccountCredentialVaultError.localFile("迁移校验失败")
            }
            for index in payload.accounts.indices {
                let account = payload.accounts[index]
                payload.accounts[index] = (migratedCredentials[account.id] ?? .empty).applying(to: account)
            }
            try writeAccountMetadata(payload)
            try legacyKeychainCredentialVault.replaceCredentials(
                [:],
                accountIDs: Set(keychainSnapshot.keys)
            )
            try writeCredentialStorageMode(.localFile)
        } catch {
            try? localCredentialVault.replaceCredentials(localSnapshot, accountIDs: accountIDs)
            try? legacyKeychainCredentialVault.replaceCredentials(
                keychainSnapshot,
                accountIDs: Set(keychainSnapshot.keys)
            )
            restoreFile(at: accountsFile, data: originalMetadataData)
            restoreFile(at: credentialStorageModeFile, data: previousModeFileData)
            throw error
        }

        if legacyCredentialFilesNeedRetirement() {
            try retireLegacyCredentialFiles(using: payload.accounts.first)
        }
        return payload
    }

    private func vault(for mode: CredentialStorageMode) -> any AccountCredentialVault {
        mode == .localFile ? localCredentialVault : keychainCredentialVault
    }

    private func credentialsByAccountID(
        _ accounts: [MailAccountProfile]
    ) -> [String: AccountCredentialPayload] {
        var values: [String: AccountCredentialPayload] = [:]
        for account in accounts {
            let credentials = AccountCredentialPayload(account: account)
            if !credentials.isEmpty {
                values[account.id] = credentials
            }
        }
        return values
    }

    private static func readCredentialStorageMode(from url: URL) -> CredentialStorageMode? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return CredentialStorageMode(
            rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func writeCredentialStorageMode(_ mode: CredentialStorageMode) throws {
        try "\(mode.rawValue)\n".write(
            to: credentialStorageModeFile,
            atomically: true,
            encoding: .utf8
        )
        try setPrivatePermissions(credentialStorageModeFile)
    }

    private func existingFileData(at url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return try Data(contentsOf: url)
    }

    private func restoreFile(at url: URL, data: Data?) {
        if let data {
            try? data.write(to: url, options: .atomic)
            try? setPrivatePermissions(url)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func writeAccountMetadata(_ payload: MailAccountStorePayload) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        try data.write(to: accountsFile, options: .atomic)
        try setPrivatePermissions(accountsFile)
    }

    private func loadMetadataOnly() throws -> MailAccountStorePayload {
        let data = try Data(contentsOf: accountsFile)
        let payload = try JSONDecoder().decode(MailAccountStorePayload.self, from: data)
        try validateAccountMetadata(payload)
        return payload
    }

    private func validateAccountMetadata(_ payload: MailAccountStorePayload) throws {
        guard payload.accounts.count <= AccountImportParser.maximumRecordCount else {
            throw MailReaderError.config("本机账号记录超过 \(AccountImportParser.maximumRecordCount) 条限制")
        }
        var seenIDs: Set<String> = []
        for account in payload.accounts {
            guard !account.id.isEmpty,
                  account.id.count <= 256,
                  !account.id.contains("\n"),
                  !account.id.contains("\r"),
                  !account.id.contains("\0"),
                  seenIDs.insert(account.id).inserted else {
                throw MailReaderError.config("本机账号记录包含无效或重复的账号 ID")
            }
        }
    }

    func readCachedRefreshToken() -> String? {
        guard let data = try? Data(contentsOf: cacheFile),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["refresh_token"] as? String,
              !token.isEmpty else {
            return nil
        }
        return token
    }

    private func retireLegacyCredentialFiles(using account: MailAccountProfile?) throws {
        if FileManager.default.fileExists(atPath: envFile.path) {
            try saveLegacyMetadata(
                clientID: account?.clientID ?? defaultClientID,
                tenant: account?.tenant ?? "common",
                scope: account?.scope ?? defaultScope
            )
        }
        if FileManager.default.fileExists(atPath: cacheFile.path) {
            try FileManager.default.removeItem(at: cacheFile)
        }
    }

    private func legacyCredentialFilesNeedRetirement() -> Bool {
        if FileManager.default.fileExists(atPath: cacheFile.path) {
            return true
        }
        guard let text = try? String(contentsOf: envFile, encoding: .utf8) else {
            return false
        }
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("MS_CLIENT_SECRET=") {
                if !String(line.dropFirst("MS_CLIENT_SECRET=".count)).isEmpty {
                    return true
                }
            }
            if line.hasPrefix("MS_REFRESH_TOKEN=") {
                let value = String(line.dropFirst("MS_REFRESH_TOKEN=".count))
                if !value.isEmpty && value != placeholderRefreshToken {
                    return true
                }
            }
        }
        return false
    }

    private func legacyAccountState() throws -> MailAccountStorePayload {
        let env = try loadEnv()
        let rawClientID = env["MS_CLIENT_ID"] ?? ""
        let clientID = rawClientID == placeholderClientID || rawClientID.isEmpty ? defaultClientID : rawClientID
        let token = readCachedRefreshToken() ?? legacyEnvRefreshToken(env)
        guard !clientID.isEmpty || !token.isEmpty else {
            return MailAccountStorePayload(selectedAccountID: nil, accounts: [])
        }

        let account = MailAccountProfile(
            id: UUID().uuidString,
            name: "默认账号",
            clientID: clientID,
            tenant: env["MS_TENANT"] ?? "common",
            scope: env["MS_SCOPE"] ?? defaultScope,
            clientSecret: env["MS_CLIENT_SECRET"] ?? "",
            refreshToken: token
        )
        return MailAccountStorePayload(selectedAccountID: account.id, accounts: [account])
    }

    private func legacyEnvRefreshToken(_ env: [String: String]) -> String {
        let token = env["MS_REFRESH_TOKEN"] ?? ""
        if token == placeholderRefreshToken {
            return ""
        }
        return token
    }

    private func setPrivatePermissions(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

struct GraphClient {
    static func exchangeRefreshToken(_ config: MailConfig) async throws -> TokenResponse {
        guard let url = URL(string: "https://login.microsoftonline.com/\(config.tenant)/oauth2/v2.0/token") else {
            throw MailReaderError.config("Tenant 生成的 token URL 不合法")
        }
        var form = [
            "client_id": config.clientID,
            "grant_type": "refresh_token",
            "refresh_token": config.refreshToken,
            "scope": config.scope
        ]
        if let secret = config.clientSecret, !secret.isEmpty {
            form["client_secret"] = secret
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formEncoded(form).data(using: .utf8)

        let data = try await requestData(request)
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw MailReaderError.api("token 响应结构不符合预期")
        }
    }

    static func requestDeviceAuthorization(
        clientID: String,
        tenant: String,
        scope: String
    ) async throws -> DeviceAuthorizationResponse {
        guard var components = URLComponents(
            string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/devicecode"
        ) else {
            throw MailReaderError.config("Tenant 生成的设备授权 URL 不合法")
        }
        components.queryItems = [URLQueryItem(name: "mkt", value: "zh-CN")]
        guard let url = components.url else {
            throw MailReaderError.config("无法生成 Microsoft 设备授权 URL")
        }

        let (data, response) = try await formResponse(
            url: url,
            values: ["client_id": clientID, "scope": scope]
        )
        guard (200..<300).contains(response.statusCode) else {
            throw parseAPIError(data, statusCode: response.statusCode)
        }

        let authorization: DeviceAuthorizationResponse
        do {
            authorization = try JSONDecoder().decode(DeviceAuthorizationResponse.self, from: data)
        } catch {
            throw MailReaderError.api("Microsoft 设备授权响应结构不符合预期")
        }
        guard authorization.deviceCode.count >= 20,
              (4...64).contains(authorization.userCode.count),
              (60...3_600).contains(authorization.expiresIn),
              MicrosoftAuthenticationPolicy.trustedVerificationURL(authorization.verificationURI) != nil else {
            throw MailReaderError.api("Microsoft 设备授权响应包含无效字段")
        }
        return authorization
    }

    static func pollDeviceAuthorizationToken(
        clientID: String,
        tenant: String,
        authorization: DeviceAuthorizationResponse
    ) async throws -> TokenResponse {
        guard let url = URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token") else {
            throw MailReaderError.config("Tenant 生成的 token URL 不合法")
        }

        let deadline = Date().addingTimeInterval(TimeInterval(authorization.expiresIn))
        var pollInterval = max(1, min(authorization.interval ?? 5, 30))
        while Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: UInt64(pollInterval) * 1_000_000_000)
            try Task.checkCancellation()

            let (data, response) = try await formResponse(
                url: url,
                values: [
                    "client_id": clientID,
                    "device_code": authorization.deviceCode,
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code"
                ]
            )
            if (200..<300).contains(response.statusCode) {
                let token: TokenResponse
                do {
                    token = try JSONDecoder().decode(TokenResponse.self, from: data)
                } catch {
                    throw MailReaderError.api("Microsoft 登录 token 响应结构不符合预期")
                }
                guard token.refreshToken?.isEmpty == false else {
                    throw MailReaderError.authentication("Microsoft 登录未返回 Refresh Token，请确认授权包含 offline_access。")
                }
                return token
            }

            guard let oauthError = try? JSONDecoder().decode(OAuthErrorResponse.self, from: data) else {
                throw parseAPIError(data, statusCode: response.statusCode)
            }
            switch MicrosoftAuthenticationPolicy.pollingDisposition(errorCode: oauthError.error) {
            case .pending:
                continue
            case .slowDown:
                pollInterval = min(pollInterval + 5, 30)
            case .declined:
                throw MailReaderError.authentication("你已拒绝 Microsoft 邮件读取授权。")
            case .expired:
                throw MailReaderError.authentication("Microsoft 登录验证码已过期，请重新登录。")
            case .invalidCode:
                throw MailReaderError.authentication("Microsoft 登录验证码无效，请重新登录。")
            case .fatal:
                throw typedAPIError(
                    statusCode: response.statusCode,
                    code: oauthError.error,
                    message: oauthError.errorDescription ?? "Microsoft 登录失败"
                )
            }
        }
        throw MailReaderError.authentication("Microsoft 登录验证码已过期，请重新登录。")
    }

    static func signedInUserProfile(accessToken: String) async throws -> GraphUserProfile {
        var components = URLComponents(string: "\(graphBaseURL)/me")!
        components.queryItems = [
            URLQueryItem(name: "$select", value: "mail,userPrincipalName")
        ]
        guard let url = components.url else {
            throw MailReaderError.api("无法生成 Microsoft 当前用户资料 URL")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data = try await requestData(request)
        let profile: GraphUserProfile
        do {
            profile = try JSONDecoder().decode(GraphUserProfile.self, from: data)
        } catch {
            throw MailReaderError.api("Microsoft 当前用户资料响应结构不符合预期")
        }
        guard !profile.authenticatedEmails.isEmpty else {
            throw MailReaderError.authentication("Microsoft 当前用户资料没有可核对的邮箱地址，本次授权未保存。")
        }
        return profile
    }

    static func listMessages(
        accessToken: String,
        folder: String,
        top: Int,
        pages: Int,
        includeBody: Bool,
        unreadOnly: Bool,
        allowRemoteImages: Bool,
        mailboxUserPrincipalName: String? = nil
    ) async throws -> [MailMessage] {
        var messages: [MailMessage] = []
        var nextURL: URL? = try buildMessagesURL(
            folder: folder,
            top: top,
            includeBody: includeBody,
            unreadOnly: unreadOnly,
            mailboxUserPrincipalName: mailboxUserPrincipalName
        )

        for _ in 0..<max(1, min(pages, 5)) {
            guard let url = nextURL else {
                break
            }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(
                includeBody ? "outlook.body-content-type=\"html\"" : "outlook.body-content-type=\"text\"",
                forHTTPHeaderField: "Prefer"
            )

            let data = try await requestData(request)
            let response: GraphMessagesResponse
            do {
                response = try JSONDecoder().decode(GraphMessagesResponse.self, from: data)
            } catch {
                throw MailReaderError.api("Graph messages 响应结构不符合预期")
            }

            messages.append(contentsOf: response.value.map { normalize($0, allowRemoteImages: allowRemoteImages) })
            if let rawNext = response.nextLink {
                nextURL = URL(string: rawNext)
            } else {
                nextURL = nil
            }
        }
        return messages
    }

    static func buildMessagesURL(
        folder: String,
        top: Int,
        includeBody: Bool,
        unreadOnly: Bool,
        mailboxUserPrincipalName: String? = nil
    ) throws -> URL {
        let pathSegmentAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let safeFolder = folder.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) else {
            throw MailReaderError.config("Graph 邮件文件夹名称无法编码")
        }

        let mailboxPath: String
        if let mailboxUserPrincipalName {
            guard let normalizedEmail = AccountImportParser.normalizedEmail(mailboxUserPrincipalName),
                  let safeMailbox = normalizedEmail.addingPercentEncoding(
                      withAllowedCharacters: pathSegmentAllowed
                  ) else {
                throw MailReaderError.config("Graph 目标邮箱地址不合法")
            }
            mailboxPath = "users/\(safeMailbox)"
        } else {
            mailboxPath = "me"
        }

        guard var components = URLComponents(
            string: "\(graphBaseURL)/\(mailboxPath)/mailFolders/\(safeFolder)/messages"
        ) else {
            throw MailReaderError.api("无法生成 Graph messages URL")
        }
        var fields = ["id", "receivedDateTime", "subject", "from", "isRead", "webLink", "bodyPreview"]
        if includeBody {
            fields.append("body")
        }
        var queryItems = [
            URLQueryItem(name: "$top", value: String(max(1, min(top, 50)))),
            URLQueryItem(name: "$select", value: fields.joined(separator: ","))
        ]
        if unreadOnly {
            queryItems.append(URLQueryItem(name: "$filter", value: "isRead eq false"))
        } else {
            queryItems.append(URLQueryItem(name: "$orderby", value: "receivedDateTime desc"))
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw MailReaderError.api("无法生成 Graph messages URL")
        }
        return url
    }

    private static func normalize(_ item: GraphMessage, allowRemoteImages: Bool) -> MailMessage {
        let name = item.from?.emailAddress?.name ?? ""
        let mailbox = item.from?.emailAddress?.mailbox ?? ""
        let sender: String
        if !name.isEmpty && !mailbox.isEmpty && name != mailbox {
            sender = "\(name) <\(mailbox)>"
        } else {
            sender = mailbox
        }

        let rawBody = item.body?.content ?? ""
        let isHTML = item.body?.contentType?.lowercased() == "html"
        let preview = MailMIME.compactText(item.bodyPreview ?? "", limit: 220)
        return MailMessage(
            id: item.id ?? UUID().uuidString,
            receivedDateTime: item.receivedDateTime ?? "",
            subject: item.subject?.isEmpty == false ? item.subject! : "(no subject)",
            sender: sender,
            isRead: item.isRead ?? true,
            webLink: item.webLink ?? "",
            bodyPreview: preview,
            body: isHTML ? MailMIME.plainText(fromHTML: rawBody) : rawBody,
            bodyHTML: isHTML ? MailMIME.sanitizedHTML(rawBody, allowRemoteImages: allowRemoteImages) : ""
        )
    }

    private static func requestData(_ request: URLRequest) async throws -> Data {
        var attempt = 0
        while true {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw MailReaderError.api("网络响应不是 HTTP")
            }
            if (200..<300).contains(http.statusCode) {
                return data
            }
            if let delay = HTTPRetryPolicy.delay(
                statusCode: http.statusCode,
                retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
                attempt: attempt
            ) {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                continue
            }
            throw parseAPIError(data, statusCode: http.statusCode)
        }
    }

    private static func formResponse(
        url: URL,
        values: [String: String]
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = formEncoded(values).data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MailReaderError.api("Microsoft 登录响应不是 HTTP")
        }
        return (data, http)
    }

    private static func parseAPIError(_ data: Data, statusCode: Int) -> MailReaderError {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any] {
                let code = "\(error["code"] ?? error["error"] ?? "error")"
                let message = "\(error["message"] ?? error["error_description"] ?? "no message")"
                return typedAPIError(statusCode: statusCode, code: code, message: message)
            }
            if let error = object["error"] as? String {
                let description = object["error_description"] as? String ?? "no description"
                return typedAPIError(statusCode: statusCode, code: error, message: description)
            }
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        return .api("HTTP \(statusCode): \(body.prefix(500))")
    }

    private static func typedAPIError(statusCode: Int, code: String, message: String) -> MailReaderError {
        let friendly = friendlyAPIError(statusCode: statusCode, code: code, message: message)
        switch MicrosoftAPIErrorClassifier.disposition(statusCode: statusCode, code: code, message: message) {
        case .authentication:
            return .authentication(friendly)
        case .modeUnavailable:
            return .modeUnavailable(friendly)
        case .api:
            return .api(friendly)
        }
    }

    private static func friendlyAPIError(statusCode: Int, code: String, message: String) -> String {
        if code == "invalid_grant" && message.contains("AADSTS70000") {
            return [
                "HTTP \(statusCode): Microsoft 登录授权已失效。",
                "请用同一个 Client ID 重新登录，再换用新的 Refresh Token。",
                "原始错误: \(code) - \(message)"
            ].joined(separator: "\n")
        }
        if MicrosoftAPIErrorClassifier.disposition(statusCode: statusCode, code: code, message: message) == .modeUnavailable {
            return [
                "HTTP \(statusCode): 当前读取方式没有所需的 Microsoft 邮件权限。",
                "自动模式只会在这种权限不匹配时尝试另一种读取方式。",
                "原始错误: \(code) - \(message)"
            ].joined(separator: "\n")
        }
        return "HTTP \(statusCode): \(code) - \(message)"
    }

    private static func formEncoded(_ values: [String: String]) -> String {
        values
            .sorted { $0.key < $1.key }
            .map { "\(percentEncode($0.key))=\(percentEncode($0.value))" }
            .joined(separator: "&")
    }

    private static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: ":#[]@!$&'()*+,;=")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

private struct IMAPLoadResult: Sendable {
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

    fileprivate static func listMessages(config: IMAPConfig, top: Int, pages: Int) async throws -> IMAPLoadResult {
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

private enum MailMIME {
    private struct BodyCandidates {
        var plainText: [String] = []
        var htmlText: [String] = []
        var htmlBody: [String] = []

        mutating func append(_ other: BodyCandidates) {
            plainText.append(contentsOf: other.plainText)
            htmlText.append(contentsOf: other.htmlText)
            htmlBody.append(contentsOf: other.htmlBody)
        }
    }

    static func headers(from headerText: String) -> [String: String] {
        var unfolded: [String] = []
        for line in headerText.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if let first = line.unicodeScalars.first, CharacterSet.whitespaces.contains(first), !unfolded.isEmpty {
                unfolded[unfolded.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                unfolded.append(String(line))
            }
        }

        var result: [String: String] = [:]
        for line in unfolded {
            guard let colon = line.firstIndex(of: ":") else {
                continue
            }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                result[name] = value
            }
        }
        return result
    }

    static func decodeHeaderValue(_ value: String) -> String {
        let pattern = #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return value
        }
        let nsValue = value as NSString
        let matches = regex.matches(in: value, range: NSRange(location: 0, length: nsValue.length))
        guard !matches.isEmpty else {
            return value
        }

        var output = ""
        var cursor = 0
        for match in matches {
            output += nsValue.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let charset = nsValue.substring(with: match.range(at: 1))
            let encoding = nsValue.substring(with: match.range(at: 2)).uppercased()
            let payload = nsValue.substring(with: match.range(at: 3))
            let data: Data?
            if encoding == "B" {
                data = Data(base64Encoded: payload)
            } else {
                data = decodeQuotedPrintable(Data(payload.replacingOccurrences(of: "_", with: " ").utf8))
            }
            if let data {
                output += string(from: data, charset: charset)
            }
            cursor = match.range.location + match.range.length
        }
        output += nsValue.substring(from: cursor)
        return output.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func messageContent(headerText: String, bodyData: Data, allowRemoteImages: Bool) -> (text: String, html: String) {
        let messageHeaders = headers(from: headerText)
        let candidates = bodyCandidates(
            headers: messageHeaders,
            bodyData: bodyData,
            depth: 0,
            allowRemoteImages: allowRemoteImages
        )
        let plainText = joinedBodyText(candidates.plainText)
        let htmlText = joinedBodyText(candidates.htmlText)
        return (
            plainText.isEmpty ? htmlText : plainText,
            candidates.htmlBody.first ?? ""
        )
    }

    static func splitRawMessage(_ data: Data) -> (headerData: Data, body: Data) {
        let split = splitHeadersAndBody(data)
        return (
            split.headers.data(using: .isoLatin1) ?? Data(split.headers.utf8),
            split.body
        )
    }

    static func plainText(fromHTML value: String) -> String {
        stripHTML(value)
    }

    static func sanitizedHTML(_ value: String, allowRemoteImages: Bool = false) -> String {
        let safeStyles = safeStyleBlocks(from: value)
        var html = value
            .replacingOccurrences(of: "(?is)<!--.*?(?:-->|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<script\\b[^>]*>.*?(?:</script>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<iframe\\b[^>]*>.*?(?:</iframe>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<object\\b[^>]*>.*?(?:</object>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<style\\b[^>]*>.*?(?:</style>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<head\\b[^>]*>.*?(?:</head>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<(?:embed|base|link|meta)\\b[^>]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)</?form\\b[^>]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<input\\b[^>]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<(?:button|textarea|select|option)\\b[^>]*>.*?</(?:button|textarea|select|option)>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)\\s+on[a-z]+\\s*=\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s>]+)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)\\s+src\\s*=\\s*\"\\s*cid:[^\"]*\"", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)\\s+src\\s*=\\s*'\\s*cid:[^']*'", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)\\s+src\\s*=\\s*cid:[^\\s>]+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*\"\\s*(?:https?:)?//[^\"]*\"\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*'\\s*(?:https?:)?//[^']*'\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*(?:https?:)?//[^\\s)]+\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)href\\s*=\\s*\"\\s*(?:javascript|data):[^\"]*\"", with: "href=\"#\"", options: .regularExpression)
            .replacingOccurrences(of: "(?is)href\\s*=\\s*'\\s*(?:javascript|data):[^']*'", with: "href=\"#\"", options: .regularExpression)
            .replacingOccurrences(of: "(?is)href\\s*=\\s*(?:javascript|data):[^\\s>]+", with: "href=\"#\"", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<!doctype[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)</?(?:html|head|body)\\b[^>]*>", with: "", options: .regularExpression)
        if !allowRemoteImages {
            html = html
                .replacingOccurrences(of: "(?is)\\s+(?:src|srcset|background)\\s*=\\s*\"\\s*(?:https?:)?//[^\"]*\"", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?is)\\s+(?:src|srcset|background)\\s*=\\s*'\\s*(?:https?:)?//[^']*'", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?is)\\s+(?:src|background)\\s*=\\s*(?:https?:)?//[^\\s>]+", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?is)<img\\b(?!(?=[^>]*\\bsrc\\s*=))[^>]*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?is)<img\\b[^>]*\\bsrc\\s*=\\s*(?:\"\\s*\"|'\\s*'|\\s)[^>]*>", with: "", options: .regularExpression)
        }
        html = html.trimmingCharacters(in: .whitespacesAndNewlines)
        if safeStyles.isEmpty {
            return html
        }
        return "<style>\(safeStyles)</style>\n\(html)"
    }

    static func compactText(_ value: String, limit: Int) -> String {
        let normalized = decodeHTMLEntities(value)
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if normalized.count <= limit {
            return normalized
        }
        return String(normalized.prefix(max(1, limit - 1))) + "…"
    }

    static func isoDate(responseText: String, headerDate: String?) -> String {
        if let date = internalDate(from: responseText) ?? mailDate(from: headerDate ?? "") {
            return ISO8601DateFormatter().string(from: date)
        }
        return ""
    }

    static func string(from data: Data, charset: String?) -> String {
        if let charset,
           let cfEncoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString).nonInvalid,
           let decoded = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))) {
            return decoded
        }
        if let decoded = String(data: data, encoding: .utf8) {
            return decoded
        }
        if let decoded = String(data: data, encoding: .isoLatin1) {
            return decoded
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeBody(_ data: Data, headers: [String: String]) -> String {
        let transfer = (headers["content-transfer-encoding"] ?? "").lowercased()
        let decodedData: Data
        if transfer == "base64" {
            let filtered = String(decoding: data, as: UTF8.self).filter { !$0.isWhitespace }
            decodedData = Data(base64Encoded: filtered) ?? data
        } else if transfer == "quoted-printable" {
            decodedData = decodeQuotedPrintable(data)
        } else {
            decodedData = data
        }
        return string(from: decodedData, charset: parameter("charset", in: headers["content-type"] ?? ""))
    }

    private static func bodyCandidates(
        headers: [String: String],
        bodyData: Data,
        depth: Int,
        allowRemoteImages: Bool
    ) -> BodyCandidates {
        guard depth < 12 else {
            return BodyCandidates()
        }

        let contentType = (headers["content-type"] ?? "text/plain").lowercased()
        let disposition = (headers["content-disposition"] ?? "").lowercased()
        if disposition.contains("attachment") {
            return BodyCandidates()
        }

        if contentType.hasPrefix("multipart/") {
            guard let boundary = parameter("boundary", in: headers["content-type"] ?? "") else {
                return BodyCandidates()
            }
            var candidates = BodyCandidates()
            for rawPart in multipartParts(bodyData, boundary: boundary) {
                let parsed = splitHeadersAndBody(rawPart)
                let partHeaders = self.headers(from: parsed.headers)
                candidates.append(
                    bodyCandidates(
                        headers: partHeaders,
                        bodyData: parsed.body,
                        depth: depth + 1,
                        allowRemoteImages: allowRemoteImages
                    )
                )
            }
            return candidates
        }

        let decoded = decodeBody(bodyData, headers: headers).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else {
            return BodyCandidates()
        }
        if contentType.hasPrefix("text/plain") {
            let text = cleanText(decoded)
            return text.isEmpty ? BodyCandidates() : BodyCandidates(plainText: [text])
        }
        if contentType.hasPrefix("text/html") {
            let text = stripHTML(decoded)
            let html = sanitizedHTML(decoded, allowRemoteImages: allowRemoteImages)
            if text.isEmpty && html.isEmpty {
                return BodyCandidates()
            }
            return BodyCandidates(
                htmlText: text.isEmpty ? [] : [text],
                htmlBody: html.isEmpty ? [] : [html]
            )
        }
        return BodyCandidates()
    }

    private static func multipartParts(_ bodyData: Data, boundary: String) -> [Data] {
        guard let rawBody = String(data: bodyData, encoding: .isoLatin1) else {
            return []
        }
        return rawBody
            .components(separatedBy: "--\(boundary)")
            .compactMap { rawPart in
                var part = rawPart
                if part.hasPrefix("--") {
                    return nil
                }
                if part.hasPrefix("\r\n") {
                    part.removeFirst(2)
                } else if part.hasPrefix("\n") {
                    part.removeFirst()
                }
                while part.hasSuffix("\r\n") {
                    part.removeLast(2)
                }
                while part.hasSuffix("\n") {
                    part.removeLast()
                }
                guard !part.isEmpty else {
                    return nil
                }
                return part.data(using: .isoLatin1)
            }
    }

    private static func splitHeadersAndBody(_ data: Data) -> (headers: String, body: Data) {
        let value = String(data: data, encoding: .isoLatin1) ?? ""
        if let range = value.range(of: "\r\n\r\n") {
            let headerText = String(value[..<range.lowerBound])
            let body = String(value[range.upperBound...]).data(using: .isoLatin1) ?? Data()
            return (headerText, body)
        }
        if let range = value.range(of: "\n\n") {
            let headerText = String(value[..<range.lowerBound])
            let body = String(value[range.upperBound...]).data(using: .isoLatin1) ?? Data()
            return (headerText, body)
        }
        return ("", data)
    }

    private static func stripHTML(_ value: String) -> String {
        let text = value
            .replacingOccurrences(of: "(?is)<!--.*?(?:-->|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<style\\b[^>]*>.*?(?:</style>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<script\\b[^>]*>.*?(?:</script>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<head\\b[^>]*>.*?(?:</head>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "(?i)</(?:p|div|tr|table|h[1-6]|li)>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<[^>]+>", with: " ", options: .regularExpression)
        return cleanText(text)
    }

    private static func cleanText(_ value: String) -> String {
        decodeHTMLEntities(value)
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n[ \t]+"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ value: String) -> String {
        let namedEntities = [
            ("&amp;", "&"),
            ("&nbsp;", " "),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'")
        ]
        var decoded = value
        for _ in 0..<2 {
            for (entity, replacement) in namedEntities {
                decoded = decoded.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
            }
        }
        guard let regex = try? NSRegularExpression(pattern: #"&#(x[0-9A-Fa-f]+|[0-9]+);"#) else {
            return decoded
        }
        let mutable = NSMutableString(string: decoded)
        let matches = regex.matches(in: decoded, range: NSRange(location: 0, length: mutable.length)).reversed()
        for match in matches {
            let raw = mutable.substring(with: match.range(at: 1))
            let number: UInt32?
            if raw.lowercased().hasPrefix("x") {
                number = UInt32(raw.dropFirst(), radix: 16)
            } else {
                number = UInt32(raw, radix: 10)
            }
            if let number, let scalar = UnicodeScalar(number) {
                mutable.replaceCharacters(in: match.range, with: String(scalar))
            }
        }
        return mutable as String
    }

    private static func safeStyleBlocks(from value: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<style\\b[^>]*>(.*?)</style>") else {
            return ""
        }
        let nsValue = value as NSString
        return regex.matches(in: value, range: NSRange(location: 0, length: nsValue.length))
            .map { nsValue.substring(with: $0.range(at: 1)) }
            .map(sanitizeCSS)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func sanitizeCSS(_ value: String) -> String {
        value
            .replacingOccurrences(of: "(?is)@import\\b[^;]*;", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)@font-face\\s*\\{.*?\\}", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*\"\\s*(?:https?:)?//[^\"]*\"\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*'\\s*(?:https?:)?//[^']*'\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*(?:https?:)?//[^\\s)]+\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)expression\\s*\\([^)]*\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)javascript\\s*:", with: "", options: .regularExpression)
    }

    private static func joinedBodyText(_ values: [String]) -> String {
        values
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    private static func decodeQuotedPrintable(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var output: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == 61 {
                if index + 2 < bytes.count, bytes[index + 1] == 13, bytes[index + 2] == 10 {
                    index += 3
                    continue
                }
                if index + 1 < bytes.count, bytes[index + 1] == 10 {
                    index += 2
                    continue
                }
                if index + 2 < bytes.count,
                   let high = hexValue(bytes[index + 1]),
                   let low = hexValue(bytes[index + 2]) {
                    output.append(high * 16 + low)
                    index += 3
                    continue
                }
            }
            output.append(bytes[index])
            index += 1
        }
        return Data(output)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57:
            return byte - 48
        case 65...70:
            return byte - 55
        case 97...102:
            return byte - 87
        default:
            return nil
        }
    }

    private static func parameter(_ name: String, in value: String) -> String? {
        let parts = value.split(separator: ";").dropFirst()
        for part in parts {
            let pair = part.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else {
                continue
            }
            let key = pair[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if key == name.lowercased() {
                return pair[1]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return nil
    }

    private static func internalDate(from value: String) -> Date? {
        guard let regex = try? NSRegularExpression(pattern: #"INTERNALDATE "([^"]+)""#) else {
            return nil
        }
        let nsValue = value as NSString
        guard let match = regex.firstMatch(in: value, range: NSRange(location: 0, length: nsValue.length)) else {
            return nil
        }
        let raw = nsValue.substring(with: match.range(at: 1))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd-MMM-yyyy HH:mm:ss Z"
        return formatter.date(from: raw)
    }

    private static func mailDate(from value: String) -> Date? {
        let formats = [
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "d MMM yyyy HH:mm:ss Z",
            "dd MMM yyyy HH:mm:ss Z"
        ]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }
}

private extension CFStringEncoding {
    var nonInvalid: CFStringEncoding? {
        self == kCFStringEncodingInvalidId ? nil : self
    }
}

@MainActor
final class MailViewModel: ObservableObject {
    @Published var accounts: [MailAccountProfile] = []
    @Published var selectedAccountID = ""
    @Published var managedAccountSelection: Set<String> = []
    @Published var accountName = ""
    @Published var readPreference: MailReadPreference = .automatic
    @Published var readMode: MailReadMode = .graph
    @Published var clientID = ""
    @Published var tenant = "common"
    @Published var scope = defaultScope
    @Published var clientSecret = ""
    @Published var refreshTokenInput = ""
    @Published var hasRefreshToken = false
    @Published var showRefreshToken = false
    @Published var emailAddress = ""
    @Published var imapAuthenticationMode: IMAPAuthenticationMode = .oauth2
    @Published var imapPassword = ""
    @Published var imapServer = defaultIMAPServer
    @Published var imapPort = defaultIMAPPort
    @Published var showIMAPPassword = false

    @Published var folder = "inbox"
    @Published var top = 20
    @Published var pages = 1
    @Published var unreadOnly = false
    @Published var includeBody = true
    @Published var allowRemoteImages = false

    @Published var messages: [MailMessage] = []
    @Published private(set) var messagesByAccountID: [String: [MailMessage]] = [:]
    @Published var selectedMessageID: MailMessage.ID?
    @Published private var locallyViewedMessageIDs: Set<MailMessage.ID> = []
    @Published var isBusy = false
    @Published private(set) var isSmartCredentialPasteActive = false
    @Published var statusText = ""
    @Published var errorMessage: String?
    @Published var microsoftSignInPrompt: MicrosoftSignInPrompt?
    @Published var microsoftSignInBrowser: MicrosoftSignInBrowser = .systemDefault
    @Published private(set) var microsoftSignInCloakAccountName: String?
    @Published private(set) var isMicrosoftSignInActive = false
    @Published private(set) var isAccountBatchRunning = false
    @Published private(set) var accountBatchCompleted = 0
    @Published private(set) var accountBatchTotal = 0
    @Published private(set) var accountBatchPurpose: AccountBatchPurpose?
    @Published private(set) var credentialStorageMode: CredentialStorageMode = .localFile
    @Published private(set) var isCredentialStorageMigrating = false

    let store: ConfigStore
    private var graphAccessTokenCache: (key: String, token: String, expiresAt: Date)?
    private var graphIdentityVerificationCacheKey: String?
    private var imapAccessTokenCache: (key: String, token: String, expiresAt: Date)?
    private let microsoftSignInPanelController = MicrosoftSignInFloatingPanelController()
    private var microsoftSignInTask: Task<Void, Never>?
    private var accountOperationTask: Task<Void, Never>?
    private var cloakLaunchProcess: Process?
    private var accountBatchTask: Task<Void, Never>?
    private var microsoftSignInID: UUID?
    private var accountOperationID: UUID?
    private var accountOperationBinding: AccountOperationBinding?

    convenience init() {
        do {
            self.init(store: try ConfigStore())
        } catch {
            fatalError(error.localizedDescription)
        }
    }

    init(store: ConfigStore) {
        self.store = store
        do {
            credentialStorageMode = store.credentialStorageMode
            try store.ensureFiles()
            loadStoredValues()
        } catch {
            fatalError(error.localizedDescription)
        }
    }

    var selectedMessage: MailMessage? {
        messages.first { $0.id == selectedMessageID }
    }

    var readModeLabel: String {
        switch readPreference {
        case .automatic:
            return "自动 · \(readMode.label)"
        case .graph:
            return MailReadMode.graph.label
        case .imap:
            return MailReadMode.imap.label
        }
    }

    var readModeSystemImage: String {
        switch readPreference {
        case .automatic:
            return "wand.and.stars"
        case .graph:
            return "network"
        case .imap:
            return "tray.and.arrow.down"
        }
    }

    var unreadCount: Int {
        messages.filter { isUnread($0) }.count
    }

    var selectedAccountDisplay: String {
        selectedAccount?.displayName ?? (accountName.isEmpty ? "未命名账号" : accountName)
    }

    var selectedAccountRenameValue: String {
        AccountNamePolicy.normalized(accountName) ?? selectedAccountDisplay
    }

    var passwordAuthenticationBlocked: Bool {
        !MicrosoftAuthenticationPolicy.passwordAuthenticationIsSupported(server: imapServer)
    }

    var effectiveAuthenticationMode: IMAPAuthenticationMode {
        MicrosoftAuthenticationPolicy.effectiveAuthenticationMode(
            readPreference: readPreference,
            configuredMode: imapAuthenticationMode
        )
    }

    var requiresMicrosoftSignInBeforeSaving: Bool {
        MicrosoftAuthenticationPolicy.requiresInteractiveSignIn(
            healthStatus: selectedAccount?.healthStatus,
            readPreference: readPreference,
            authenticationMode: effectiveAuthenticationMode,
            server: imapServer,
            storedRefreshToken: selectedAccount?.refreshToken ?? "",
            enteredRefreshToken: refreshTokenInput
        )
    }

    var microsoftAuthorizationStatusLabel: String {
        MicrosoftAuthenticationPolicy.authorizationStatusLabel(
            healthStatus: selectedAccount?.healthStatus,
            storedRefreshToken: selectedAccount?.refreshToken ?? "",
            enteredRefreshToken: refreshTokenInput
        )
    }

    var configurationActionLabel: String {
        if isBusy {
            return requiresMicrosoftSignInBeforeSaving ? "正在授权..." : "正在验证..."
        }
        return requiresMicrosoftSignInBeforeSaving ? "授权 Microsoft" : "保存并验证"
    }

    var shouldChooseCloakAccountBeforeSaving: Bool {
        MicrosoftAuthorizationOpenPolicy.shouldChooseCloakAccount(
            requiresInteractiveSignIn: requiresMicrosoftSignInBeforeSaving
        ) && microsoftSignInBrowser == .cloakPicker
    }

    var currentCloakAccountSuggestion: String? {
        CloakPickerPolicy.suggestedAccountName(
            accountName: accountName,
            emailAddress: emailAddress
        )
    }

    func cloakAccountSuggestion(forManagedAccountID id: String) -> String? {
        guard let account = accounts.first(where: { $0.id == id }) else {
            return nil
        }
        return CloakPickerPolicy.suggestedAccountName(
            accountName: account.name,
            emailAddress: account.emailAddress
        )
    }

    private var selectedAccount: MailAccountProfile? {
        accounts.first(where: { $0.id == selectedAccountID })
    }

    private var reusableOAuthTemplate: MailAccountProfile? {
        accounts.first { account in
            account.id != selectedAccountID && UUID(uuidString: account.clientID) != nil
        }
    }

    func loadStoredValues() {
        do {
            let state = try store.loadAccountState()
            credentialStorageMode = store.credentialStorageMode
            accounts = state.accounts.isEmpty ? [blankAccount(name: "默认账号")] : state.accounts
            let preferredID = state.selectedAccountID.flatMap { id in
                accounts.contains { $0.id == id } ? id : nil
            } ?? accounts[0].id
            selectedAccountID = preferredID
            managedAccountSelection = [preferredID]
            if let account = accounts.first(where: { $0.id == preferredID }) {
                applyAccount(account)
            }
            statusText = "账号配置: \(store.accountsFile.path)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setCredentialStorageMode(_ mode: CredentialStorageMode) {
        guard mode != credentialStorageMode else {
            return
        }
        guard !isBusy, !isAccountBatchRunning, !isMicrosoftSignInActive else {
            errorMessage = "请等待当前读取、批量任务或 Microsoft 授权完成后再切换凭据存储"
            return
        }

        isCredentialStorageMigrating = true
        defer { isCredentialStorageMigrating = false }
        do {
            try store.setCredentialStorageMode(
                mode,
                payload: MailAccountStorePayload(
                    selectedAccountID: selectedAccountID,
                    accounts: accounts
                )
            )
            credentialStorageMode = mode
            errorMessage = nil
            statusText = "全部账号凭据已迁移到\(mode.label)"
        } catch {
            credentialStorageMode = store.credentialStorageMode
            errorMessage = error.localizedDescription
            statusText = "凭据存储未更改"
        }
    }

    func selectAccount(id: String) {
        guard let account = accounts.first(where: { $0.id == id }) else {
            return
        }
        cancelAccountOperation(ifSwitchingTo: id)
        cancelMicrosoftSignIn()
        selectedAccountID = id
        applyAccount(account)
        messages = messagesByAccountID[id] ?? []
        selectedMessageID = nil
        locallyViewedMessageIDs = []
        graphAccessTokenCache = nil
        imapAccessTokenCache = nil
        statusText = "已切换账号: \(account.displayName)"
        do {
            try persistAccountState()
        } catch {
            errorMessage = "账号已切换，但本机选择保存失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func reauthorizeManagedAccount(
        id: String,
        browser: MicrosoftSignInBrowser? = nil,
        cloakAccountName: String? = nil
    ) -> Bool {
        guard let account = accounts.first(where: { $0.id == id }) else {
            errorMessage = "所选账号不存在"
            return false
        }
        switch AccountReauthorizationLaunchPolicy.decision(
            isBusy: isBusy,
            isAccountBatchRunning: isAccountBatchRunning,
            status: account.healthStatus,
            requiresInteractiveSignIn: account.requiresMicrosoftInteractiveSignIn
        ) {
        case .busy:
            errorMessage = "当前读取或批量任务尚未结束；完成后即可重新授权"
            statusText = "重新授权尚未开始"
            return false
        case .notRequired:
            errorMessage = "所选账号当前不需要重新授权"
            return false
        case .start:
            break
        }
        selectAccount(id: id)
        return startMicrosoftSignIn(browser: browser, cloakAccountName: cloakAccountName)
    }

    func setReadPreference(_ preference: MailReadPreference) {
        guard readPreference != preference else {
            return
        }
        readPreference = preference
        imapAuthenticationMode = MicrosoftAuthenticationPolicy.effectiveAuthenticationMode(
            readPreference: preference,
            configuredMode: imapAuthenticationMode
        )
        graphAccessTokenCache = nil
        imapAccessTokenCache = nil
        errorMessage = nil
        statusText = readPreference == .automatic
            ? "读取方式：自动（优先复用上次成功方式）"
            : "读取方式：\(readPreference.label)"
    }

    func addAccount() {
        guard !isAccountBatchRunning else {
            errorMessage = "批量任务运行时不能新增账号"
            return
        }
        cancelActiveAccountOperation()
        cancelMicrosoftSignIn()
        let selectedTemplate = selectedAccount.flatMap { UUID(uuidString: $0.clientID) == nil ? nil : $0 }
        let account = blankAccount(
            name: "账号 \(accounts.count + 1)",
            oauthTemplate: selectedTemplate ?? reusableOAuthTemplate
        )
        accounts.append(account)
        selectedAccountID = account.id
        managedAccountSelection = [account.id]
        applyAccount(account)
        messages = []
        selectedMessageID = nil
        locallyViewedMessageIDs = []
        graphAccessTokenCache = nil
        imapAccessTokenCache = nil
        do {
            try persistAccountState()
            statusText = "已新增账号，填写后点击“保存并验证”"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func renameSelectedAccount(to newName: String) {
        guard !isAccountBatchRunning else {
            errorMessage = "批量任务运行时不能重命名账号"
            return
        }
        guard let cleanName = AccountNamePolicy.normalized(newName) else {
            errorMessage = "账号名称不能为空，且不能超过 \(AccountNamePolicy.maximumLength) 个字符"
            return
        }
        guard let index = accounts.firstIndex(where: { $0.id == selectedAccountID }) else {
            errorMessage = "没有可重命名的账号"
            return
        }

        let previousAccount = accounts[index]
        let previousName = accountName
        accounts[index].name = cleanName
        accountName = cleanName
        do {
            try persistAccountState()
            errorMessage = nil
            statusText = "账号已重命名为：\(cleanName)"
        } catch {
            accounts[index] = previousAccount
            accountName = previousName
            errorMessage = error.localizedDescription
        }
    }

    func removeSelectedAccount() {
        guard accounts.count > 1 else {
            return
        }
        do {
            try deleteManagedAccounts(ids: Set([selectedAccountID]))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func importPreview(text: String) -> AccountImportPreview {
        AccountImportParser.preview(text: text, existingAccounts: accounts)
    }

    func smartPasteCredentialAndLoadFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            errorMessage = "剪贴板中没有文本"
            return
        }
        smartPasteCredentialAndLoad(text: text)
    }

    func smartPasteCredentialAndLoad(text: String) {
        guard !isBusy, !isAccountBatchRunning, !isMicrosoftSignInActive else {
            errorMessage = "请等待当前读取、批量任务或 Microsoft 授权完成"
            return
        }

        let plan: AccountSmartPastePlan
        do {
            plan = try AccountSmartPastePlanner.plan(
                text: text,
                existingAccounts: accounts,
                preferredPlaceholderID: selectedAccountID
            )
        } catch {
            errorMessage = error.localizedDescription
            statusText = "智能粘贴尚未开始"
            return
        }

        let options = AccountFetchOptions(
            folder: folder,
            top: top,
            pages: pages,
            unreadOnly: unreadOnly,
            includeBody: includeBody,
            allowRemoteImages: allowRemoteImages
        )
        let binding = AccountOperationBinding(accountID: selectedAccountID)
        let operationID = UUID()
        let startedAt = Date()
        accountOperationBinding = binding
        accountOperationID = operationID
        isBusy = true
        isSmartCredentialPasteActive = true
        errorMessage = nil
        statusText = "已识别 \(plan.account.emailAddress)，正在验证账号身份并读取邮件..."

        accountOperationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.accountOperationID == operationID {
                    self.accountOperationTask = nil
                    self.accountOperationBinding = nil
                    self.accountOperationID = nil
                    self.isBusy = false
                    self.isSmartCredentialPasteActive = false
                }
            }
            do {
                let outcome = try await AccountMailService.fetch(
                    account: plan.validationAccount,
                    options: options,
                    cacheFile: self.store.cacheFile
                )
                try Task.checkCancellation()
                guard AccountOperationMutationPolicy.canApply(
                    binding: binding,
                    selectedAccountID: self.selectedAccountID,
                    operationID: operationID,
                    currentOperationID: self.accountOperationID
                ) else {
                    throw CancellationError()
                }
                try self.commitSmartCredentialPaste(
                    plan: plan,
                    outcome: outcome,
                    startedAt: startedAt
                )
            } catch is CancellationError {
                return
            } catch {
                guard AccountOperationMutationPolicy.canApply(
                    binding: binding,
                    selectedAccountID: self.selectedAccountID,
                    operationID: operationID,
                    currentOperationID: self.accountOperationID
                ) else {
                    return
                }
                let summary = AccountErrorSanitizer.summary(error: error, account: plan.account)
                self.errorMessage = "智能粘贴失败：\(summary)"
                self.statusText = "粘贴的凭据未保存；原账号配置保持不变"
            }
        }
    }

    private func commitSmartCredentialPaste(
        plan: AccountSmartPastePlan,
        outcome: AccountFetchOutcome,
        startedAt: Date
    ) throws {
        let previousAccounts = accounts
        let previousSelectedAccountID = selectedAccountID
        let previousManagedSelection = managedAccountSelection
        let previousMessagesByAccountID = messagesByAccountID
        let previousMessages = messages
        let previousSelectedMessageID = selectedMessageID
        let previousLocallyViewedMessageIDs = locallyViewedMessageIDs
        let committed = AccountSmartPasteCommitter.apply(
            plan: plan,
            outcome: outcome,
            to: accounts,
            checkedAt: Date()
        )

        accounts = committed.accounts
        selectedAccountID = committed.account.id
        managedAccountSelection = [committed.account.id]
        applyAccount(committed.account)
        selectedMessageID = nil
        locallyViewedMessageIDs = []
        replaceMessages(with: outcome.messages, for: committed.account.id)

        do {
            try persistAccountState()
        } catch {
            accounts = previousAccounts
            selectedAccountID = previousSelectedAccountID
            managedAccountSelection = previousManagedSelection
            messagesByAccountID = previousMessagesByAccountID
            messages = previousMessages
            selectedMessageID = previousSelectedMessageID
            locallyViewedMessageIDs = previousLocallyViewedMessageIDs
            if let previousAccount = accounts.first(where: { $0.id == previousSelectedAccountID }) {
                applyAccount(previousAccount)
            }
            throw error
        }

        graphAccessTokenCache = nil
        graphIdentityVerificationCacheKey = nil
        imapAccessTokenCache = nil
        errorMessage = nil
        let elapsed = String(format: "%.1f", Date().timeIntervalSince(startedAt))
        let result = outcome.messages.isEmpty
            ? "没有读取到邮件"
            : "已读取 \(outcome.messages.count) 封邮件"
        statusText = "智能粘贴成功：\(committed.account.emailAddress)；\(result)（\(outcome.timingDetail)，\(elapsed) 秒）"
    }

    @discardableResult
    func commitAccountImport(
        preview: AccountImportPreview,
        updateExisting: Bool
    ) throws -> AccountImportMergeResult {
        guard !isAccountBatchRunning else {
            throw MailReaderError.config("批量任务运行时不能导入账号")
        }
        let previousAccounts = accounts
        let previousSelectedAccountID = selectedAccountID
        let previousSelection = managedAccountSelection
        let previousIDs = Set(accounts.map(\.id))
        let result = AccountImportPlanner.merge(
            preview: preview,
            into: accounts,
            updateExisting: updateExisting
        )
        guard result.addedCount > 0 || result.updatedCount > 0 else {
            statusText = "没有可导入的账号"
            return result
        }

        accounts = result.accounts
        let importedIDs = Set(accounts.compactMap { account in
            if !previousIDs.contains(account.id) {
                return account.id
            }
            guard updateExisting,
                  let normalized = AccountImportParser.normalizedEmail(account.emailAddress),
                  preview.rows.contains(where: {
                      $0.disposition == .existing
                          && AccountImportParser.normalizedEmail($0.emailAddress) == normalized
                  }) else {
                return nil
            }
            return account.id
        })
        managedAccountSelection = importedIDs
        if let selected = accounts.first(where: { $0.id == selectedAccountID }) {
            applyAccount(selected)
        }
        do {
            try persistAccountState()
            errorMessage = nil
            statusText = "导入完成：新增 \(result.addedCount)，更新 \(result.updatedCount)，跳过已有 \(result.skippedExistingCount)，重复 \(result.skippedDuplicateCount)，无效 \(result.invalidCount)"
            return result
        } catch {
            accounts = previousAccounts
            selectedAccountID = previousSelectedAccountID
            managedAccountSelection = previousSelection
            if let selected = accounts.first(where: { $0.id == selectedAccountID }) {
                applyAccount(selected)
            }
            throw error
        }
    }

    func deleteManagedAccounts(ids: Set<String>) throws {
        guard !isAccountBatchRunning else {
            throw MailReaderError.config("批量任务运行时不能删除账号")
        }
        guard !ids.isEmpty else { return }
        let previousAccounts = accounts
        let previousSelectedAccountID = selectedAccountID
        let previousSelection = managedAccountSelection
        let previousMessagesByAccountID = messagesByAccountID
        cancelActiveAccountOperation()
        cancelMicrosoftSignIn()

        accounts.removeAll { ids.contains($0.id) }
        for id in ids {
            messagesByAccountID.removeValue(forKey: id)
        }
        if accounts.isEmpty {
            accounts = [blankAccount(name: "默认账号")]
        }
        if !accounts.contains(where: { $0.id == selectedAccountID }) {
            selectedAccountID = accounts[0].id
        }
        managedAccountSelection.subtract(ids)
        if managedAccountSelection.isEmpty {
            managedAccountSelection = [selectedAccountID]
        }
        if let selected = accounts.first(where: { $0.id == selectedAccountID }) {
            applyAccount(selected)
            messages = messagesByAccountID[selected.id] ?? []
        }
        selectedMessageID = nil
        locallyViewedMessageIDs = []
        graphAccessTokenCache = nil
        imapAccessTokenCache = nil

        do {
            try persistAccountState()
            errorMessage = nil
            statusText = "已删除 \(ids.count) 条本机账号记录；不会删除服务器邮件或 Microsoft 账号"
        } catch {
            accounts = previousAccounts
            selectedAccountID = previousSelectedAccountID
            managedAccountSelection = previousSelection
            messagesByAccountID = previousMessagesByAccountID
            if let selected = accounts.first(where: { $0.id == selectedAccountID }) {
                applyAccount(selected)
                messages = messagesByAccountID[selected.id] ?? []
            }
            throw error
        }
    }

    func exportManagedAccounts(ids: Set<String>) {
        let selectedAccounts = accounts.filter { ids.contains($0.id) }
        let exportableAccounts = AccountCredentialExporter.exportableAccounts(from: selectedAccounts)
        guard !exportableAccounts.isEmpty else {
            errorMessage = "所选账号缺少邮箱、兼容密码、Client ID 或 Refresh Token，无法按四段格式导出"
            return
        }

        let panel = NSSavePanel()
        panel.title = "导出账号凭据"
        panel.message = "文件包含明文密码和 Refresh Token，仅保存在可信位置。"
        panel.nameFieldStringValue = "mail-accounts.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        do {
            let exportedCount = try AccountCredentialExporter.write(accounts: exportableAccounts, to: url)
            errorMessage = nil
            let skipped = selectedAccounts.count - exportableAccounts.count
            statusText = skipped == 0
                ? "已导出 \(exportedCount) 个账号凭据"
                : "已导出 \(exportedCount) 个账号；另有 \(skipped) 个账号因字段不完整而跳过"
        } catch {
            errorMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    func validateManagedAccounts(ids: Set<String>) {
        startAccountBatch(ids: ids, purpose: .validation)
    }

    func fetchManagedAccounts(ids: Set<String>) {
        startAccountBatch(ids: ids, purpose: .fetch)
    }

    func cancelAccountBatch() {
        guard isAccountBatchRunning else { return }
        accountBatchTask?.cancel()
        statusText = "正在取消批量任务..."
    }

    private func startAccountBatch(ids: Set<String>, purpose: AccountBatchPurpose) {
        guard !isAccountBatchRunning, !isBusy else {
            errorMessage = "请先等待当前操作结束"
            return
        }
        let targets = accounts.filter { ids.contains($0.id) }
        guard !targets.isEmpty else {
            errorMessage = "请先选择至少一个账号"
            return
        }

        let options: AccountFetchOptions
        switch purpose {
        case .validation:
            options = .validation
        case .fetch:
            options = AccountFetchOptions(
                folder: folder,
                top: top,
                pages: pages,
                unreadOnly: unreadOnly,
                includeBody: includeBody,
                allowRemoteImages: allowRemoteImages
            )
        }
        let cacheFile = store.cacheFile
        for index in accounts.indices where ids.contains(accounts[index].id) {
            accounts[index].healthStatus = .checking
            accounts[index].lastErrorSummary = ""
        }
        isAccountBatchRunning = true
        accountBatchCompleted = 0
        accountBatchTotal = targets.count
        accountBatchPurpose = purpose
        errorMessage = nil
        statusText = "\(purpose.label)已开始：0 / \(targets.count)"

        accountBatchTask = Task { [weak self] in
            guard let self else { return }
            let results = await AccountBatchRunner.run(
                accounts: targets,
                maximumConcurrent: AccountBatchRunner.defaultMaximumConcurrent,
                onCompletion: { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.isAccountBatchRunning else { return }
                        self.accountBatchCompleted = min(self.accountBatchCompleted + 1, self.accountBatchTotal)
                        self.statusText = "\(purpose.label)进行中：\(self.accountBatchCompleted) / \(self.accountBatchTotal)"
                    }
                }
            ) { account in
                try await AccountMailService.fetch(account: account, options: options, cacheFile: cacheFile)
            }
            let wasCancelled = Task.isCancelled
            self.finishAccountBatch(results: results, purpose: purpose, wasCancelled: wasCancelled)
        }
    }

    private func finishAccountBatch(
        results: [AccountBatchExecutionResult<AccountFetchOutcome>],
        purpose: AccountBatchPurpose,
        wasCancelled: Bool
    ) {
        let previousAccounts = accounts
        let previousMessagesByAccountID = messagesByAccountID
        let reduction = AccountBatchStateReducer.apply(
            accounts: accounts,
            results: results,
            purpose: purpose,
            checkedAt: Date()
        )
        accounts = reduction.accounts
        for (accountID, fetchedMessages) in reduction.fetchedMessagesByAccountID {
            messagesByAccountID[accountID] = fetchedMessages
        }

        if let selected = accounts.first(where: { $0.id == selectedAccountID }) {
            applyAccount(selected)
            if purpose == .fetch, let cachedMessages = messagesByAccountID[selected.id] {
                replaceMessages(with: cachedMessages, for: selected.id)
            }
        }

        do {
            try persistAccountState()
            accountBatchCompleted = min(results.count, accountBatchTotal)
            if wasCancelled {
                statusText = "\(purpose.label)已取消：完成 \(results.count) / \(accountBatchTotal)"
            } else {
                statusText = "\(purpose.label)完成：成功 \(reduction.successCount)，失败 \(reduction.failureCount)"
            }
            errorMessage = AccountBatchRecoveryPolicy.errorMessage(
                failureCount: reduction.failureCount,
                failureStatuses: results.compactMap(\.failureStatus)
            )
        } catch {
            accounts = previousAccounts
            messagesByAccountID = previousMessagesByAccountID
            if let selected = accounts.first(where: { $0.id == selectedAccountID }) {
                applyAccount(selected)
                messages = messagesByAccountID[selected.id] ?? []
            }
            errorMessage = "批量结果保存失败：\(error.localizedDescription)"
            statusText = "\(purpose.label)已完成，但本机状态保存失败"
        }
        isAccountBatchRunning = false
        accountBatchPurpose = nil
        accountBatchTask = nil
    }

    func saveConfig(cloakAccountName: String? = nil) {
        guard !isAccountBatchRunning else {
            errorMessage = "请先等待批量任务结束"
            return
        }
        if imapAuthenticationMode == .password && passwordAuthenticationBlocked {
            useOAuth2Authentication()
        }
        if requiresMicrosoftSignInBeforeSaving {
            imapAuthenticationMode = .oauth2
            startMicrosoftSignIn(
                browser: MicrosoftAuthorizationOpenPolicy.browserForSelectedCloakAccount(
                    cloakAccountName
                ),
                cloakAccountName: cloakAccountName
            )
            return
        }

        let startedAt = Date()
        run { binding in
            let outcome = try await SaveAndLoadWorkflow.run {
                switch self.readPreference {
                case .automatic:
                    try await self.validateAutomaticConfiguration(binding: binding)
                case .graph:
                    try await self.validateGraphConfiguration(preference: .graph, binding: binding)
                case .imap:
                    try await self.validateIMAPConfiguration(preference: .imap, binding: binding)
                }
            } load: {
                try await self.loadMessagesForCurrentPreference(binding: binding)
            }
            try self.ensureAccountOperationIsCurrent(binding)
            self.replaceMessages(with: outcome.messages, for: binding.accountID)
            try self.recordAccountSuccess(
                messageCount: outcome.messages.count,
                accountID: binding.accountID
            )
            self.statusText = self.messageLoadStatus(
                outcome,
                startedAt: startedAt,
                prefix: "配置保存并验证成功"
            )
        }
    }

    func saveConfigUsingSystemDefaultBrowser() {
        microsoftSignInBrowser = .systemDefault
        saveConfig()
    }

    @discardableResult
    func startMicrosoftSignIn(
        browser: MicrosoftSignInBrowser? = nil,
        cloakAccountName: String? = nil
    ) -> Bool {
        guard !isBusy, !isAccountBatchRunning else {
            errorMessage = "当前读取或批量任务尚未结束；完成后即可重新授权"
            statusText = "Microsoft 登录尚未开始"
            return false
        }

        let selectedBrowser = browser ?? microsoftSignInBrowser
        let selectedCloakAccountName: String?
        switch selectedBrowser {
        case .systemDefault:
            selectedCloakAccountName = nil
        case .cloakPicker:
            guard let normalizedName = CloakPickerPolicy.normalizedAccountName(cloakAccountName),
                  let accounts = try? CloakPickerIntegration.listAccounts(),
                  accounts.contains(where: { $0.name == normalizedName }) else {
                errorMessage = "请先从 Cloak Picker 账号列表选择一个仍可用的账号"
                statusText = "Microsoft 登录尚未开始"
                return false
            }
            selectedCloakAccountName = normalizedName
        }

        reuseOAuthRegistrationIfAvailable()

        let cleanClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTenant = tenant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "common"
            : tenant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanScope = scope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? defaultScope
            : scope.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try validateClientID(cleanClientID)
            try validateTenant(cleanTenant)
            try validateValue(cleanScope, name: "Scope")
            guard cleanScope.hasPrefix("https://graph.microsoft.com/") else {
                throw MailReaderError.config("Microsoft 登录的 Scope 必须以 https://graph.microsoft.com/ 开头")
            }
        } catch {
            errorMessage = error.localizedDescription
            statusText = "Microsoft 登录尚未开始"
            return false
        }

        microsoftSignInBrowser = selectedBrowser
        microsoftSignInCloakAccountName = selectedCloakAccountName

        isBusy = true
        isMicrosoftSignInActive = true
        errorMessage = nil
        microsoftSignInPanelController.close()
        microsoftSignInPrompt = nil
        statusText = "正在向 Microsoft 申请登录验证码..."
        let authorizationScope = MicrosoftAuthenticationPolicy.deviceAuthorizationScope(graphScope: cleanScope)
        let signInBinding = MicrosoftSignInBinding(
            accountID: selectedAccountID,
            accountName: accountName,
            emailAddress: emailAddress
        )
        let signInID = UUID()
        microsoftSignInID = signInID

        microsoftSignInTask = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let authorization = try await GraphClient.requestDeviceAuthorization(
                    clientID: cleanClientID,
                    tenant: cleanTenant,
                    scope: authorizationScope
                )
                guard self.microsoftSignInID == signInID else {
                    return
                }
                guard let verificationURL = MicrosoftAuthenticationPolicy.trustedVerificationURL(
                    authorization.verificationURI
                ) else {
                    throw MailReaderError.api("Microsoft 返回了不可信的登录地址")
                }

                let prompt = MicrosoftSignInPrompt(
                    userCode: authorization.userCode,
                    verificationURL: verificationURL,
                    emailAddress: MicrosoftAccountIdentityPolicy.expectedEmail(
                        accountName: signInBinding.accountName,
                        emailAddress: signInBinding.emailAddress
                    )
                )
                self.microsoftSignInPrompt = prompt
                self.copyMicrosoftSignInCode()
                self.microsoftSignInPanelController.show(
                    prompt: prompt,
                    copyCode: { [weak self] in self?.copyMicrosoftSignInCode() },
                    copyEmail: { [weak self] in self?.copyMicrosoftSignInEmail() },
                    reopenPage: { [weak self] in self?.reopenMicrosoftSignInPage() },
                    cancel: { [weak self] in self?.cancelMicrosoftSignIn() }
                )
                let opened = await self.openMicrosoftSignInPage(
                    verificationURL,
                    browser: selectedBrowser,
                    cloakAccountName: selectedCloakAccountName,
                    signInID: signInID
                )
                if opened {
                    if selectedBrowser == .cloakPicker {
                        self.statusText = "登录验证码已复制；正在用所选 Cloak Picker 账号打开，请在网页代码框按 ⌘V"
                    } else {
                        self.statusText = "登录验证码已复制；已用系统默认浏览器打开，请在网页代码框按 ⌘V"
                    }
                } else {
                    self.errorMessage = selectedBrowser.unavailableMessage
                    self.statusText = "登录验证码已复制；等待打开 Microsoft 登录网页"
                }

                let token = try await GraphClient.pollDeviceAuthorizationToken(
                    clientID: cleanClientID,
                    tenant: cleanTenant,
                    authorization: authorization
                )
                guard self.microsoftSignInID == signInID else {
                    return
                }
                guard let refreshToken = token.refreshToken, !refreshToken.isEmpty else {
                    throw MailReaderError.authentication("Microsoft 登录未返回 Refresh Token")
                }

                self.statusText = "Microsoft 登录成功，正在核对账号身份..."
                let profile = try await GraphClient.signedInUserProfile(accessToken: token.accessToken)
                guard self.microsoftSignInID == signInID,
                      signInBinding.isStillSelected(accountID: self.selectedAccountID) else {
                    throw CancellationError()
                }
                let verifiedEmail = try MicrosoftAccountIdentityPolicy.verifiedEmail(
                    accountName: signInBinding.accountName,
                    emailAddress: signInBinding.emailAddress,
                    authenticatedEmails: profile.authenticatedEmails
                )

                let loadStartedAt = Date()
                self.statusText = "账号身份核对成功，正在读取邮件..."
                let loadedMessages = try await GraphClient.listMessages(
                    accessToken: token.accessToken,
                    folder: self.normalizedGraphFolder(),
                    top: self.top,
                    pages: self.pages,
                    includeBody: self.includeBody,
                    unreadOnly: self.unreadOnly,
                    allowRemoteImages: self.allowRemoteImages,
                    mailboxUserPrincipalName: verifiedEmail
                )
                guard self.microsoftSignInID == signInID else {
                    return
                }
                guard signInBinding.isStillSelected(accountID: self.selectedAccountID) else {
                    throw CancellationError()
                }

                let graphConfig = MailConfig(
                    clientID: cleanClientID,
                    refreshToken: refreshToken,
                    tenant: cleanTenant,
                    scope: cleanScope,
                    clientSecret: nil,
                    cacheFile: self.store.cacheFile
                )
                let lifetime = max(300, min(token.expiresIn ?? 3_600, 3_600))
                self.readPreference = .graph
                self.readMode = .graph
                self.imapAuthenticationMode = .oauth2
                self.imapPassword = ""
                self.clientSecret = ""
                self.refreshTokenInput = refreshToken
                self.hasRefreshToken = true
                self.graphAccessTokenCache = (
                    key: self.graphTokenCacheKey(
                        config: graphConfig,
                        accountID: signInBinding.accountID,
                        mailboxUserPrincipalName: verifiedEmail
                    ),
                    token: token.accessToken,
                    expiresAt: Date().addingTimeInterval(TimeInterval(lifetime - 60))
                )
                self.graphIdentityVerificationCacheKey = self.graphIdentityCacheKey(
                    accountID: signInBinding.accountID,
                    accountName: signInBinding.accountName,
                    emailAddress: signInBinding.emailAddress,
                    accessToken: token.accessToken
                )
                try self.persistCurrentAccount(
                    graphConfig: graphConfig,
                    refreshToken: refreshToken,
                    preference: .graph,
                    accountID: signInBinding.accountID,
                    verifiedEmailAddress: verifiedEmail
                )
                try self.recordAccountSuccess(
                    messageCount: loadedMessages.count,
                    accountID: signInBinding.accountID
                )

                let outcome = (messages: loadedMessages, timingDetail: "")
                self.replaceMessages(with: loadedMessages, for: signInBinding.accountID)
                self.dismissMicrosoftSignInPrompt()
                self.errorMessage = nil
                self.statusText = self.messageLoadStatus(
                    outcome,
                    startedAt: loadStartedAt,
                    prefix: "Microsoft 登录、账号身份和 Mail.Read 验证成功"
                )
            } catch is CancellationError {
                if self.microsoftSignInID == signInID {
                    self.dismissMicrosoftSignInPrompt()
                    self.statusText = "已取消 Microsoft 登录"
                }
            } catch {
                if self.microsoftSignInID == signInID {
                    self.dismissMicrosoftSignInPrompt()
                    self.errorMessage = error.localizedDescription
                    self.statusText = "Microsoft 登录未完成；本次授权未保存"
                }
            }
            if self.microsoftSignInID == signInID {
                self.isBusy = false
                self.isMicrosoftSignInActive = false
                self.microsoftSignInTask = nil
                self.microsoftSignInID = nil
                self.microsoftSignInCloakAccountName = nil
            }
        }
        return true
    }

    func cancelMicrosoftSignIn() {
        guard microsoftSignInTask != nil || microsoftSignInPrompt != nil else {
            return
        }
        microsoftSignInTask?.cancel()
        microsoftSignInTask = nil
        microsoftSignInID = nil
        dismissMicrosoftSignInPrompt()
        isBusy = false
        isMicrosoftSignInActive = false
        microsoftSignInCloakAccountName = nil
        statusText = "已取消 Microsoft 登录"
    }

    func copyMicrosoftSignInCode() {
        guard let code = microsoftSignInPrompt?.userCode else {
            return
        }
        copyMicrosoftSignInText(code)
    }

    func copyMicrosoftSignInEmail() {
        guard let emailAddress = microsoftSignInPrompt?.emailAddress else {
            return
        }
        copyMicrosoftSignInText(emailAddress)
    }

    private func copyMicrosoftSignInText(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func clearMicrosoftSignInClipboard() {
        guard let prompt = microsoftSignInPrompt,
              MicrosoftSignInClipboardPolicy.shouldClear(
                  contents: NSPasteboard.general.string(forType: .string),
                  prompt: prompt
              ) else {
            return
        }
        NSPasteboard.general.clearContents()
    }

    private func dismissMicrosoftSignInPrompt() {
        clearMicrosoftSignInClipboard()
        microsoftSignInPrompt = nil
        microsoftSignInPanelController.close()
    }

    func reopenMicrosoftSignInPage() {
        guard let url = microsoftSignInPrompt?.verificationURL else {
            return
        }
        let selectedBrowser = microsoftSignInBrowser
        let selectedCloakAccountName = microsoftSignInCloakAccountName
        let signInID = microsoftSignInID
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            let opened = await self.openMicrosoftSignInPage(
                url,
                browser: selectedBrowser,
                cloakAccountName: selectedCloakAccountName,
                signInID: signInID
            )
            guard self.microsoftSignInPrompt?.verificationURL == url else {
                return
            }
            if opened {
                self.errorMessage = nil
                self.statusText = selectedBrowser == .cloakPicker
                    ? "登录验证码已复制；正在用所选 Cloak Picker 账号重新打开"
                    : "登录验证码已复制；已用系统默认浏览器重新打开"
            } else {
                self.errorMessage = selectedBrowser.unavailableMessage
            }
        }
    }

    private func openMicrosoftSignInPage(
        _ url: URL,
        browser: MicrosoftSignInBrowser,
        cloakAccountName: String?,
        signInID: UUID?
    ) async -> Bool {
        switch browser {
        case .systemDefault:
            return await MicrosoftBrowserLauncher.open(url, using: .systemDefault)
        case .cloakPicker:
            guard let cloakAccountName else {
                return false
            }
            do {
                let process = try CloakPickerIntegration.makeLaunchProcess(
                    accountName: cloakAccountName,
                    verificationURL: url
                )
                process.terminationHandler = { [weak self] terminatedProcess in
                    guard terminatedProcess.terminationStatus != 0 else {
                        return
                    }
                    let status = terminatedProcess.terminationStatus
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.microsoftSignInID == signInID,
                              self.microsoftSignInPrompt?.verificationURL == url else {
                            return
                        }
                        self.errorMessage = "Cloak Picker 账号启动失败（状态 \(status)）；请检查该账号的代理或隐私门禁"
                        self.statusText = "登录验证码仍可使用；修复 Cloak 账号后点击“重新打开网页”"
                    }
                }
                try process.run()
                cloakLaunchProcess = process
                return true
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
    }

    func useOAuth2Authentication() {
        let shouldClearPassword = passwordAuthenticationBlocked
        imapAuthenticationMode = .oauth2
        if shouldClearPassword {
            imapPassword = ""
        }
        reuseOAuthRegistrationIfAvailable()
        errorMessage = nil
        statusText = UUID(uuidString: clientID) == nil
            ? "已切换到 OAuth2；请填写 Client ID 后点击“保存并验证”"
            : "已切换到 OAuth2；请点击“保存并验证”"
    }

    private func reuseOAuthRegistrationIfAvailable() {
        guard clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let template = reusableOAuthTemplate else {
            return
        }
        clientID = template.clientID
        tenant = template.tenant.isEmpty ? "common" : template.tenant
        scope = template.scope.isEmpty ? defaultScope : template.scope
        clientSecret = ""
    }

    func loadMessages() {
        let startedAt = Date()
        run { binding in
            let outcome = try await self.loadMessagesForCurrentPreference(binding: binding)
            try self.ensureAccountOperationIsCurrent(binding)
            self.replaceMessages(with: outcome.messages, for: binding.accountID)
            try self.recordAccountSuccess(
                messageCount: outcome.messages.count,
                accountID: binding.accountID
            )
            self.statusText = self.messageLoadStatus(outcome, startedAt: startedAt)
        }
    }

    private func loadMessagesForCurrentPreference(
        binding: AccountOperationBinding
    ) async throws -> (messages: [MailMessage], timingDetail: String) {
        switch readPreference {
        case .automatic:
            return try await loadMessagesAutomatically(binding: binding)
        case .graph:
            return try await loadGraphMessages(preference: .graph, binding: binding)
        case .imap:
            return try await loadIMAPMessages(preference: .imap, binding: binding)
        }
    }

    private func messageLoadStatus(
        _ outcome: (messages: [MailMessage], timingDetail: String),
        startedAt: Date,
        prefix: String? = nil
    ) -> String {
        let elapsed = String(format: "%.1f", Date().timeIntervalSince(startedAt))
        let result = outcome.messages.isEmpty
            ? "没有读取到邮件（\(elapsed) 秒\(outcome.timingDetail)）"
            : "已通过 \(readModeLabel) 读取 \(outcome.messages.count) 封邮件（\(elapsed) 秒\(outcome.timingDetail)）"
        guard let prefix else {
            return result
        }
        return "\(prefix)；\(result)"
    }

    private func validateAutomaticConfiguration(binding: AccountOperationBinding) async throws {
        graphAccessTokenCache = nil
        imapAccessTokenCache = nil

        if imapAuthenticationMode == .password {
            try await validateIMAPConfiguration(preference: .automatic, binding: binding)
            return
        }

        do {
            try await validateGraphConfiguration(preference: .automatic, binding: binding)
        } catch {
            guard shouldTryAnotherMode(after: error) else {
                throw error
            }
            try requireEmailForAutomaticIMAPFallback()
            statusText = "Graph 权限不可用，正在验证 IMAP..."
            do {
                try await validateIMAPConfiguration(preference: .automatic, binding: binding)
            } catch let imapError {
                if shouldTryAnotherMode(after: imapError) {
                    throw automaticModesUnavailableError()
                }
                throw imapError
            }
        }
    }

    private func validateGraphConfiguration(
        preference: MailReadPreference,
        binding: AccountOperationBinding
    ) async throws {
        graphAccessTokenCache = nil
        statusText = "正在验证 Graph 权限..."
        let prepared = try await prepareGraphAccess(binding: binding)
        _ = try await GraphClient.listMessages(
            accessToken: prepared.accessToken,
            folder: normalizedGraphFolder(),
            top: 1,
            pages: 1,
            includeBody: false,
            unreadOnly: false,
            allowRemoteImages: false,
            mailboxUserPrincipalName: prepared.mailboxUserPrincipalName
        )
        try ensureAccountOperationIsCurrent(binding)
        try persistCurrentAccount(
            graphConfig: prepared.config,
            refreshToken: prepared.config.refreshToken,
            preference: preference,
            accountID: binding.accountID
        )
        hasRefreshToken = true
    }

    private func validateIMAPConfiguration(
        preference: MailReadPreference,
        binding: AccountOperationBinding
    ) async throws {
        imapAccessTokenCache = nil
        statusText = "正在验证 IMAP 登录..."
        let prepared = try await prepareIMAPConfig(binding: binding)
        try await IMAPClient.validateLogin(prepared.config)
        try ensureAccountOperationIsCurrent(binding)
        try persistCurrentAccount(
            imapConfig: prepared.config,
            refreshToken: prepared.refreshToken,
            preference: preference,
            accountID: binding.accountID
        )
    }

    private func loadMessagesAutomatically(
        binding: AccountOperationBinding
    ) async throws -> (messages: [MailMessage], timingDetail: String) {
        if imapAuthenticationMode == .password {
            return try await loadIMAPMessages(preference: .automatic, binding: binding)
        }

        let initialMode = AutomaticReadPolicy.initialMode(
            authenticationMode: imapAuthenticationMode,
            lastSuccessfulMode: readMode,
            hasIMAPEmail: emailAddress.trimmingCharacters(in: .whitespacesAndNewlines).contains("@")
        )
        if initialMode == .imap {
            do {
                return try await loadIMAPMessages(preference: .automatic, binding: binding)
            } catch {
                guard shouldTryAnotherMode(after: error) else {
                    throw error
                }
                statusText = "IMAP 权限不可用，正在尝试 Graph..."
                do {
                    return try await loadGraphMessages(preference: .automatic, binding: binding)
                } catch let graphError {
                    if shouldTryAnotherMode(after: graphError) {
                        throw automaticModesUnavailableError()
                    }
                    throw graphError
                }
            }
        }

        do {
            return try await loadGraphMessages(preference: .automatic, binding: binding)
        } catch {
            guard shouldTryAnotherMode(after: error) else {
                throw error
            }
            try requireEmailForAutomaticIMAPFallback()
            statusText = "Graph 权限不可用，正在尝试 IMAP..."
            do {
                return try await loadIMAPMessages(preference: .automatic, binding: binding)
            } catch let imapError {
                if shouldTryAnotherMode(after: imapError) {
                    throw automaticModesUnavailableError()
                }
                throw imapError
            }
        }
    }

    private func loadGraphMessages(
        preference: MailReadPreference,
        binding: AccountOperationBinding
    ) async throws -> (messages: [MailMessage], timingDetail: String) {
        statusText = "正在更新 Microsoft 登录凭据..."
        let prepared = try await prepareGraphAccess(binding: binding)
        statusText = "正在读取 Graph 邮件..."
        let loaded = try await GraphClient.listMessages(
            accessToken: prepared.accessToken,
            folder: normalizedGraphFolder(),
            top: top,
            pages: pages,
            includeBody: includeBody,
            unreadOnly: unreadOnly,
            allowRemoteImages: allowRemoteImages,
            mailboxUserPrincipalName: prepared.mailboxUserPrincipalName
        )
        try ensureAccountOperationIsCurrent(binding)
        let boundAccount = accounts.first(where: { $0.id == binding.accountID })
        let shouldPersist = prepared.config.refreshToken != refreshTokenInput
            || boundAccount?.readMode != .graph
            || boundAccount?.readPreference != preference
        if shouldPersist {
            try persistCurrentAccount(
                graphConfig: prepared.config,
                refreshToken: prepared.config.refreshToken,
                preference: preference,
                accountID: binding.accountID
            )
        }
        hasRefreshToken = true
        return (loaded, "")
    }

    private func loadIMAPMessages(
        preference: MailReadPreference,
        binding: AccountOperationBinding
    ) async throws -> (messages: [MailMessage], timingDetail: String) {
        statusText = "正在连接 IMAP 服务器..."
        let prepared = try await prepareIMAPConfig(binding: binding)
        statusText = includeBody ? "正在批量读取邮件和正文..." : "正在批量读取邮件列表..."
        let result = try await IMAPClient.listMessages(config: prepared.config, top: top, pages: pages)
        try ensureAccountOperationIsCurrent(binding)
        let boundAccount = accounts.first(where: { $0.id == binding.accountID })
        let shouldPersist = (imapAuthenticationMode == .oauth2 && prepared.refreshToken != refreshTokenInput)
            || boundAccount?.readMode != .imap
            || boundAccount?.readPreference != preference
        if shouldPersist {
            try persistCurrentAccount(
                imapConfig: prepared.config,
                refreshToken: prepared.refreshToken,
                preference: preference,
                accountID: binding.accountID
            )
        }
        return (result.messages, result.reusedSession ? "，已复用登录" : "，首次连接")
    }

    private func shouldTryAnotherMode(after error: Error) -> Bool {
        guard let mailError = error as? MailReaderError else {
            return false
        }
        return AutomaticReadPolicy.shouldFallback(after: mailError)
    }

    private func requireEmailForAutomaticIMAPFallback() throws {
        let cleanEmail = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanEmail.contains("@"), cleanEmail.count <= 254 else {
            throw MailReaderError.config("Graph 权限不可用。如需自动尝试 IMAP，请填写邮箱地址；也可以重新授权 Graph Mail.Read。")
        }
    }

    private func automaticModesUnavailableError() -> MailReaderError {
        .modeUnavailable(
            "自动检测失败：当前授权无法使用 Graph Mail.Read 或 IMAP.AccessAsUser.All。请重新授权，或在高级设置中手动指定读取方式。"
        )
    }

    private func replaceMessages(with loaded: [MailMessage], for accountID: String) {
        guard !accountID.isEmpty else { return }
        messagesByAccountID[accountID] = loaded
        guard selectedAccountID == accountID else { return }
        let previousSelection = selectedMessageID
        messages = loaded

        let loadedIDs = Set(loaded.map(\.id))
        locallyViewedMessageIDs.formIntersection(loadedIDs)
        selectedMessageID = MessageSelectionPolicy.selectionAfterReload(
            previousID: previousSelection,
            loadedIDs: loadedIDs
        )
    }

    func selectMessage(id: MailMessage.ID?) {
        selectedMessageID = id
        guard let id else {
            return
        }
        locallyViewedMessageIDs.insert(id)
    }

    func isUnread(_ message: MailMessage) -> Bool {
        !message.isRead && !locallyViewedMessageIDs.contains(message.id)
    }

    func readStatusText(for message: MailMessage) -> String {
        if message.isRead {
            return "已读"
        }
        if locallyViewedMessageIDs.contains(message.id) {
            return "本机已查看"
        }
        return "未读"
    }

    func openSelectedInOutlook() {
        guard let raw = selectedMessage?.webLink, let url = URL(string: raw) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func openConfigFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([store.envFile])
    }

    private func run(
        _ operation: @escaping (AccountOperationBinding) async throws -> Void
    ) {
        guard !isBusy, !isAccountBatchRunning else {
            return
        }
        let binding = AccountOperationBinding(accountID: selectedAccountID)
        let operationID = UUID()
        accountOperationBinding = binding
        accountOperationID = operationID
        isBusy = true
        errorMessage = nil
        accountOperationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.accountOperationID == operationID {
                    self.accountOperationTask = nil
                    self.accountOperationBinding = nil
                    self.accountOperationID = nil
                    self.isBusy = false
                }
            }
            do {
                try await operation(binding)
                try self.ensureAccountOperationIsCurrent(binding)
                guard AccountOperationMutationPolicy.canApply(
                    binding: binding,
                    selectedAccountID: self.selectedAccountID,
                    operationID: operationID,
                    currentOperationID: self.accountOperationID
                ) else {
                    throw CancellationError()
                }
            } catch is CancellationError {
                return
            } catch {
                guard AccountOperationMutationPolicy.canApply(
                    binding: binding,
                    selectedAccountID: self.selectedAccountID,
                    operationID: operationID,
                    currentOperationID: self.accountOperationID
                ) else {
                    return
                }
                self.recordAccountFailure(error, accountID: binding.accountID)
                self.errorMessage = error.localizedDescription
                self.statusText = "操作失败；请检查上方错误提示"
            }
        }
    }

    private func ensureAccountOperationIsCurrent(_ binding: AccountOperationBinding) throws {
        try Task.checkCancellation()
        guard binding.isStillSelected(accountID: selectedAccountID) else {
            throw CancellationError()
        }
    }

    private func cancelAccountOperation(ifSwitchingTo accountID: String) {
        guard let binding = accountOperationBinding,
              !binding.isStillSelected(accountID: accountID) else {
            return
        }
        cancelActiveAccountOperation()
    }

    private func cancelActiveAccountOperation() {
        guard accountOperationTask != nil else { return }
        accountOperationTask?.cancel()
        accountOperationTask = nil
        accountOperationBinding = nil
        accountOperationID = nil
        isBusy = false
        isSmartCredentialPasteActive = false
    }

    private func recordAccountSuccess(messageCount: Int, accountID: String) throws {
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else {
            return
        }
        let previousAccount = accounts[index]
        let shouldPersist = previousAccount.healthStatus != .healthy
            || !previousAccount.lastErrorSummary.isEmpty
            || previousAccount.lastMessageCount != messageCount
        accounts[index].healthStatus = .healthy
        accounts[index].lastCheckedAt = Date()
        accounts[index].lastErrorSummary = ""
        accounts[index].lastMessageCount = messageCount
        guard shouldPersist else { return }
        do {
            try persistAccountState()
        } catch {
            accounts[index] = previousAccount
            throw error
        }
    }

    private func recordAccountFailure(_ error: Error, accountID: String) {
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else {
            return
        }
        let account = accounts[index]
        accounts[index].healthStatus = AccountHealthClassifier.status(for: error)
        accounts[index].lastCheckedAt = Date()
        accounts[index].lastErrorSummary = AccountErrorSanitizer.summary(error: error, account: account)
        try? persistAccountState()
    }

    private func currentGraphConfig() throws -> MailConfig {
        let cleanClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTenant = tenant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "common" : tenant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanScope = scope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultScope : scope.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let refreshToken = refreshTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)

        try validateClientID(cleanClientID)
        try validateTenant(cleanTenant)
        try validateValue(cleanScope, name: "Scope")
        if !cleanScope.hasPrefix("https://graph.microsoft.com/") {
            throw MailReaderError.config("Scope 必须以 https://graph.microsoft.com/ 开头")
        }
        if refreshToken.count < 40 {
            throw MailReaderError.authorizationRequired(
                "缺少 Refresh Token，或格式不正确；请授权 Microsoft 账号"
            )
        }

        return MailConfig(
            clientID: cleanClientID,
            refreshToken: refreshToken,
            tenant: cleanTenant,
            scope: cleanScope,
            clientSecret: cleanSecret.isEmpty ? nil : cleanSecret,
            cacheFile: store.cacheFile
        )
    }

    private func prepareGraphAccess(
        binding: AccountOperationBinding
    ) async throws -> (config: MailConfig, accessToken: String, mailboxUserPrincipalName: String?) {
        try ensureAccountOperationIsCurrent(binding)
        let baseConfig = try currentGraphConfig()
        let mailboxUserPrincipalName = MicrosoftAccountIdentityPolicy.expectedEmail(
            accountName: accountName,
            emailAddress: emailAddress
        )
        let config = MailConfig(
            clientID: baseConfig.clientID,
            refreshToken: baseConfig.refreshToken,
            tenant: baseConfig.tenant,
            scope: MicrosoftAuthenticationPolicy.graphRefreshScope(
                graphScope: baseConfig.scope,
                mailboxUserPrincipalName: mailboxUserPrincipalName
            ),
            clientSecret: baseConfig.clientSecret,
            cacheFile: baseConfig.cacheFile
        )
        let cacheKey = graphTokenCacheKey(
            config: config,
            accountID: binding.accountID,
            mailboxUserPrincipalName: mailboxUserPrincipalName
        )
        if let cached = graphAccessTokenCache,
           cached.key == cacheKey,
           cached.expiresAt > Date() {
            try await verifyGraphIdentity(
                accessToken: cached.token,
                binding: binding,
                mailboxUserPrincipalName: mailboxUserPrincipalName
            )
            return (config, cached.token, mailboxUserPrincipalName)
        }

        let token = try await GraphClient.exchangeRefreshToken(config)
        try ensureAccountOperationIsCurrent(binding)
        let effectiveRefreshToken = token.refreshToken.flatMap { $0.isEmpty ? nil : $0 } ?? config.refreshToken
        let effectiveConfig = MailConfig(
            clientID: config.clientID,
            refreshToken: effectiveRefreshToken,
            tenant: config.tenant,
            scope: config.scope,
            clientSecret: config.clientSecret,
            cacheFile: config.cacheFile
        )
        let lifetime = max(300, min(token.expiresIn ?? 3_600, 3_600))
        try await verifyGraphIdentity(
            accessToken: token.accessToken,
            binding: binding,
            mailboxUserPrincipalName: mailboxUserPrincipalName
        )
        graphAccessTokenCache = (
            key: graphTokenCacheKey(
                config: effectiveConfig,
                accountID: binding.accountID,
                mailboxUserPrincipalName: mailboxUserPrincipalName
            ),
            token: token.accessToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(lifetime - 60))
        )
        return (effectiveConfig, token.accessToken, mailboxUserPrincipalName)
    }

    private func verifyGraphIdentity(
        accessToken: String,
        binding: AccountOperationBinding,
        mailboxUserPrincipalName: String?
    ) async throws {
        guard mailboxUserPrincipalName == nil else {
            return
        }
        try ensureAccountOperationIsCurrent(binding)
        guard let account = accounts.first(where: { $0.id == binding.accountID }) else {
            throw CancellationError()
        }
        let cacheKey = graphIdentityCacheKey(
            accountID: binding.accountID,
            accountName: account.name,
            emailAddress: account.emailAddress,
            accessToken: accessToken
        )
        if graphIdentityVerificationCacheKey == cacheKey {
            return
        }
        let profile = try await GraphClient.signedInUserProfile(accessToken: accessToken)
        try ensureAccountOperationIsCurrent(binding)
        _ = try MicrosoftAccountIdentityPolicy.verifiedEmail(
            accountName: account.name,
            emailAddress: account.emailAddress,
            authenticatedEmails: profile.authenticatedEmails
        )
        graphIdentityVerificationCacheKey = cacheKey
    }

    private func graphIdentityCacheKey(
        accountID: String,
        accountName: String,
        emailAddress: String,
        accessToken: String
    ) -> String {
        let expectedEmail = MicrosoftAccountIdentityPolicy.expectedEmail(
            accountName: accountName,
            emailAddress: emailAddress
        ) ?? ""
        return "\(accountID)|\(expectedEmail)|\(accessToken.hashValue)"
    }

    private func graphTokenCacheKey(
        config: MailConfig,
        accountID: String,
        mailboxUserPrincipalName: String?
    ) -> String {
        [
            accountID,
            mailboxUserPrincipalName ?? "",
            config.clientID,
            config.tenant,
            config.scope,
            String(config.refreshToken.hashValue),
            String((config.clientSecret ?? "").hashValue)
        ].joined(separator: "|")
    }

    private func prepareIMAPConfig(
        binding: AccountOperationBinding
    ) async throws -> (config: IMAPConfig, refreshToken: String) {
        try ensureAccountOperationIsCurrent(binding)
        if imapAuthenticationMode == .password {
            return (try currentIMAPConfig(authentication: .password(imapPassword)), refreshTokenInput)
        }

        let oauthConfig = try currentIMAPOAuthConfig()
        let cacheKey = imapTokenCacheKey(config: oauthConfig, accountID: binding.accountID)
        if let cached = imapAccessTokenCache,
           cached.key == cacheKey,
           cached.expiresAt > Date() {
            return (
                try currentIMAPConfig(authentication: .oauth2(accessToken: cached.token)),
                oauthConfig.refreshToken
            )
        }

        let token = try await GraphClient.exchangeRefreshToken(oauthConfig)
        try ensureAccountOperationIsCurrent(binding)
        let rotatedRefreshToken = token.refreshToken.flatMap { $0.isEmpty ? nil : $0 } ?? oauthConfig.refreshToken
        let lifetime = max(300, min(token.expiresIn ?? 3_600, 3_600))
        imapAccessTokenCache = (
            key: cacheKey,
            token: token.accessToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(lifetime - 60))
        )
        return (
            try currentIMAPConfig(authentication: .oauth2(accessToken: token.accessToken)),
            rotatedRefreshToken
        )
    }

    private func imapTokenCacheKey(config: MailConfig, accountID: String) -> String {
        [
            accountID,
            config.clientID,
            config.tenant,
            emailAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        ].joined(separator: "|")
    }

    private func currentIMAPOAuthConfig() throws -> MailConfig {
        let cleanClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTenant = tenant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "common" : tenant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let refreshToken = refreshTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)

        try validateClientID(cleanClientID)
        try validateTenant(cleanTenant)
        if refreshToken.count < 40 {
            throw MailReaderError.authorizationRequired(
                "IMAP OAuth2 需要有效的 Refresh Token；请授权 Microsoft 账号"
            )
        }

        return MailConfig(
            clientID: cleanClientID,
            refreshToken: refreshToken,
            tenant: cleanTenant,
            scope: defaultIMAPScope,
            clientSecret: cleanSecret.isEmpty ? nil : cleanSecret,
            cacheFile: store.cacheFile
        )
    }

    private func currentIMAPConfig(authentication: IMAPAuthentication) throws -> IMAPConfig {
        let cleanEmail = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanServer = imapServer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultIMAPServer : imapServer.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMailbox = normalizedIMAPMailbox()

        try validateValue(cleanEmail, name: "邮箱地址")
        try validateValue(cleanServer, name: "IMAP Server")
        try validateValue(cleanMailbox, name: "邮箱文件夹")
        if !cleanEmail.contains("@") || cleanEmail.count > 254 {
            throw MailReaderError.config("邮箱地址格式不正确")
        }
        if case .password(let password) = authentication {
            if !MicrosoftAuthenticationPolicy.passwordAuthenticationIsSupported(server: cleanServer) {
                throw MailReaderError.config(
                    "Outlook/Microsoft 365 已停用 IMAP 账号密码登录。请切换到 OAuth2，并点击“使用 Microsoft 登录”。"
                )
            }
            try validateValue(password, name: "IMAP 密码")
            if password.isEmpty {
                throw MailReaderError.config("缺少 IMAP 密码或应用专用密码")
            }
        }
        if cleanServer.count > 253 || cleanServer.range(of: #"^[A-Za-z0-9][A-Za-z0-9.-]*[A-Za-z0-9]$"#, options: .regularExpression) == nil {
            throw MailReaderError.config("IMAP Server 不合法")
        }
        if !(1...65535).contains(imapPort) {
            throw MailReaderError.config("IMAP Port 必须在 1 到 65535 之间")
        }

        return IMAPConfig(
            emailAddress: cleanEmail,
            authentication: authentication,
            server: cleanServer,
            port: imapPort,
            mailbox: cleanMailbox,
            unreadOnly: unreadOnly,
            includeBody: includeBody,
            allowRemoteImages: allowRemoteImages
        )
    }

    private func blankAccount(
        name: String,
        oauthTemplate: MailAccountProfile? = nil
    ) -> MailAccountProfile {
        let inheritedClientID = oauthTemplate.flatMap { UUID(uuidString: $0.clientID) == nil ? nil : $0.clientID }
            ?? defaultClientID
        let inheritedTenant = oauthTemplate?.tenant.isEmpty == false ? oauthTemplate?.tenant ?? "common" : "common"
        let inheritedScope = oauthTemplate?.scope.isEmpty == false ? oauthTemplate?.scope ?? defaultScope : defaultScope
        return MailAccountProfile(
            id: UUID().uuidString,
            name: name,
            readPreference: .automatic,
            readMode: .graph,
            clientID: inheritedClientID,
            tenant: inheritedTenant,
            scope: inheritedScope,
            clientSecret: "",
            refreshToken: "",
            emailAddress: "",
            imapAuthenticationMode: .oauth2,
            imapPassword: "",
            imapServer: defaultIMAPServer,
            imapPort: defaultIMAPPort
        )
    }

    private func applyAccount(_ account: MailAccountProfile) {
        accountName = account.name
        readPreference = account.readPreference
        readMode = account.readMode
        clientID = account.clientID
        tenant = account.tenant.isEmpty ? "common" : account.tenant
        scope = account.scope.isEmpty ? defaultScope : account.scope
        clientSecret = runtimeCredential(account.clientSecret)
        refreshTokenInput = account.refreshToken
        hasRefreshToken = !account.refreshToken.isEmpty
        emailAddress = account.emailAddress
        imapAuthenticationMode = MicrosoftAuthenticationPolicy.effectiveAuthenticationMode(
            readPreference: account.readPreference,
            configuredMode: account.imapAuthenticationMode
        )
        imapPassword = account.imapPassword
        imapServer = account.imapServer.isEmpty ? defaultIMAPServer : account.imapServer
        imapPort = account.imapPort == 0 ? defaultIMAPPort : account.imapPort
        showRefreshToken = false
        showIMAPPassword = false
    }

    private func persistCurrentAccount(
        graphConfig: MailConfig,
        refreshToken: String,
        preference: MailReadPreference,
        accountID: String,
        verifiedEmailAddress: String? = nil
    ) throws {
        guard selectedAccountID == accountID else {
            throw CancellationError()
        }
        let cleanName = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = MailAccountProfile(
            id: accountID,
            name: cleanName.isEmpty ? "账号 \(accounts.count + 1)" : cleanName,
            readPreference: preference,
            readMode: .graph,
            clientID: graphConfig.clientID,
            tenant: graphConfig.tenant,
            scope: graphConfig.scope,
            clientSecret: runtimeCredential(graphConfig.clientSecret ?? ""),
            refreshToken: refreshToken,
            emailAddress: (verifiedEmailAddress ?? emailAddress)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            imapAuthenticationMode: MicrosoftAuthenticationPolicy.effectiveAuthenticationMode(
                readPreference: preference,
                configuredMode: imapAuthenticationMode
            ),
            imapPassword: imapPassword.trimmingCharacters(in: .whitespacesAndNewlines),
            imapServer: imapServer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultIMAPServer : imapServer.trimmingCharacters(in: .whitespacesAndNewlines),
            imapPort: imapPort
        )

        try persistAccount(account)
        try syncLegacyConfig(account)
    }

    private func persistCurrentAccount(
        imapConfig: IMAPConfig,
        refreshToken: String,
        preference: MailReadPreference,
        accountID: String
    ) throws {
        guard selectedAccountID == accountID else {
            throw CancellationError()
        }
        let cleanName = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = MailAccountProfile(
            id: accountID,
            name: cleanName.isEmpty ? "账号 \(accounts.count + 1)" : cleanName,
            readPreference: preference,
            readMode: .imap,
            clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
            tenant: tenant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "common" : tenant.trimmingCharacters(in: .whitespacesAndNewlines),
            scope: scope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultScope : scope.trimmingCharacters(in: .whitespacesAndNewlines),
            clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines),
            refreshToken: refreshToken,
            emailAddress: imapConfig.emailAddress,
            imapAuthenticationMode: imapAuthenticationMode,
            imapPassword: imapPassword,
            imapServer: imapConfig.server,
            imapPort: imapConfig.port
        )

        try persistAccount(account)
    }

    private func persistAccount(_ account: MailAccountProfile) throws {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        selectedAccountID = account.id
        applyAccount(account)
        try persistAccountState()
    }

    private func persistAccountState() throws {
        let payload = MailAccountStorePayload(selectedAccountID: selectedAccountID, accounts: accounts)
        try store.saveAccountState(payload)
    }

    private func syncLegacyConfig(_ account: MailAccountProfile) throws {
        try store.saveLegacyMetadata(
            clientID: account.clientID,
            tenant: account.tenant,
            scope: account.scope
        )
        try store.removeLegacyCredentialFiles()
    }

    private func accountLooksUsable(_ account: MailAccountProfile) -> Bool {
        switch account.readPreference {
        case .graph:
            return UUID(uuidString: account.clientID) != nil && account.refreshToken.count >= 40
        case .imap:
            if account.imapAuthenticationMode == .oauth2 {
                return account.emailAddress.contains("@") && UUID(uuidString: account.clientID) != nil && account.refreshToken.count >= 40
            }
            return MicrosoftAuthenticationPolicy.passwordAuthenticationIsSupported(server: account.imapServer)
                && account.emailAddress.contains("@")
                && !account.imapPassword.isEmpty
        case .automatic:
            if account.imapAuthenticationMode == .password {
                return MicrosoftAuthenticationPolicy.passwordAuthenticationIsSupported(server: account.imapServer)
                    && account.emailAddress.contains("@")
                    && !account.imapPassword.isEmpty
            }
            return UUID(uuidString: account.clientID) != nil && account.refreshToken.count >= 40
        }
    }

    private func normalizedGraphFolder() -> String {
        let value = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "inbox" : value
    }

    private func normalizedIMAPMailbox() -> String {
        let value = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || value.lowercased() == "inbox" {
            return "INBOX"
        }
        return value
    }

    private func validateClientID(_ value: String) throws {
        if UUID(uuidString: value) == nil {
            throw MailReaderError.config("Client ID 应该是 Azure/Microsoft Entra 应用的 GUID")
        }
    }

    private func validateTenant(_ value: String) throws {
        if ["common", "organizations", "consumers"].contains(value) {
            return
        }
        try validateValue(value, name: "Tenant")
        let pattern = #"^[A-Za-z0-9][A-Za-z0-9.-]{1,250}[A-Za-z0-9]$"#
        if value.range(of: pattern, options: .regularExpression) == nil {
            throw MailReaderError.config("Tenant 不合法；可用 common、consumers、organizations、租户域名或 tenant id")
        }
    }

    private func validateValue(_ value: String, name: String) throws {
        if value.contains("\n") || value.contains("\r") || value.contains("\0") {
            throw MailReaderError.config("\(name) 包含非法控制字符")
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        HSplitView {
            SidebarView()
                .frame(minWidth: 320, idealWidth: 340, maxWidth: 390)

            VStack(spacing: 12) {
                DashboardHeaderView()
                if let error = model.errorMessage, !error.isEmpty {
                    ErrorBanner(message: error)
                }

                HSplitView {
                    MessageListView()
                        .frame(minWidth: 380, idealWidth: 470)
                    MessageDetailView()
                        .frame(minWidth: 420)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.04), radius: 10, y: 3)
            }
            .padding(12)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 1080, maxWidth: .infinity, minHeight: 700, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if model.isMicrosoftSignInActive {
                MicrosoftSignInProgressView()
                    .frame(maxWidth: 500)
                    .padding(.top, 18)
                    .padding(.horizontal, 18)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.isMicrosoftSignInActive)
    }
}

struct SidebarView: View {
    @EnvironmentObject private var model: MailViewModel
    @State private var showAdvancedConfig = false
    @State private var showReadOptions = false
    @State private var showRenameAccount = false
    @State private var showAccountManager = false
    @State private var showCloakAccountPicker = false
    @State private var renameDraft = ""

    var body: some View {
        sidebarScrollView { viewportHeight in
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 11) {
                    MicrosoftMark()
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Microsoft Mail Reader")
                            .font(.title3.weight(.semibold))
                        Label("本机只读", systemImage: "lock.shield.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 2)

                Spacer(minLength: 14)

                SidebarSection(title: "账号与连接", systemImage: "person.crop.circle") {
                    VStack(alignment: .leading, spacing: 12) {
                        SmartCredentialPasteAction()

                        Divider()

                        Picker("当前账号", selection: $model.selectedAccountID) {
                            ForEach(model.accounts) { account in
                                Text(account.displayName).tag(account.id)
                            }
                        }
                        .onChange(of: model.selectedAccountID) { _, newValue in
                            model.selectAccount(id: newValue)
                        }
                        HStack(spacing: 8) {
                            Button {
                                model.addAccount()
                            } label: {
                                Label("新增", systemImage: "plus")
                            }
                            .buttonStyle(.bordered)
                            Button {
                                showAccountManager = true
                            } label: {
                                Label("管理", systemImage: "person.3")
                            }
                            .buttonStyle(.bordered)
                            Button {
                                renameDraft = model.selectedAccountRenameValue
                                showRenameAccount = true
                            } label: {
                                Label("重命名", systemImage: "pencil")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.bordered)
                            .help("重命名当前账号…")
                            Button(role: .destructive) {
                                model.removeSelectedAccount()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.bordered)
                            .disabled(model.accounts.count <= 1)
                            .help("删除当前账号")
                            Spacer(minLength: 0)
                        }
                        switch model.readPreference {
                        case .automatic:
                            AutomaticCredentialFields()
                        case .graph:
                            GraphCredentialFields()
                        case .imap:
                            IMAPCredentialFields()
                        }

                        DisclosureGroup("高级设置", isExpanded: $showAdvancedConfig) {
                            VStack(alignment: .leading, spacing: 10) {
                                Picker(
                                    "读取方式",
                                    selection: Binding(
                                        get: { model.readPreference },
                                        set: { model.setReadPreference($0) }
                                    )
                                ) {
                                    ForEach(MailReadPreference.allCases) { preference in
                                        Text(preference.label).tag(preference)
                                    }
                                }
                                .pickerStyle(.menu)
                                .help("自动模式复用上次成功方式，只在权限不匹配时尝试另一种方式")

                                if model.readPreference == .graph || model.imapAuthenticationMode == .oauth2 {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("应用 Client ID")
                                            .font(.caption.weight(.medium))
                                        TextField("Microsoft 应用 Client ID", text: $model.clientID)
                                            .textFieldStyle(.roundedBorder)
                                        Text("默认已填写；所有账号通常共用同一个 Client ID，新账号也会自动复用。")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    TextField("Tenant", text: $model.tenant)
                                        .textFieldStyle(.roundedBorder)
                                }
                                if model.readPreference == .graph
                                    || (model.readPreference == .automatic && model.imapAuthenticationMode == .oauth2) {
                                    TextField("Scope", text: $model.scope)
                                        .textFieldStyle(.roundedBorder)
                                }
                                if model.readPreference == .graph || model.imapAuthenticationMode == .oauth2 {
                                    Picker("首次授权打开方式", selection: $model.microsoftSignInBrowser) {
                                        ForEach(MicrosoftSignInBrowser.allCases) { browser in
                                            Text(browser.label).tag(browser)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                    .help("仅用于“保存并验证”触发的首次登录；账号管理的“重新授权”会固定先选择 Cloak Picker 账号")
                                    SecureField("Client Secret（可选）", text: $model.clientSecret)
                                        .textFieldStyle(.roundedBorder)
                                }
                                if model.readPreference != .graph {
                                    TextField("IMAP Server", text: $model.imapServer)
                                        .textFieldStyle(.roundedBorder)
                                    Stepper(value: $model.imapPort, in: 1...65535) {
                                        Text("端口: \(model.imapPort)")
                                    }
                                }
                                Button {
                                    model.openConfigFolder()
                                } label: {
                                    Label("打开配置文件", systemImage: "folder")
                                }
                            }
                            .padding(.top, 8)
                        }

                        Button {
                            if model.shouldChooseCloakAccountBeforeSaving {
                                showCloakAccountPicker = true
                            } else {
                                model.saveConfig()
                            }
                        } label: {
                            Label(
                                model.configurationActionLabel,
                                systemImage: model.isBusy ? "hourglass" : "checkmark.shield"
                            )
                                .frame(maxWidth: .infinity)
                        }
                            .buttonStyle(.bordered)
                            .keyboardShortcut("s", modifiers: [.command])
                            .disabled(model.isBusy)
                            .acceptsFirstMouse()

                    }
                }

                Spacer(minLength: 14)

                SidebarSection(title: "读取选项", systemImage: "slider.horizontal.3") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("只看未读", isOn: $model.unreadOnly)
                        Stepper(value: $model.top, in: 1...50) {
                            Text("每页邮件: \(model.top) 封")
                        }
                        Stepper(value: $model.pages, in: 1...5) {
                            Text("读取页数: \(model.pages) 页")
                        }
                        DisclosureGroup("高级读取设置", isExpanded: $showReadOptions) {
                            VStack(alignment: .leading, spacing: 10) {
                                Toggle("读取完整正文（默认开启）", isOn: $model.includeBody)
                                Text("邮件文件夹")
                                    .font(.caption.weight(.medium))
                                TextField(
                                    model.readPreference == .imap || (model.readPreference == .automatic && model.readMode == .imap)
                                        ? "收件箱（INBOX）"
                                        : "收件箱（inbox）",
                                    text: $model.folder
                                )
                                    .textFieldStyle(.roundedBorder)
                                Text("inbox 就是“收件箱”。留空或填写 inbox 都会读取收件箱；也可以填写其他邮件文件夹名称。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Toggle("加载远程图片", isOn: $model.allowRemoteImages)
                                Text("默认关闭，避免邮件图片服务器记录你的打开行为。打开后需要重新读取邮件。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 8)
                        }
                        Button {
                            model.loadMessages()
                        } label: {
                            Label(model.isBusy ? "正在读取..." : "读取邮件列表", systemImage: model.isBusy ? "hourglass" : "tray.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.isBusy)
                            .acceptsFirstMouse()
                    }
                }

                Spacer(minLength: 14)

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: model.isBusy ? "arrow.triangle.2.circlepath" : "checkmark.circle")
                        .foregroundStyle(model.isBusy ? Color.accentColor : Color.secondary)
                    Text(model.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.25), lineWidth: 1)
                )
            }
            .frame(
                maxWidth: .infinity,
                minHeight: max(0, viewportHeight - 32),
                alignment: .topLeading
            )
            .padding(16)
        }
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.055), Color(nsColor: .windowBackgroundColor)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .alert("重命名账号", isPresented: $showRenameAccount) {
            TextField("账号名称", text: $renameDraft)
            Button("取消", role: .cancel) {}
            Button("重命名") {
                model.renameSelectedAccount(to: renameDraft)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(AccountNamePolicy.normalized(renameDraft) == nil)
        } message: {
            Text("名称仅用于本机区分账号。")
        }
        .sheet(isPresented: $showAccountManager) {
            AccountManagerView()
                .environmentObject(model)
                .presentationSizing(.fitted)
        }
        .sheet(isPresented: $showCloakAccountPicker) {
            CloakPickerAccountSelectionView(
                suggestedAccountName: model.currentCloakAccountSuggestion,
                onSelect: { account in
                    model.saveConfig(cloakAccountName: account.name)
                },
                onUseSystemDefaultBrowser: {
                    model.saveConfigUsingSystemDefaultBrowser()
                }
            )
        }
    }

    private func sidebarScrollView<Content: View>(
        @ViewBuilder content: @escaping (CGFloat) -> Content
    ) -> some View {
        GeometryReader { geometry in
            ScrollView {
                content(geometry.size.height)
            }
        }
    }
}

private enum AccountManagerStatusFilter: String, CaseIterable, Identifiable {
    case all
    case healthy
    case needsAttention
    case unchecked

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部状态"
        case .healthy: return "正常"
        case .needsAttention: return "需处理"
        case .unchecked: return "未检查"
        }
    }

    func matches(_ status: AccountHealthStatus) -> Bool {
        switch self {
        case .all:
            return true
        case .healthy:
            return status == .healthy
        case .needsAttention:
            return [.authorizationRequired, .expired, .permissionMismatch, .invalid, .failed].contains(status)
        case .unchecked:
            return status == .unknown || status == .checking
        }
    }
}

struct CloakPickerAccountSelectionView: View {
    @Environment(\.dismiss) private var dismiss
    let suggestedAccountName: String?
    let onSelect: (CloakPickerAccount) -> Void
    let onUseSystemDefaultBrowser: () -> Void

    @State private var accounts: [CloakPickerAccount] = []
    @State private var selectedAccountName: String?
    @State private var searchText = ""
    @State private var errorMessage: String?
    @State private var statusMessage = "在 Cloak Picker 新建账号后，返回这里刷新列表。"

    private var filteredAccounts: [CloakPickerAccount] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return accounts
        }
        return accounts.filter {
            $0.name.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Label("选择 Cloak Picker 账号", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.title2.weight(.semibold))
                Text("Microsoft 授权页会使用所选账号的独立资料目录、指纹、代理和区域设置打开。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)

            Divider()

            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    TextField("搜索 Cloak 账号", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        reloadAccounts()
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .help("重新读取 Cloak Picker 账号列表")
                }

                if accounts.isEmpty {
                    ContentUnavailableView(
                        "尚无可用 Cloak 账号",
                        systemImage: "person.crop.circle.badge.plus",
                        description: Text("先打开 Cloak Picker 创建账号，再返回刷新；不需要隔离账号时，也可以直接用系统默认浏览器完成本次授权。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredAccounts.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(filteredAccounts, selection: $selectedAccountName) { account in
                        HStack(spacing: 9) {
                            Image(systemName: "person.crop.circle")
                                .foregroundStyle(Color.accentColor)
                            Text(account.name)
                                .privacySensitive()
                            Spacer(minLength: 0)
                            if suggestedAccountName.map({
                                account.name.caseInsensitiveCompare($0) == .orderedSame
                            }) == true {
                                Text("同名账号")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tag(account.name)
                        .contentShape(Rectangle())
                    }
                    .listStyle(.inset)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                    )
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(statusMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    dismiss()
                    onUseSystemDefaultBrowser()
                } label: {
                    Label("改用系统默认浏览器完成本次授权", systemImage: "safari")
                }
                .buttonStyle(.link)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("不使用 Cloak 隔离账号，直接在系统默认浏览器打开 Microsoft 登录页")
            }
            .padding(20)

            Divider()

            HStack(spacing: 10) {
                Button {
                    if CloakPickerIntegration.openPicker() {
                        errorMessage = nil
                        statusMessage = "Cloak Picker 已打开；创建账号后回到这里，列表会自动刷新。"
                    } else {
                        errorMessage = "未找到 /Applications/Cloak Picker.app"
                    }
                } label: {
                    Label("打开 Cloak Picker 新建账号", systemImage: "plus.app")
                }

                Spacer(minLength: 0)

                Text("\(accounts.count) 个可用账号")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button("取消", role: .cancel) {
                    dismiss()
                }

                Button("使用所选账号") {
                    guard let selectedAccountName,
                          let account = accounts.first(where: { $0.name == selectedAccountName }) else {
                        return
                    }
                    onSelect(account)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    selectedAccountName == nil
                        || !accounts.contains(where: { $0.name == selectedAccountName })
                )
            }
            .padding(16)
        }
        .frame(width: 660, height: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            reloadAccounts()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reloadAccounts()
        }
    }

    private func reloadAccounts() {
        do {
            let refreshedAccounts = try CloakPickerIntegration.listAccounts()
            accounts = refreshedAccounts
            errorMessage = nil
            statusMessage = refreshedAccounts.isEmpty
                ? "尚无可用账号；请先在 Cloak Picker 创建。"
                : "账号列表已刷新。"

            if let selectedAccountName,
               refreshedAccounts.contains(where: { $0.name == selectedAccountName }) {
                return
            }
            if let suggestedAccountName,
               let suggestedAccount = refreshedAccounts.first(where: {
                   $0.name.caseInsensitiveCompare(suggestedAccountName) == .orderedSame
               }) {
                selectedAccountName = suggestedAccount.name
            } else {
                selectedAccountName = nil
            }
        } catch {
            accounts = []
            selectedAccountName = nil
            errorMessage = error.localizedDescription
        }
    }
}

struct AccountManagerView: View {
    @EnvironmentObject private var model: MailViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var statusFilter: AccountManagerStatusFilter = .all
    @State private var showImport = false
    @State private var showDeleteConfirmation = false
    @State private var showCloakAccountPicker = false

    private var filteredAccounts: [MailAccountProfile] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return model.accounts.filter { account in
            let matchesSearch = query.isEmpty
                || account.displayName.lowercased().contains(query)
                || account.emailAddress.lowercased().contains(query)
            return matchesSearch && statusFilter.matches(account.healthStatus)
        }
    }

    private var selectedCount: Int {
        model.managedAccountSelection.intersection(Set(model.accounts.map(\.id))).count
    }

    private var credentialStorageSelection: Binding<CredentialStorageMode> {
        Binding(
            get: { model.credentialStorageMode },
            set: { model.setCredentialStorageMode($0) }
        )
    }

    private var reauthorizationAccountID: String? {
        guard selectedCount == 1,
              let id = model.managedAccountSelection.first,
              let account = model.accounts.first(where: { $0.id == id }),
              account.requiresMicrosoftInteractiveSignIn else {
            return nil
        }
        return id
    }

    private var suggestedCloakAccountName: String? {
        reauthorizationAccountID.flatMap(model.cloakAccountSuggestion(forManagedAccountID:))
    }

    private func reauthorize(
        using browser: MicrosoftSignInBrowser = MicrosoftAuthorizationOpenPolicy.primaryBrowser
    ) {
        let selectedBrowser = browser
        if selectedBrowser == .cloakPicker {
            showCloakAccountPicker = true
            return
        }
        guard let id = reauthorizationAccountID,
              model.reauthorizeManagedAccount(id: id, browser: selectedBrowser) else {
            return
        }
        dismiss()
    }

    private func reauthorize(using account: CloakPickerAccount) {
        guard let id = reauthorizationAccountID,
              model.reauthorizeManagedAccount(
                id: id,
                browser: .cloakPicker,
                cloakAccountName: account.name
              ) else {
            return
        }
        showCloakAccountPicker = false
        DispatchQueue.main.async {
            dismiss()
        }
    }

    private func reauthorizeUsingSystemDefaultBrowser() {
        guard let id = reauthorizationAccountID,
              model.reauthorizeManagedAccount(id: id, browser: .systemDefault) else {
            return
        }
        showCloakAccountPicker = false
        DispatchQueue.main.async {
            dismiss()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("账号管理")
                            .font(.title2.weight(.semibold))
                        Text("\(model.accounts.count) 个本机账号 · 选中 \(selectedCount) 个")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        showImport = true
                    } label: {
                        Label("导入 TXT", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    Button("完成") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }

                HStack(spacing: 10) {
                    TextField("搜索账号名称或邮箱", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 360)
                    Picker("状态", selection: $statusFilter) {
                        ForEach(AccountManagerStatusFilter.allCases) { filter in
                            Text(filter.label).tag(filter)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                    Button("选择可见") {
                        model.managedAccountSelection.formUnion(filteredAccounts.map(\.id))
                    }
                    .disabled(filteredAccounts.isEmpty || model.isAccountBatchRunning)
                    Button("取消选择") {
                        model.managedAccountSelection.removeAll()
                    }
                    .disabled(model.managedAccountSelection.isEmpty || model.isAccountBatchRunning)
                    Spacer()
                    if model.isCredentialStorageMigrating {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text("凭据存储")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("凭据存储", selection: credentialStorageSelection) {
                        ForEach(CredentialStorageMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                    .disabled(
                        model.isBusy
                            || model.isAccountBatchRunning
                            || model.isMicrosoftSignInActive
                            || model.isCredentialStorageMigrating
                    )
                    .help("默认使用权限为 0600 的本地文件；只有主动选择钥匙串时才使用 macOS 钥匙串。切换会一次迁移全部账号。")
                }
            }
            .padding(20)
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            Table(filteredAccounts, selection: $model.managedAccountSelection) {
                TableColumn("账号") { account in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.displayName)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        if account.emailAddress != account.displayName, !account.emailAddress.isEmpty {
                            Text(account.emailAddress)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .width(min: 190, ideal: 250)

                TableColumn("状态") { account in
                    AccountHealthBadge(status: account.healthStatus)
                }
                .width(min: 95, ideal: 110, max: 130)

                TableColumn("读取") { account in
                    Text(account.readPreference == .automatic
                         ? "自动 · \(account.readMode.label)"
                         : account.readPreference.label)
                        .foregroundStyle(.secondary)
                }
                .width(min: 90, ideal: 110, max: 130)

                TableColumn("邮件") { account in
                    Text(account.lastMessageCount.map(String.init) ?? "—")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .width(min: 55, ideal: 65, max: 75)

                TableColumn("上次检查") { account in
                    Text(account.lastCheckedAt?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .width(min: 125, ideal: 145)

                TableColumn("结果") { account in
                    Text(account.lastErrorSummary.isEmpty ? "—" : account.lastErrorSummary)
                        .foregroundStyle(account.lastErrorSummary.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                        .lineLimit(2)
                        .help(account.lastErrorSummary)
                }
                .width(min: 170, ideal: 260)
            }
            .overlay {
                if filteredAccounts.isEmpty {
                    ContentUnavailableView(
                        "没有匹配的账号",
                        systemImage: "person.crop.circle.badge.questionmark",
                        description: Text("调整搜索词或状态筛选。")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)

            Divider()

            VStack(spacing: 10) {
                if model.isAccountBatchRunning {
                    HStack(spacing: 12) {
                        ProgressView(
                            value: Double(model.accountBatchCompleted),
                            total: Double(max(1, model.accountBatchTotal))
                        )
                        .frame(maxWidth: 280)
                        Text("\(model.accountBatchPurpose?.label ?? "批量任务")：\(model.accountBatchCompleted) / \(model.accountBatchTotal)")
                            .font(.callout)
                            .monospacedDigit()
                        Spacer()
                        Button("取消") { model.cancelAccountBatch() }
                    }
                }
                if reauthorizationAccountID != nil && model.isBusy && !model.isAccountBatchRunning {
                    Label("当前读取完成后即可重新授权", systemImage: "hourglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 10) {
                    Button {
                        if let id = model.managedAccountSelection.first {
                            model.selectAccount(id: id)
                            dismiss()
                        }
                    } label: {
                        Label("打开所选账号", systemImage: "envelope.open")
                    }
                    .disabled(selectedCount != 1 || model.isAccountBatchRunning)

                    HStack(spacing: 4) {
                        Button {
                            reauthorize()
                        } label: {
                            Label(model.isBusy ? "读取中…" : "重新授权", systemImage: model.isBusy ? "hourglass" : "key.fill")
                        }
                        .acceptsFirstMouse()
                        .help("先选择 Cloak Picker 隔离账号，再重新登录 Microsoft")
                        Menu {
                            ForEach(MicrosoftAuthorizationOpenPolicy.fallbackBrowsers) { browser in
                                Button {
                                    reauthorize(using: browser)
                                } label: {
                                    Label("改用\(browser.label)", systemImage: browser.systemImage)
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .acceptsFirstMouse()
                        .accessibilityLabel("备用授权打开方式")
                        .help("主按钮固定打开 Cloak Picker 账号选择器；这里可改用系统默认浏览器")
                        .background(
                            Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1)
                        )
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(reauthorizationAccountID == nil || model.isBusy || model.isAccountBatchRunning)

                    Button {
                        model.validateManagedAccounts(ids: model.managedAccountSelection)
                    } label: {
                        Label("批量验证", systemImage: "checkmark.shield")
                    }
                    .disabled(selectedCount == 0 || model.isAccountBatchRunning)

                    Button {
                        model.fetchManagedAccounts(ids: model.managedAccountSelection)
                    } label: {
                        Label("批量取件", systemImage: "tray.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedCount == 0 || model.isAccountBatchRunning)

                    Spacer()

                    Button {
                        model.exportManagedAccounts(ids: model.managedAccountSelection)
                    } label: {
                        Label("导出凭据…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(selectedCount == 0 || model.isAccountBatchRunning)

                    Button(role: .destructive) {
                        showDeleteConfirmation = true
                    } label: {
                        Label("删除本机记录", systemImage: "trash")
                    }
                    .disabled(selectedCount == 0 || model.isAccountBatchRunning)
                }
                Text("验证与取件只读取邮件；删除仅移除本机记录，不会修改服务器邮件或 Microsoft 账号。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(
            minWidth: 980,
            idealWidth: 1_160,
            maxWidth: 1_400,
            minHeight: 650,
            idealHeight: 760,
            maxHeight: 900
        )
        .onAppear {
            if model.managedAccountSelection.isEmpty, !model.selectedAccountID.isEmpty {
                model.managedAccountSelection = [model.selectedAccountID]
            }
        }
        .sheet(isPresented: $showImport) {
            AccountImportView()
                .environmentObject(model)
        }
        .sheet(isPresented: $showCloakAccountPicker) {
            CloakPickerAccountSelectionView(
                suggestedAccountName: suggestedCloakAccountName,
                onSelect: reauthorize(using:),
                onUseSystemDefaultBrowser: reauthorizeUsingSystemDefaultBrowser
            )
        }
        .alert("删除本机账号记录？", isPresented: $showDeleteConfirmation) {
            Button("取消", role: .cancel) {}
            Button("删除 \(selectedCount) 个", role: .destructive) {
                do {
                    try model.deleteManagedAccounts(ids: model.managedAccountSelection)
                } catch {
                    model.errorMessage = error.localizedDescription
                }
            }
        } message: {
            Text("会删除所选账号在本机的配置与当前凭据存储记录；不会删除服务器邮件，也不会注销 Microsoft 账号。")
        }
    }
}

struct AccountImportView: View {
    @EnvironmentObject private var model: MailViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var preview = AccountImportPreview(rows: [])
    @State private var sourceDescription = "尚未读取文件或剪贴板"
    @State private var updateExisting = false
    @State private var showFileImporter = false
    @State private var importError: String?

    private var importableCount: Int {
        preview.newCount + (updateExisting ? preview.existingCount : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("批量导入账号")
                            .font(.title2.weight(.semibold))
                        Text("格式：邮箱----密码----client_id----refresh_token（兼容邮箱后八横线）")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("取消") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }

                HStack(spacing: 10) {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("选择 TXT 文件", systemImage: "doc.text")
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        readClipboard()
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                    }
                    Text(sourceDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }

                Text("密码和 Token 不会显示在预览中；确认后存入\(model.credentialStorageMode.label)。文件上限 2 MB、最多 2,000 条记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)

            HStack(spacing: 8) {
                ImportSummaryBadge(title: "记录", value: preview.recordCount, color: .secondary)
                ImportSummaryBadge(title: "新增", value: preview.newCount, color: .green)
                ImportSummaryBadge(title: "已有", value: preview.existingCount, color: .blue)
                ImportSummaryBadge(title: "重复", value: preview.duplicateCount, color: .orange)
                ImportSummaryBadge(title: "无效", value: preview.invalidCount, color: .red)
                Spacer()
                Toggle("更新已有账号", isOn: $updateExisting)
                    .help("按邮箱匹配并替换已有账号的 Client ID、Refresh Token 与兼容导出密码")
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            Divider()

            Table(preview.rows) {
                TableColumn("行") { row in
                    Text(String(row.lineNumber))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .width(min: 45, ideal: 55, max: 65)
                TableColumn("邮箱") { row in
                    Text(row.emailAddress.isEmpty ? "—" : row.emailAddress)
                        .lineLimit(1)
                }
                .width(min: 240, ideal: 320)
                TableColumn("状态") { row in
                    AccountImportDispositionBadge(disposition: row.disposition)
                }
                .width(min: 105, ideal: 120, max: 135)
                TableColumn("说明") { row in
                    Text(row.reason)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .width(min: 220, ideal: 320)
            }
            .overlay {
                if preview.rows.isEmpty {
                    ContentUnavailableView(
                        "等待导入内容",
                        systemImage: "square.and.arrow.down",
                        description: Text("选择 TXT 文件，或从剪贴板粘贴四段格式账号。")
                    )
                }
            }

            Divider()

            HStack {
                if let importError {
                    Label(importError, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                } else {
                    Text("将导入 \(importableCount) 个账号")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("确认导入 \(importableCount) 个") {
                    commitImport()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(importableCount == 0)
            }
            .padding(16)
        }
        .frame(minWidth: 820, minHeight: 600)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.plainText],
            allowsMultipleSelection: false
        ) { result in
            do {
                guard let url = try result.get().first else { return }
                try readFile(url)
            } catch {
                importError = "无法读取文件：\(error.localizedDescription)"
            }
        }
    }

    private func readClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            importError = "剪贴板中没有文本"
            return
        }
        analyze(text: text, source: "已读取剪贴板")
    }

    private func readFile(_ url: URL) throws {
        let isSecurityScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isSecurityScoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else {
            throw MailReaderError.config("请选择普通 TXT 文件")
        }
        guard let fileSize = values.fileSize,
              fileSize <= AccountImportParser.maximumInputBytes else {
            throw MailReaderError.config("TXT 文件超过 2 MB 限制")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= AccountImportParser.maximumInputBytes else {
            throw MailReaderError.config("TXT 文件超过 2 MB 限制")
        }
        guard let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16) else {
            throw MailReaderError.config("TXT 文件不是 UTF-8 或 UTF-16 文本")
        }
        analyze(text: text, source: "已读取 \(url.lastPathComponent)")
    }

    private func analyze(text: String, source: String) {
        preview = model.importPreview(text: text)
        sourceDescription = source
        importError = nil
    }

    private func commitImport() {
        do {
            let result = try model.commitAccountImport(preview: preview, updateExisting: updateExisting)
            guard result.addedCount > 0 || result.updatedCount > 0 else {
                importError = "没有可导入或更新的账号"
                return
            }
            dismiss()
        } catch {
            importError = "导入失败：\(error.localizedDescription)"
        }
    }
}

struct AccountHealthBadge: View {
    let status: AccountHealthStatus

    private var color: Color {
        switch status {
        case .healthy: return .green
        case .checking: return .blue
        case .unknown: return .secondary
        case .permissionMismatch: return .orange
        case .authorizationRequired, .expired, .invalid, .failed: return .red
        }
    }

    var body: some View {
        Label(status.label, systemImage: status == .checking ? "arrow.triangle.2.circlepath" : "circle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
    }
}

struct AccountImportDispositionBadge: View {
    let disposition: AccountImportDisposition

    private var color: Color {
        switch disposition {
        case .new: return .green
        case .existing: return .blue
        case .duplicate: return .orange
        case .invalid: return .red
        }
    }

    var body: some View {
        Text(disposition.label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.1), in: Capsule())
    }
}

struct ImportSummaryBadge: View {
    let title: String
    let value: Int
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            Text(String(value))
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(0.09), in: Capsule())
    }
}

struct SidebarSection<Content: View>: View {
    let title: String
    let systemImage: String
    let content: Content

    init(title: String, systemImage: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title)
                    .font(.callout.weight(.semibold))
            }
            content
        }
        .padding(14)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.88), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.25), lineWidth: 1)
        )
    }
}

struct SmartCredentialPasteAction: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                model.smartPasteCredentialAndLoadFromClipboard()
            } label: {
                HStack(spacing: 8) {
                    if model.isSmartCredentialPasteActive {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "doc.on.clipboard.fill")
                    }
                    Text(model.isSmartCredentialPasteActive ? "正在验证并读取..." : "粘贴整串并读取")
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .disabled(model.isBusy || model.isAccountBatchRunning || model.isMicrosoftSignInActive)
            .help("从剪贴板识别一个四段格式账号，验证成功后保存并读取邮件（⌘⇧V）")

            Text("自动识别“邮箱----密码----Client ID----Refresh Token”；先核对账号身份，成功后才保存，密码和 Token 不会显示。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AutomaticCredentialFields: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("认证方式", selection: $model.imapAuthenticationMode) {
                ForEach(IMAPAuthenticationMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            TextField(
                model.imapAuthenticationMode == .oauth2 ? "邮箱地址（可选）" : "邮箱地址",
                text: $model.emailAddress
            )
            .textFieldStyle(.roundedBorder)
            if model.imapAuthenticationMode == .oauth2 {
                MicrosoftAuthorizationStatusView()
                SecretField(
                    placeholder: "Refresh Token",
                    text: $model.refreshTokenInput,
                    isRevealed: $model.showRefreshToken,
                    revealHelp: "显示 Refresh Token",
                    hideHelp: "隐藏 Refresh Token"
                )
            } else {
                IMAPPasswordCredentialField()
            }
        }
    }
}

struct GraphCredentialFields: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("认证方式")
                Spacer(minLength: 0)
                Text(IMAPAuthenticationMode.oauth2.label)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }
            TextField("邮箱地址（授权后自动核对）", text: $model.emailAddress)
                .textFieldStyle(.roundedBorder)
            MicrosoftAuthorizationStatusView()
            SecretField(
                placeholder: "Refresh Token",
                text: $model.refreshTokenInput,
                isRevealed: $model.showRefreshToken,
                revealHelp: "显示 Refresh Token",
                hideHelp: "隐藏 Refresh Token"
            )
        }
    }
}

struct IMAPCredentialFields: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("认证方式", selection: $model.imapAuthenticationMode) {
                ForEach(IMAPAuthenticationMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            TextField("邮箱地址", text: $model.emailAddress)
                .textFieldStyle(.roundedBorder)
            if model.imapAuthenticationMode == .oauth2 {
                MicrosoftAuthorizationStatusView()
                SecretField(
                    placeholder: "Refresh Token",
                    text: $model.refreshTokenInput,
                    isRevealed: $model.showRefreshToken,
                    revealHelp: "显示 Refresh Token",
                    hideHelp: "隐藏 Refresh Token"
                )
            } else {
                IMAPPasswordCredentialField()
            }
        }
    }
}

struct MicrosoftAuthorizationStatusView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: model.requiresMicrosoftSignInBeforeSaving
                  ? "exclamationmark.circle.fill"
                  : "checkmark.circle.fill")
                .foregroundStyle(model.requiresMicrosoftSignInBeforeSaving ? Color.orange : Color.green)
            Text("Microsoft 授权：\(model.microsoftAuthorizationStatusLabel)")
                .font(.caption.weight(.medium))
            Spacer(minLength: 0)
            if model.requiresMicrosoftSignInBeforeSaving {
                Text("点击下方“授权 Microsoft”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct MicrosoftSignInFloatingPanelView: View {
    let prompt: MicrosoftSignInPrompt
    let copyCode: () -> Void
    let copyEmail: () -> Void
    let reopenPage: () -> Void
    let cancel: () -> Void
    @State private var copiedItem = MicrosoftSignInClipboardItem.verificationCode

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Microsoft 登录验证码", systemImage: "key.fill")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                Spacer(minLength: 0)
                Text(copiedItem.copiedStatusText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(prompt.userCode)
                .font(.system(size: 27, weight: .bold, design: .monospaced))
                .textSelection(.enabled)
                .privacySensitive()
                .accessibilityLabel("Microsoft 登录验证码")
                .accessibilityValue(prompt.userCode)
            Text("在 Microsoft 网页的“代码”框按 ⌘V，再点“下一步”。这不是邮箱密码。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if prompt.emailAddress != nil {
                    Button("复制邮箱") {
                        copyEmail()
                        copiedItem = .emailAddress
                    }
                    .acceptsFirstMouse()
                }
                Button("复制验证码") {
                    copyCode()
                    copiedItem = .verificationCode
                }
                .acceptsFirstMouse()
                Button(action: reopenPage) {
                    Label("重新打开网页", systemImage: "safari")
                        .fixedSize()
                }
                    .acceptsFirstMouse()
                Spacer(minLength: 0)
                Button("取消", role: .cancel, action: cancel)
                    .acceptsFirstMouse()
            }
            .buttonStyle(.bordered)
        }
        .padding(16)
        .frame(width: 470, height: 196, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
        )
    }
}

struct MicrosoftSignInProgressView: View {
    @EnvironmentObject private var model: MailViewModel
    @State private var copiedItem = MicrosoftSignInClipboardItem.verificationCode

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let prompt = model.microsoftSignInPrompt {
                Label("Microsoft \(copiedItem.copiedStatusText)", systemImage: "checkmark.shield.fill")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                Text(prompt.userCode)
                    .font(.system(size: 30, weight: .bold, design: .monospaced))
                    .textSelection(.enabled)
                    .privacySensitive()
                    .accessibilityLabel("Microsoft 登录验证码")
                    .accessibilityValue(prompt.userCode)
                Text("在已打开的 Microsoft 网页“代码”框中按 ⌘V，然后点“下一步”。这不是邮箱密码。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if prompt.emailAddress != nil {
                        Button("复制邮箱") {
                            model.copyMicrosoftSignInEmail()
                            copiedItem = .emailAddress
                        }
                        .acceptsFirstMouse()
                    }
                    Button("复制验证码") {
                        model.copyMicrosoftSignInCode()
                        copiedItem = .verificationCode
                    }
                    .acceptsFirstMouse()
                    Button {
                        model.reopenMicrosoftSignInPage()
                    } label: {
                        Label("重新打开网页", systemImage: "safari")
                            .fixedSize()
                    }
                        .acceptsFirstMouse()
                    Spacer(minLength: 0)
                    Button("取消", role: .cancel) { model.cancelMicrosoftSignIn() }
                        .acceptsFirstMouse()
                }
                .buttonStyle(.bordered)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("正在申请 Microsoft 登录验证码…")
                            .font(.headline)
                        Text("只需点击一次，请稍候；验证码生成后会自动复制并打开网页。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("取消", role: .cancel) { model.cancelMicrosoftSignIn() }
                        .buttonStyle(.bordered)
                        .acceptsFirstMouse()
                }
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 18, y: 6)
        .onChange(of: model.microsoftSignInPrompt?.userCode) { _, newCode in
            if newCode != nil {
                copiedItem = .verificationCode
            }
        }
    }
}

struct IMAPPasswordCredentialField: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        if model.passwordAuthenticationBlocked {
            VStack(alignment: .leading, spacing: 4) {
                Label(
                    "Microsoft 邮箱不支持账号密码登录",
                    systemImage: "exclamationmark.shield.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                Text("点击“保存并验证”后，将通过 Microsoft 网页完成授权。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            SecretField(
                placeholder: "邮箱密码 / 应用专用密码",
                text: $model.imapPassword,
                isRevealed: $model.showIMAPPassword,
                revealHelp: "显示 IMAP 密码",
                hideHelp: "隐藏 IMAP 密码"
            )
        }
    }
}

struct SecretField: View {
    let placeholder: String
    @Binding var text: String
    @Binding var isRevealed: Bool
    let revealHelp: String
    let hideHelp: String

    var body: some View {
        HStack(spacing: 6) {
            if isRevealed {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.roundedBorder)
            } else {
                SecureField(placeholder, text: $text)
                    .textFieldStyle(.roundedBorder)
            }
            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help(isRevealed ? hideHelp : revealHelp)
        }
    }
}

private struct FirstMouseHostingView<Content: View>: NSViewRepresentable {
    final class HostingView: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }
    }

    let content: Content

    func makeNSView(context: Context) -> HostingView {
        HostingView(rootView: content)
    }

    func updateNSView(_ nsView: HostingView, context: Context) {
        nsView.rootView = content
    }
}

private extension View {
    func acceptsFirstMouse() -> some View {
        FirstMouseHostingView(content: self)
    }
}

struct MicrosoftMark: View {
    private let colors = [
        Color(red: 0.95, green: 0.31, blue: 0.13),
        Color(red: 0.50, green: 0.73, blue: 0.00),
        Color(red: 0.00, green: 0.64, blue: 0.94),
        Color(red: 1.00, green: 0.72, blue: 0.00)
    ]

    var body: some View {
        Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            GridRow {
                colors[0]
                colors[1]
            }
            GridRow {
                colors[2]
                colors[3]
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
        .accessibilityLabel("Microsoft")
    }
}

struct DashboardHeaderView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "envelope.open.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("收件箱")
                    .font(.headline)
                Text(model.selectedAccountDisplay)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                model.loadMessages()
            } label: {
                HStack(spacing: 8) {
                    if model.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .bold))
                    }
                    Text(model.isBusy ? "正在刷新" : "刷新邮件")
                        .fontWeight(.semibold)
                }
                .frame(minWidth: 104, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(model.isBusy)
            .help("立即刷新当前账号的邮件")
            .acceptsFirstMouse()
        }
        .padding(12)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.96), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.25), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.035), radius: 8, y: 2)
    }
}

struct ErrorBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .foregroundStyle(.red)
                .font(.callout)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.red.opacity(0.22), lineWidth: 1)
        )
    }
}

struct MailEmptyState: View {
    let title: String
    let message: String
    let systemImage: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 58, height: 58)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .padding(28)
    }
}

struct MessageListView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        ZStack {
            Color(nsColor: .textBackgroundColor)
            if model.messages.isEmpty {
                MailEmptyState(
                    title: "还没有邮件",
                    message: "配置账号后点击左侧“读取邮件列表”，或使用右上角“刷新”。",
                    systemImage: "tray"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(model.messages) { message in
                            MessageRow(
                                message: message,
                                isSelected: model.selectedMessageID == message.id,
                                isUnread: model.isUnread(message)
                            )
                            .onTapGesture {
                                model.selectMessage(id: message.id)
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct MessageRow: View {
    let message: MailMessage
    let isSelected: Bool
    let isUnread: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(isUnread ? Color.accentColor : Color.secondary.opacity(0.25))
                .frame(width: 7, height: 7)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 6) {
                Text(message.subject)
                    .font(isUnread ? .callout.weight(.semibold) : .callout)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(message.senderText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(message.receivedUTC8Text)
                        .monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !message.previewText.isEmpty {
                    Text(message.previewText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.12)
                        : isHovering
                            ? Color(nsColor: .controlBackgroundColor).opacity(0.70)
                            : Color.clear
                )
        )
        .overlay(alignment: .leading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: 3)
                    .padding(.vertical, 8)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isSelected ? Color.accentColor.opacity(0.28) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering in
            isHovering = hovering
        }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .animation(.easeOut(duration: 0.12), value: isSelected)
    }
}

struct MessageDetailView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        Group {
            if let message = model.selectedMessage {
                VStack(spacing: 0) {
                    detailHeader(for: message)
                    Divider()
                    detailBody(for: message)
                }
                .background(Color(nsColor: .textBackgroundColor))
            } else {
                MailEmptyState(
                    title: "选择一封邮件",
                    message: "读取或刷新邮件后，在左侧选择一封查看详情。",
                    systemImage: "envelope.open"
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func detailHeader(for message: MailMessage) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "envelope.open")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text(message.subject)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Chip(text: model.readStatusText(for: message), color: model.isUnread(message) ? .blue : .secondary)
                    Text(message.receivedUTC8Text)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Label(message.senderText, systemImage: "person.crop.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            if !message.webLink.isEmpty {
                Button {
                    model.openSelectedInOutlook()
                } label: {
                    Label("Outlook", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(18)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.94))
    }

    @ViewBuilder
    private func detailBody(for message: MailMessage) -> some View {
        if !message.bodyHTML.isEmpty {
            SafeHTMLMailView(html: message.bodyHTML)
                .id(message.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            plainTextBody(for: message)
        }
    }

    private func plainTextBody(for message: MailMessage) -> some View {
        let displayedBody = message.body.isEmpty ? MailMIME.compactText(message.bodyPreview, limit: 600) : message.body
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label("邮件内容", systemImage: "doc.text")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(displayedBody.isEmpty ? "没有正文内容。勾选“读取完整正文”后重新读取可查看详情正文。" : displayedBody)
                    .font(.body)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color(nsColor: .separatorColor).opacity(0.25), lineWidth: 1)
                    )
            }
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(22)
        }
    }
}

struct SafeHTMLMailView: NSViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = NSColor.textBackgroundColor
        webView.allowsMagnification = true
        load(html, in: webView, coordinator: context.coordinator)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.loadedHTML != html else {
            return
        }
        load(html, in: webView, coordinator: context.coordinator)
    }

    private func load(_ html: String, in webView: WKWebView, coordinator: Coordinator) {
        coordinator.loadedHTML = html
        let document = """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <style>
            :root { color-scheme: light dark; }
            html, body { margin: 0; padding: 0; background: #ffffff; color: #202124; }
            body {
              padding: 24px;
              overflow-wrap: anywhere;
              font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif;
              line-height: 1.55;
            }
            img { max-width: 100% !important; height: auto !important; }
            img:not([src]), img[src=""] { display: none !important; }
            table { max-width: 100% !important; }
            a { color: #0969da; }
            blockquote {
              margin: 16px 0;
              padding: 10px 14px;
              border-left: 3px solid #8c8c8c;
              background: rgba(127, 127, 127, 0.08);
            }
            @media (prefers-color-scheme: dark) {
              html, body { background: #1c1c1e; color: #f2f2f7; }
              a { color: #6cb6ff; }
            }
          </style>
        </head>
        <body>\(html)</body>
        </html>
        """
        webView.loadHTMLString(document, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedHTML = ""

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.navigationType == .linkActivated,
                  let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            let allowedSchemes = ["http", "https", "mailto"]
            if let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}

struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(color.opacity(0.18), lineWidth: 1)
            )
    }
}

private func showAboutPanel() {
    let credits = NSAttributedString(
        string: """
        \(thirdPartyDisclaimer)

        本工具仅在本机读取用户已授权的邮箱。
        """,
        attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
    )

    NSApplication.shared.orderFrontStandardAboutPanel(options: [
        .applicationName: appName,
        .credits: credits
    ])
}

#if !MAIL_READER_LOGIC_TESTS
@main
struct NativeMailReaderApp: App {
    @StateObject private var model = MailViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 \(appName)") {
                    showAboutPanel()
                }
            }
            CommandGroup(after: .newItem) {
                Button("刷新邮件") { model.loadMessages() }
                    .keyboardShortcut("r", modifiers: [.command])
                Button("打开配置文件") { model.openConfigFolder() }
            }
        }
    }
}
#endif
