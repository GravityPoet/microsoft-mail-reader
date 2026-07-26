import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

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
