import Foundation

@main
struct NativeMailReaderLogicTests {
    private static var passed = 0

    static func main() async throws {
        try expect(
            AutomaticReadPolicy.initialMode(authenticationMode: .password, lastSuccessfulMode: .graph, hasIMAPEmail: true) == .imap,
            "密码认证必须直接使用 IMAP"
        )
        try expect(
            AutomaticReadPolicy.initialMode(authenticationMode: .oauth2, lastSuccessfulMode: .graph, hasIMAPEmail: true) == .graph,
            "OAuth2 应复用上次成功的 Graph"
        )
        try expect(
            AutomaticReadPolicy.initialMode(authenticationMode: .oauth2, lastSuccessfulMode: .imap, hasIMAPEmail: true) == .imap,
            "OAuth2 应复用上次成功的 IMAP"
        )
        try expect(
            AutomaticReadPolicy.initialMode(authenticationMode: .oauth2, lastSuccessfulMode: .imap, hasIMAPEmail: false) == .graph,
            "未填写邮箱时不能尝试 IMAP"
        )

        try expect(
            MicrosoftAPIErrorClassifier.disposition(
                statusCode: 400,
                code: "invalid_scope",
                message: "The requested scope is invalid"
            ) == .modeUnavailable,
            "invalid_scope 应允许自动尝试另一种读取方式"
        )
        try expect(
            MicrosoftAPIErrorClassifier.disposition(
                statusCode: 400,
                code: "invalid_grant",
                message: "AADSTS65001: The user or administrator has not consented"
            ) == .modeUnavailable,
            "缺少同意应允许协议回退"
        )
        try expect(
            MicrosoftAPIErrorClassifier.disposition(
                statusCode: 400,
                code: "invalid_grant",
                message: "AADSTS70000: The request was denied because one or more scopes requested are unauthorized or expired. The user must first sign in and grant the client application access to the requested scope."
            ) == .modeUnavailable,
            "未授权当前 scope 应允许自动尝试另一种读取方式"
        )
        try expect(
            MicrosoftAPIErrorClassifier.disposition(
                statusCode: 400,
                code: "invalid_grant",
                message: "AADSTS70000: The grant is expired"
            ) == .authentication,
            "过期授权不能被误判为协议不匹配"
        )
        try expect(
            MicrosoftAPIErrorClassifier.disposition(
                statusCode: 401,
                code: "InvalidAuthenticationToken",
                message: "Access token has expired"
            ) == .authentication,
            "401 必须要求重新认证"
        )
        try expect(
            MicrosoftAPIErrorClassifier.disposition(
                statusCode: 503,
                code: "ServiceUnavailable",
                message: "Try again later"
            ) == .api,
            "临时服务错误不能触发协议切换"
        )

        try expect(
            AutomaticReadPolicy.shouldFallback(after: .modeUnavailable("missing permission")),
            "权限不匹配应允许回退"
        )
        try expect(
            !AutomaticReadPolicy.shouldFallback(after: .authentication("expired")),
            "认证过期不应回退"
        )
        try expect(
            !AutomaticReadPolicy.shouldFallback(after: .api("network")),
            "网络错误不应回退"
        )
        try expect(
            AccountHealthStatus.expired.requiresInteractiveReauthentication,
            "授权过期账号必须提供交互式重新授权入口"
        )
        try expect(
            AccountHealthStatus.permissionMismatch.requiresInteractiveReauthentication,
            "权限不匹配账号必须允许通过重新授权补齐权限"
        )
        try expect(
            !AccountHealthStatus.failed.requiresInteractiveReauthentication,
            "普通请求失败不能被误报为需要重新授权"
        )
        try expect(
            AccountReauthorizationLaunchPolicy.decision(
                isBusy: false,
                isAccountBatchRunning: false,
                status: .expired
            ) == .start,
            "空闲时授权过期账号必须一次点击即可启动重新授权"
        )
        try expect(
            AccountReauthorizationLaunchPolicy.decision(
                isBusy: false,
                isAccountBatchRunning: false,
                status: .permissionMismatch
            ) == .start,
            "空闲时权限不匹配账号必须允许重新授权"
        )
        try expect(
            AccountReauthorizationLaunchPolicy.decision(
                isBusy: true,
                isAccountBatchRunning: false,
                status: .expired
            ) == .busy,
            "普通读取进行中不能静默吞掉重新授权点击"
        )
        try expect(
            AccountReauthorizationLaunchPolicy.decision(
                isBusy: false,
                isAccountBatchRunning: true,
                status: .expired
            ) == .busy,
            "批量任务进行中不能启动重新授权"
        )
        try expect(
            AccountReauthorizationLaunchPolicy.decision(
                isBusy: false,
                isAccountBatchRunning: false,
                status: .healthy
            ) == .notRequired,
            "正常账号不能被误导进入重新授权"
        )
        try expect(
            AccountBatchRecoveryPolicy.errorMessage(
                failureCount: 3,
                failureStatuses: [.expired, .failed, .permissionMismatch]
            ) == "3 个账号失败，其中 2 个需要重新授权；请选择一个失败账号并点击“重新授权”。",
            "批量失败提示必须给出可执行的重新授权路径"
        )
        try expect(
            AccountBatchRecoveryPolicy.errorMessage(
                failureCount: 1,
                failureStatuses: [.failed]
            ) == "部分账号失败；可在账号管理表中查看脱敏错误。",
            "非授权类失败应保留通用脱敏提示"
        )
        try expect(
            AccountBatchRecoveryPolicy.errorMessage(failureCount: 0, failureStatuses: []) == nil,
            "批量任务全部成功时不得显示错误"
        )
        try expect(MailReaderError.config("missing").pausesAutomaticRefresh, "配置错误应暂停自动更新")
        try expect(!MailReaderError.api("temporary").pausesAutomaticRefresh, "临时 API 错误应允许下次重试")

        try expect(
            !MicrosoftAuthenticationPolicy.passwordAuthenticationIsSupported(server: "outlook.office365.com"),
            "Outlook IMAP 必须禁止账号密码认证"
        )
        try expect(
            !MicrosoftAuthenticationPolicy.passwordAuthenticationIsSupported(server: " IMAP-MAIL.OUTLOOK.COM "),
            "旧 Outlook IMAP 主机也必须禁止账号密码认证"
        )
        try expect(
            MicrosoftAuthenticationPolicy.passwordAuthenticationIsSupported(server: "imap.example.com"),
            "非 Microsoft IMAP 服务器仍可使用密码认证"
        )
        try expect(
            MicrosoftAuthenticationPolicy.deviceAuthorizationScope(graphScope: "https://graph.microsoft.com/Mail.Read")
                == "https://graph.microsoft.com/Mail.Read offline_access",
            "设备授权必须申请 refresh token"
        )
        try expect(
            MicrosoftAuthenticationPolicy.deviceAuthorizationScope(
                graphScope: "https://graph.microsoft.com/Mail.Read offline_access"
            ) == "https://graph.microsoft.com/Mail.Read offline_access",
            "设备授权不能重复追加 offline_access"
        )
        try expect(
            MicrosoftAuthenticationPolicy.trustedVerificationURL("https://microsoft.com/devicelogin") != nil,
            "必须接受 Microsoft 官方设备登录地址"
        )
        try expect(
            MicrosoftAuthenticationPolicy.trustedVerificationURL("https://microsoft.com.evil.example/devicelogin") == nil,
            "必须拒绝伪造的 Microsoft 登录域名"
        )
        try expect(
            MicrosoftAuthenticationPolicy.pollingDisposition(errorCode: "authorization_pending") == .pending,
            "等待用户完成授权时必须继续轮询"
        )
        try expect(
            MicrosoftAuthenticationPolicy.pollingDisposition(errorCode: "slow_down") == .slowDown,
            "服务端要求降速时必须增加轮询间隔"
        )
        try expect(
            MicrosoftAuthenticationPolicy.pollingDisposition(errorCode: "authorization_declined") == .declined,
            "用户拒绝授权时必须停止轮询"
        )
        try expect(
            !MicrosoftAuthenticationPolicy.shouldStartWebSignIn(
                authenticationMode: .oauth2,
                server: "outlook.office365.com",
                refreshToken: String(repeating: "r", count: 40)
            ),
            "已有 Refresh Token 时保存必须直接验证"
        )
        try expect(
            MicrosoftAuthenticationPolicy.shouldStartWebSignIn(
                authenticationMode: .oauth2,
                server: "outlook.office365.com",
                refreshToken: ""
            ),
            "OAuth2 缺少 Refresh Token 时保存才启动网页登录"
        )
        try expect(
            MicrosoftAuthenticationPolicy.shouldStartWebSignIn(
                authenticationMode: .password,
                server: "outlook.office365.com",
                refreshToken: ""
            ),
            "Microsoft 密码模式必须在保存时转入网页登录"
        )
        try expect(
            !MicrosoftAuthenticationPolicy.shouldStartWebSignIn(
                authenticationMode: .password,
                server: "imap.example.com",
                refreshToken: ""
            ),
            "其他 IMAP 密码模式不能启动 Microsoft 网页登录"
        )

        let saveRecorder = WorkflowStepRecorder()
        let loadedCount = await SaveAndLoadWorkflow.run {
            saveRecorder.steps.append("validate")
        } load: {
            saveRecorder.steps.append("load")
            return 7
        }
        try expect(saveRecorder.steps == ["validate", "load"], "保存流程必须在验证成功后立即读取邮件")
        try expect(loadedCount == 7, "保存流程必须返回完整读取结果")

        let legacyJSON = Data(#"{"id":"legacy","name":"Legacy","readMode":"imap"}"#.utf8)
        let legacyAccount = try JSONDecoder().decode(MailAccountProfile.self, from: legacyJSON)
        try expect(legacyAccount.readPreference == .automatic, "旧账号应迁移为自动偏好")
        try expect(legacyAccount.readMode == .imap, "旧账号应保留上次成功的 IMAP 模式")

        let encoded = try JSONEncoder().encode(legacyAccount)
        let encodedObject = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        try expect(encodedObject?["readPreference"] as? String == "automatic", "新配置必须持久化自动偏好")
        try expect(encodedObject?["refreshToken"] == nil, "账号元数据不得写入 Refresh Token")
        try expect(encodedObject?["imapPassword"] == nil, "账号元数据不得写入 IMAP 密码")
        try expect(encodedObject?["clientSecret"] == nil, "账号元数据不得写入 Client Secret")

        let syntheticClientID = "11111111-2222-4333-8444-555555555555"
        func syntheticToken(_ index: Int) -> String {
            "synthetic-refresh-token-\(index)-" + String(repeating: "x", count: 48)
        }
        func syntheticImportLine(_ index: Int) -> String {
            "user\(index)@example.com----synthetic-password-\(index)----\(syntheticClientID)----\(syntheticToken(index))"
        }

        var importLines = ["卡密导出", ""]
        importLines.append(contentsOf: (1...8).map(syntheticImportLine))
        importLines.append(syntheticImportLine(3))
        importLines.append(syntheticImportLine(3))
        let importFixture = importLines.joined(separator: "\n")
        let existingImportAccount = MailAccountProfile(
            id: "existing-account",
            name: "已有账号",
            clientID: syntheticClientID,
            tenant: "common",
            scope: "https://graph.microsoft.com/Mail.Read",
            clientSecret: "",
            refreshToken: syntheticToken(80),
            emailAddress: "USER8@example.com",
            imapAuthenticationMode: .oauth2,
            imapPassword: "old-existing-password"
        )
        let importPreview = AccountImportParser.preview(
            text: importFixture,
            existingAccounts: [existingImportAccount]
        )
        try expect(importPreview.recordCount == 10, "导入预览必须统计 10 条记录")
        try expect(importPreview.uniqueValidCount == 8, "导入预览必须识别 8 个唯一有效账号")
        try expect(importPreview.newCount == 7, "导入预览必须识别 7 个新增账号")
        try expect(importPreview.existingCount == 1, "导入预览必须识别 1 个已有账号")
        try expect(importPreview.duplicateCount == 2, "导入预览必须识别 2 条文件内重复")
        try expect(importPreview.invalidCount == 0, "有效样本不能产生无效行")
        let previewDescription = String(reflecting: importPreview.rows)
        try expect(!previewDescription.contains("synthetic-password"), "导入预览的调试文本不得暴露密码")
        try expect(!previewDescription.contains("synthetic-refresh-token"), "导入预览的调试文本不得暴露 Refresh Token")

        let invalidPreview = AccountImportParser.preview(
            text: "卡密导出\nnot-an-account\nuser@example.com----pw----not-a-guid----short",
            existingAccounts: []
        )
        try expect(invalidPreview.recordCount == 2, "非空非标题行都必须进入预览统计")
        try expect(invalidPreview.invalidCount == 2, "格式或字段错误必须标记为无效")

        var generatedID = 0
        let defaultMerge = AccountImportPlanner.merge(
            preview: importPreview,
            into: [existingImportAccount],
            updateExisting: false,
            idFactory: {
                generatedID += 1
                return "imported-\(generatedID)"
            }
        )
        try expect(defaultMerge.accounts.count == 8, "默认导入应保留已有账号并添加 7 个新账号")
        try expect(defaultMerge.addedCount == 7, "默认导入新增数必须准确")
        try expect(defaultMerge.updatedCount == 0, "默认导入不得覆盖已有账号")
        try expect(defaultMerge.skippedExistingCount == 1, "默认导入必须报告跳过的已有账号")
        try expect(defaultMerge.skippedDuplicateCount == 2, "文件内重复不得重复创建账号")

        let updateMerge = AccountImportPlanner.merge(
            preview: importPreview,
            into: [existingImportAccount],
            updateExisting: true,
            idFactory: { UUID().uuidString }
        )
        let updatedExisting = updateMerge.accounts.first(where: { $0.id == existingImportAccount.id })
        try expect(updateMerge.updatedCount == 1, "启用更新时必须更新已有账号")
        try expect(updatedExisting?.refreshToken == syntheticToken(8), "更新已有账号必须替换 Refresh Token")
        try expect(updatedExisting?.imapPassword == "synthetic-password-8", "更新已有账号必须替换兼容导出密码")

        let exportedText = AccountCredentialExporter.text(accounts: Array(defaultMerge.accounts.prefix(2)))
        try expect(exportedText.hasPrefix("卡密导出\n\n"), "兼容导出必须保留卡密标题和空行")
        try expect(exportedText.components(separatedBy: CharacterSet.newlines).filter { $0.contains("----") }.count == 2, "兼容导出必须一账号一行")

        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mail-reader-credential-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        let syntheticExportURL = temporaryRoot.appendingPathComponent("synthetic-export.txt")
        let syntheticExportCount = try AccountCredentialExporter.write(
            accounts: Array(defaultMerge.accounts.prefix(2)),
            to: syntheticExportURL
        )
        let syntheticExportAttributes = try FileManager.default.attributesOfItem(atPath: syntheticExportURL.path)
        try expect(syntheticExportCount == 2, "安全导出必须返回实际导出的账号数")
        try expect(
            syntheticExportAttributes[.posixPermissions] as? Int == 0o600,
            "凭据导出文件权限必须是 0600"
        )
        let replacementExportCount = try AccountCredentialExporter.write(
            accounts: Array(defaultMerge.accounts.prefix(1)),
            to: syntheticExportURL
        )
        let replacementExportText = try String(contentsOf: syntheticExportURL, encoding: .utf8)
        let replacementExportAttributes = try FileManager.default.attributesOfItem(atPath: syntheticExportURL.path)
        try expect(replacementExportCount == 1, "覆盖导出必须返回新的账号数")
        try expect(
            replacementExportText.components(separatedBy: CharacterSet.newlines).filter { $0.contains("----") }.count == 1,
            "覆盖导出必须原子替换旧内容"
        )
        try expect(
            replacementExportAttributes[.posixPermissions] as? Int == 0o600,
            "覆盖导出后权限必须继续保持 0600"
        )
        let testVault = TestCredentialVault()
        let migrationStore = try ConfigStore(appSupportDirectory: temporaryRoot, credentialVault: testVault)
        let legacySecret = "legacy-refresh-token-" + String(repeating: "z", count: 48)
        let legacyPassword = "legacy-password-value"
        let legacyPayloadObject: [String: Any] = [
            "selectedAccountID": "legacy-import",
            "accounts": [[
                "id": "legacy-import",
                "name": "Legacy Import",
                "readPreference": "automatic",
                "readMode": "graph",
                "clientID": syntheticClientID,
                "tenant": "common",
                "scope": "https://graph.microsoft.com/Mail.Read",
                "clientSecret": "",
                "refreshToken": legacySecret,
                "emailAddress": "legacy@example.com",
                "imapAuthenticationMode": "oauth2",
                "imapPassword": legacyPassword,
                "imapServer": "outlook.office365.com",
                "imapPort": 993
            ]]
        ]
        let legacyPayloadData = try JSONSerialization.data(withJSONObject: legacyPayloadObject, options: [.prettyPrinted])
        try legacyPayloadData.write(to: migrationStore.accountsFile, options: .atomic)
        let migratedState = try migrationStore.loadAccountState()
        try expect(migratedState.accounts.first?.refreshToken == legacySecret, "旧明文配置迁移后必须恢复 Refresh Token")
        try expect(migratedState.accounts.first?.imapPassword == legacyPassword, "旧明文配置迁移后必须恢复密码")
        let migratedMetadata = try String(contentsOf: migrationStore.accountsFile, encoding: .utf8)
        try expect(!migratedMetadata.contains(legacySecret), "迁移后的账号元数据必须清除 Refresh Token")
        try expect(!migratedMetadata.contains(legacyPassword), "迁移后的账号元数据必须清除密码")
        let persistedCredential = try testVault.loadCredentials(accountID: "legacy-import")
        try expect(persistedCredential?.refreshToken == legacySecret, "迁移必须把 Refresh Token 写入凭据仓库")
        let migratedAccountDescription = String(reflecting: migratedState.accounts[0])
        let credentialDescription = String(reflecting: persistedCredential)
        try expect(!migratedAccountDescription.contains(legacySecret), "账号调试文本不得暴露 Refresh Token")
        try expect(!credentialDescription.contains(legacySecret), "凭据仓库载荷的调试文本不得暴露 Refresh Token")

        let failedSaveAccount = MailAccountProfile(
            id: "save-must-fail",
            name: "Rollback",
            clientID: syntheticClientID,
            tenant: "common",
            scope: "https://graph.microsoft.com/Mail.Read",
            clientSecret: "",
            refreshToken: syntheticToken(99),
            emailAddress: "rollback@example.com",
            imapAuthenticationMode: .oauth2,
            imapPassword: "rollback-password"
        )
        let stagedSaveAccount = MailAccountProfile(
            id: "save-before-failure",
            name: "Staged Rollback",
            clientID: syntheticClientID,
            tenant: "common",
            scope: "https://graph.microsoft.com/Mail.Read",
            clientSecret: "",
            refreshToken: syntheticToken(98),
            emailAddress: "staged-rollback@example.com",
            imapAuthenticationMode: .oauth2,
            imapPassword: "staged-rollback-password"
        )
        testVault.failOnSaveAccountID = failedSaveAccount.id
        var saveFailed = false
        do {
            try migrationStore.saveAccountState(MailAccountStorePayload(
                selectedAccountID: failedSaveAccount.id,
                accounts: migratedState.accounts + [stagedSaveAccount, failedSaveAccount]
            ))
        } catch {
            saveFailed = true
        }
        try expect(saveFailed, "凭据写入失败必须使整次账号状态保存失败")
        testVault.failOnSaveAccountID = nil
        let rolledBackState = try migrationStore.loadAccountState()
        try expect(rolledBackState.accounts.count == 1, "凭据写入失败后必须回滚账号元数据")
        try expect(rolledBackState.accounts.first?.refreshToken == legacySecret, "回滚后必须保留原账号凭据")
        let stagedCredentialAfterRollback = try testVault.loadCredentials(accountID: stagedSaveAccount.id)
        try expect(
            stagedCredentialAfterRollback == nil,
            "回滚必须删除本次事务中新写入但原先不存在的 Keychain 凭据"
        )

        let batchAccounts = Array(defaultMerge.accounts.prefix(4))
        let failedBatchAccount = batchAccounts[1]
        let batchResults = await AccountBatchRunner.run(
            accounts: batchAccounts,
            maximumConcurrent: 2
        ) { account in
            if account.id == failedBatchAccount.id {
                throw SyntheticBatchError(message: "request failed: \(account.refreshToken)")
            }
            return account.emailAddress
        }
        try expect(batchResults.map(\.accountID) == batchAccounts.map(\.id), "批任务结果必须保持账号输入顺序")
        try expect(batchResults.filter(\.succeeded).count == 3, "单账号失败不能中断其他批任务")
        let isolatedFailure = batchResults.first(where: { !$0.succeeded })
        try expect(isolatedFailure?.accountID == failedBatchAccount.id, "批任务必须把失败归属到正确账号")
        try expect(!(isolatedFailure?.errorSummary ?? "").contains(failedBatchAccount.refreshToken), "批任务错误不得暴露 Refresh Token")

        let successfulBatchAccount = batchAccounts[0]
        let rotatedToken = "rotated-refresh-token-" + String(repeating: "n", count: 48)
        let batchCheckedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let reducedBatchState = AccountBatchStateReducer.apply(
            accounts: batchAccounts,
            results: [
                AccountBatchExecutionResult(
                    accountID: successfulBatchAccount.id,
                    value: AccountFetchOutcome(
                        messages: [],
                        readMode: .imap,
                        refreshToken: rotatedToken,
                        timingDetail: "synthetic"
                    ),
                    errorSummary: nil,
                    failureStatus: nil
                ),
                AccountBatchExecutionResult(
                    accountID: failedBatchAccount.id,
                    value: nil,
                    errorSummary: "synthetic failure",
                    failureStatus: .expired
                )
            ],
            purpose: .fetch,
            checkedAt: batchCheckedAt
        )
        let reducedSuccess = reducedBatchState.accounts.first(where: { $0.id == successfulBatchAccount.id })
        let reducedFailure = reducedBatchState.accounts.first(where: { $0.id == failedBatchAccount.id })
        try expect(reducedSuccess?.refreshToken == rotatedToken, "轮换后的 Refresh Token 必须只保存到对应成功账号")
        try expect(reducedSuccess?.healthStatus == .healthy, "成功账号必须更新为正常状态")
        try expect(reducedFailure?.refreshToken == failedBatchAccount.refreshToken, "失败账号必须保留原 Refresh Token")
        try expect(reducedFailure?.healthStatus == .expired, "失败账号必须保留分类后的失败状态")
        try expect(reducedBatchState.successCount == 1 && reducedBatchState.failureCount == 1, "批量状态归并必须准确统计成功与失败")

        try expect(
            HTTPRetryPolicy.delay(statusCode: 429, retryAfter: "7", attempt: 0) == 7,
            "429 必须遵守 Retry-After 秒数"
        )
        try expect(
            HTTPRetryPolicy.delay(statusCode: 429, retryAfter: nil, attempt: HTTPRetryPolicy.maximumRetryCount) == nil,
            "达到重试上限后必须熔断"
        )

        if let fixturePath = ProcessInfo.processInfo.environment["MAIL_READER_IMPORT_FIXTURE"],
           let existingAccountsPath = ProcessInfo.processInfo.environment["MAIL_READER_EXISTING_ACCOUNTS_FILE"] {
            let fixtureData = try Data(contentsOf: URL(fileURLWithPath: fixturePath))
            guard fixtureData.count <= AccountImportParser.maximumInputBytes,
                  let fixtureText = String(data: fixtureData, encoding: .utf8) else {
                throw TestFailure(message: "真实导入验收样本不是受支持的 UTF-8 文本")
            }
            let existingData = try Data(contentsOf: URL(fileURLWithPath: existingAccountsPath))
            let existingState = try JSONDecoder().decode(MailAccountStorePayload.self, from: existingData)
            let realPreview = AccountImportParser.preview(
                text: fixtureText,
                existingAccounts: existingState.accounts
            )
            try expect(realPreview.recordCount == 10, "真实样本必须识别 10 条记录")
            try expect(realPreview.uniqueValidCount == 8, "真实样本必须识别 8 个唯一账号")
            try expect(realPreview.duplicateCount == 2, "真实样本必须识别 2 条文件内重复")
            try expect(realPreview.invalidCount == 0, "真实样本不能产生无效记录")
            try expect(
                realPreview.newCount + realPreview.existingCount == 8,
                "真实样本的新增与已有分类必须覆盖全部唯一账号"
            )
            if let expectedNewRaw = ProcessInfo.processInfo.environment["MAIL_READER_EXPECTED_NEW_COUNT"],
               let expectedExistingRaw = ProcessInfo.processInfo.environment["MAIL_READER_EXPECTED_EXISTING_COUNT"],
               let expectedNew = Int(expectedNewRaw),
               let expectedExisting = Int(expectedExistingRaw) {
                try expect(realPreview.newCount == expectedNew, "真实样本新增账号数必须符合显式验收快照")
                try expect(realPreview.existingCount == expectedExisting, "真实样本已有账号数必须符合显式验收快照")
            }
        }

        try expect(AccountNamePolicy.normalized("  工作邮箱  ") == "工作邮箱", "账号名称应去除首尾空格")
        try expect(AccountNamePolicy.normalized("   ") == nil, "账号名称不能为空")
        try expect(AccountNamePolicy.normalized("工作\n邮箱") == nil, "账号名称不能包含换行")
        try expect(
            AccountNamePolicy.normalized(String(repeating: "a", count: AccountNamePolicy.maximumLength + 1)) == nil,
            "账号名称必须限制长度"
        )

        let loadedMessageIDs: Set<String> = ["first", "second"]
        try expect(
            MessageSelectionPolicy.selectionAfterReload(previousID: nil, loadedIDs: loadedMessageIDs) == nil,
            "首次读取邮件时不能自动选中第一封"
        )
        try expect(
            MessageSelectionPolicy.selectionAfterReload(previousID: "second", loadedIDs: loadedMessageIDs) == "second",
            "刷新后应保留仍然存在的用户选择"
        )
        try expect(
            MessageSelectionPolicy.selectionAfterReload(previousID: "missing", loadedIDs: loadedMessageIDs) == nil,
            "已消失的邮件不能继续保持选中"
        )

        print("NativeMailReaderLogicTests: \(passed) passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else {
            throw TestFailure(message: message)
        }
        passed += 1
    }
}

private final class WorkflowStepRecorder {
    var steps: [String] = []
}

private final class TestCredentialVault: AccountCredentialVault {
    private var values: [String: AccountCredentialPayload] = [:]
    var failOnSaveAccountID: String?

    func loadCredentials(accountID: String) throws -> AccountCredentialPayload? {
        values[accountID]
    }

    func saveCredentials(_ credentials: AccountCredentialPayload, accountID: String) throws {
        if accountID == failOnSaveAccountID {
            throw SyntheticBatchError(message: "synthetic vault failure")
        }
        values[accountID] = credentials
    }

    func deleteCredentials(accountID: String) throws {
        values.removeValue(forKey: accountID)
    }
}

private struct SyntheticBatchError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

private struct TestFailure: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}
