import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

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

    /// 新账号会先拿到“默认账号”“账号 N”这类占位名，它们只是编号，不该盖住邮箱地址。
    static func isAutoGeneratedPlaceholder(_ value: String) -> Bool {
        let cleanName = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanName == "默认账号" {
            return true
        }
        guard cleanName.hasPrefix("账号 ") else {
            return false
        }
        let number = cleanName.dropFirst("账号 ".count)
        return !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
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
