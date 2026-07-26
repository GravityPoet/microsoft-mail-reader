import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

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
