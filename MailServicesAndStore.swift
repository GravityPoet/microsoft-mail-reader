import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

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
