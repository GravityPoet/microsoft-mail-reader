import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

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

struct OAuthErrorResponse: Decodable, Sendable {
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
