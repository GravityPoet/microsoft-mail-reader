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
            MicrosoftAPIErrorClassifier.disposition(
                statusCode: 403,
                code: "UnknownError",
                message: ""
            ) == .modeUnavailable,
            "Graph 403 即使没有可识别错误码，也必须允许自动尝试 IMAP"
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
            AccountHealthStatus.authorizationRequired.requiresInteractiveReauthentication,
            "缺少 Refresh Token 的账号必须显示为需要授权"
        )
        try expect(
            !AccountHealthStatus.failed.requiresInteractiveReauthentication,
            "普通请求失败不能被误报为需要重新授权"
        )
        try expect(
            MicrosoftAuthenticationPolicy.effectiveAuthenticationMode(
                readPreference: .graph,
                configuredMode: .password
            ) == .oauth2,
            "Graph 账号必须始终明确显示并使用 OAuth2"
        )
        try expect(
            MicrosoftAuthenticationPolicy.requiresInteractiveSignIn(
                readPreference: .graph,
                authenticationMode: .password,
                server: "outlook.office365.com",
                refreshToken: ""
            ),
            "Graph 账号没有 Refresh Token 时必须进入 Microsoft 授权"
        )
        try expect(
            !MicrosoftAuthenticationPolicy.requiresInteractiveSignIn(
                readPreference: .graph,
                authenticationMode: .oauth2,
                server: "outlook.office365.com",
                refreshToken: String(repeating: "t", count: 40)
            ),
            "Graph 账号已有有效 Refresh Token 时不应重复要求授权"
        )
        let previouslyRejectedToken = "synthetic-rejected-token-" + String(repeating: "r", count: 48)
        let replacementToken = "synthetic-replacement-token-" + String(repeating: "n", count: 48)
        try expect(
            !MicrosoftAuthenticationPolicy.requiresInteractiveSignIn(
                healthStatus: .authorizationRequired,
                readPreference: .graph,
                authenticationMode: .oauth2,
                server: "outlook.office365.com",
                storedRefreshToken: "",
                enteredRefreshToken: replacementToken
            ),
            "此前缺少 Token 的账号填入 Refresh Token 后必须先验证，不能继续强制授权"
        )
        try expect(
            !MicrosoftAuthenticationPolicy.requiresInteractiveSignIn(
                healthStatus: .expired,
                readPreference: .graph,
                authenticationMode: .oauth2,
                server: "outlook.office365.com",
                storedRefreshToken: previouslyRejectedToken,
                enteredRefreshToken: replacementToken
            ),
            "替换已失效 Token 后必须先验证新 Token"
        )
        try expect(
            MicrosoftAuthenticationPolicy.requiresInteractiveSignIn(
                healthStatus: .expired,
                readPreference: .graph,
                authenticationMode: .oauth2,
                server: "outlook.office365.com",
                storedRefreshToken: previouslyRejectedToken,
                enteredRefreshToken: previouslyRejectedToken
            ),
            "未更换的已失效 Token 必须继续要求重新授权"
        )
        try expect(
            MicrosoftAuthenticationPolicy.authorizationStatusLabel(refreshToken: "") == "需要授权",
            "空 Refresh Token 必须明确显示需要授权"
        )
        try expect(
            MicrosoftAuthenticationPolicy.authorizationStatusLabel(
                healthStatus: .authorizationRequired,
                storedRefreshToken: "",
                enteredRefreshToken: replacementToken
            ) == "待验证",
            "需要授权状态下填入新 Token 后必须显示待验证，不能继续显示需要授权"
        )
        try expect(
            MicrosoftAuthenticationPolicy.authorizationStatusLabel(
                healthStatus: .expired,
                storedRefreshToken: previouslyRejectedToken,
                enteredRefreshToken: replacementToken
            ) == "待验证",
            "替换失效 Token 后授权状态必须显示待验证"
        )
        try expect(
            MicrosoftAuthenticationPolicy.authorizationStatusLabel(
                healthStatus: .expired,
                storedRefreshToken: previouslyRejectedToken,
                enteredRefreshToken: previouslyRejectedToken
            ) == "需要重新授权",
            "仍使用已失效 Token 时必须明确显示需要重新授权"
        )
        try expect(
            MicrosoftAuthenticationPolicy.authorizationStatusLabel(
                refreshToken: String(repeating: "t", count: 40)
            ) == "已保存",
            "有效 Refresh Token 必须明确显示已保存"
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
                status: .healthy,
                requiresInteractiveSignIn: true
            ) == .start,
            "状态尚未更新但 Token 缺失时也必须允许授权"
        )
        try expect(
            AccountReauthorizationLaunchPolicy.decision(
                isBusy: false,
                isAccountBatchRunning: false,
                status: .healthy,
                requiresInteractiveSignIn: false
            ) == .notRequired,
            "正常账号不能被误导进入重新授权"
        )
        let accountOperationBinding = AccountOperationBinding(accountID: "account-a")
        try expect(
            accountOperationBinding.isStillSelected(accountID: "account-a"),
            "账号任务必须允许写回启动它的账号"
        )
        try expect(
            !accountOperationBinding.isStillSelected(accountID: "account-b"),
            "账号切换后旧任务必须拒绝写入新账号"
        )
        let activeOperationID = UUID()
        try expect(
            AccountOperationMutationPolicy.canApply(
                binding: accountOperationBinding,
                selectedAccountID: "account-a",
                operationID: activeOperationID,
                currentOperationID: activeOperationID
            ),
            "当前账号的最新任务必须允许提交结果"
        )
        try expect(
            !AccountOperationMutationPolicy.canApply(
                binding: accountOperationBinding,
                selectedAccountID: "account-b",
                operationID: activeOperationID,
                currentOperationID: activeOperationID
            ),
            "切换账号后旧任务结果必须被丢弃"
        )
        try expect(
            !AccountOperationMutationPolicy.canApply(
                binding: accountOperationBinding,
                selectedAccountID: "account-a",
                operationID: activeOperationID,
                currentOperationID: UUID()
            ),
            "被后续任务取代的旧结果必须被丢弃"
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
            MicrosoftAuthenticationPolicy.graphAccessScope(
                graphScope: "https://graph.microsoft.com/Mail.Read"
            ) == "https://graph.microsoft.com/Mail.Read https://graph.microsoft.com/User.Read",
            "没有目标邮箱可绑定时，Graph Refresh Token 交换必须保留 /me 所需的 User.Read"
        )
        try expect(
            MicrosoftAuthenticationPolicy.graphAccessScope(
                graphScope: "https://graph.microsoft.com/Mail.Read https://graph.microsoft.com/user.read"
            ) == "https://graph.microsoft.com/Mail.Read https://graph.microsoft.com/user.read",
            "Graph access scope 不能重复追加大小写不同的 User.Read"
        )
        try expect(
            MicrosoftAuthenticationPolicy.graphRefreshScope(
                graphScope: "https://graph.microsoft.com/Mail.Read",
                mailboxUserPrincipalName: "target-account@example.com"
            ) == "https://graph.microsoft.com/Mail.Read",
            "有目标邮箱时必须直接使用 Mail.Read，不能强迫已有 Token 补授 User.Read"
        )
        try expect(
            MicrosoftAuthenticationPolicy.graphRefreshScope(
                graphScope: "https://graph.microsoft.com/Mail.Read",
                mailboxUserPrincipalName: nil
            ) == "https://graph.microsoft.com/Mail.Read https://graph.microsoft.com/User.Read",
            "没有目标邮箱时仍须通过 User.Read 核对 /me 身份"
        )
        let boundMailboxMessagesURL = try GraphClient.buildMessagesURL(
            folder: "inbox",
            top: 10,
            includeBody: false,
            unreadOnly: false,
            mailboxUserPrincipalName: " Target.Account+tag@Example.com "
        )
        try expect(
            URLComponents(
                url: boundMailboxMessagesURL,
                resolvingAgainstBaseURL: false
            )?.percentEncodedPath
                == "/v1.0/users/target.account%2Btag%40example.com/mailFolders/inbox/messages",
            "Mail.Read 请求必须把规范化邮箱编码进 /users/{userPrincipalName} 路径"
        )
        let signedInUserMessagesURL = try GraphClient.buildMessagesURL(
            folder: "inbox",
            top: 10,
            includeBody: false,
            unreadOnly: false
        )
        try expect(
            signedInUserMessagesURL.path == "/v1.0/me/mailFolders/inbox/messages",
            "没有目标邮箱时必须保留 /me Graph 路径"
        )
        var invalidMailboxTargetWasRejected = false
        do {
            _ = try GraphClient.buildMessagesURL(
                folder: "inbox",
                top: 10,
                includeBody: false,
                unreadOnly: false,
                mailboxUserPrincipalName: "invalid\nmailbox@example.com"
            )
        } catch {
            invalidMailboxTargetWasRejected = true
        }
        try expect(
            invalidMailboxTargetWasRejected,
            "Graph 目标邮箱必须在 URL 构造边界拒绝换行和非法格式"
        )
        try expect(
            MicrosoftAuthenticationPolicy.deviceAuthorizationScope(graphScope: "https://graph.microsoft.com/Mail.Read")
                == "https://graph.microsoft.com/Mail.Read https://graph.microsoft.com/User.Read offline_access",
            "设备授权必须申请 refresh token 和最小的当前用户资料读取权限"
        )
        try expect(
            MicrosoftAuthenticationPolicy.deviceAuthorizationScope(
                graphScope: "https://graph.microsoft.com/Mail.Read offline_access"
            ) == "https://graph.microsoft.com/Mail.Read offline_access https://graph.microsoft.com/User.Read",
            "设备授权不能重复追加 offline_access，并且必须补充 User.Read"
        )
        let syntheticSignInPrompt = MicrosoftSignInPrompt(
            userCode: "ABCD-EFGH",
            verificationURL: URL(string: "https://microsoft.com/devicelogin")!,
            emailAddress: "copy-target@example.com"
        )
        try expect(
            syntheticSignInPrompt.emailAddress == "copy-target@example.com",
            "Microsoft 登录提示必须携带当前授权账号邮箱"
        )
        try expect(
            MicrosoftSignInClipboardItem.emailAddress.copiedStatusText == "邮箱已复制",
            "复制邮箱后必须显示明确反馈"
        )
        try expect(
            MicrosoftSignInClipboardPolicy.shouldClear(
                contents: syntheticSignInPrompt.userCode,
                prompt: syntheticSignInPrompt
            ),
            "授权结束时必须清理由登录浮窗写入的验证码"
        )
        try expect(
            MicrosoftSignInClipboardPolicy.shouldClear(
                contents: syntheticSignInPrompt.emailAddress,
                prompt: syntheticSignInPrompt
            ),
            "授权结束时必须清理由登录浮窗写入的邮箱"
        )
        try expect(
            !MicrosoftSignInClipboardPolicy.shouldClear(
                contents: "unrelated clipboard contents",
                prompt: syntheticSignInPrompt
            ),
            "授权结束时不能清除用户后来复制的其他内容"
        )
        try expect(
            MicrosoftAccountIdentityPolicy.decision(
                accountName: "target-account@example.com",
                emailAddress: "wrong-account@example.com",
                authenticatedEmails: ["wrong-account@example.com"]
            ) == .mismatch(
                expected: "target-account@example.com",
                authenticated: "wrong-account@example.com"
            ),
            "账号名称与旧邮箱串号时，授权必须以账号名称为目标并拒绝错误 Microsoft 身份"
        )
        let signInBinding = MicrosoftSignInBinding(
            accountID: "angela-account",
            accountName: "target-account@example.com",
            emailAddress: "wrong-account@example.com"
        )
        try expect(
            signInBinding.isStillSelected(accountID: "angela-account")
                && !signInBinding.isStillSelected(accountID: "sydney-account"),
            "授权结果必须只允许写回启动授权时绑定的账号 ID"
        )
        let signedInProfile = GraphUserProfile(
            mail: "target-account@example.com",
            userPrincipalName: "TARGET-ACCOUNT@EXAMPLE.COM"
        )
        try expect(
            signedInProfile.authenticatedEmails == ["target-account@example.com"],
            "Microsoft 当前用户资料必须提取、规范化并去重可验证邮箱"
        )
        try expect(
            signInBinding.identityDecision(authenticatedEmails: signedInProfile.authenticatedEmails)
                == .matched(email: "target-account@example.com"),
            "登录邮箱与目标账号一致时才允许继续保存授权"
        )
        try expect(
            signInBinding.identityDecision(authenticatedEmails: [])
                == .missingAuthenticatedEmail(expected: "target-account@example.com"),
            "Microsoft 未返回可核对邮箱时必须熔断授权保存"
        )
        let verifiedStoredTokenEmail = try MicrosoftAccountIdentityPolicy.verifiedEmail(
            accountName: "target-account@example.com",
            emailAddress: "wrong-account@example.com",
            authenticatedEmails: ["target-account@example.com"]
        )
        try expect(
            verifiedStoredTokenEmail == "target-account@example.com",
            "Graph 读信前必须确认 Token 对应目标账号"
        )
        var mismatchedStoredTokenWasRejected = false
        do {
            _ = try MicrosoftAccountIdentityPolicy.verifiedEmail(
                accountName: "target-account@example.com",
                emailAddress: "wrong-account@example.com",
                authenticatedEmails: ["wrong-account@example.com"]
            )
        } catch {
            mismatchedStoredTokenWasRejected = AccountHealthClassifier.status(for: error) == .expired
        }
        try expect(
            mismatchedStoredTokenWasRejected,
            "已保存但属于其他邮箱的 Token 必须在读取邮件前被拒绝"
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
            MicrosoftSignInBrowser.allCases.map(\.label) == ["系统默认浏览器", "Cloak Picker 账号"],
            "重新授权必须提供默认浏览器和 Cloak Picker 账号选项"
        )
        try expect(
            MicrosoftAuthorizationOpenPolicy.primaryBrowser == .cloakPicker
                && MicrosoftAuthorizationOpenPolicy.fallbackBrowsers == [.systemDefault],
            "所有 Microsoft 授权主入口必须直接打开 Cloak Picker 账号选择器，系统默认浏览器只能作为备用入口"
        )
        try expect(
            MicrosoftAuthorizationOpenPolicy.shouldChooseCloakAccount(
                requiresInteractiveSignIn: true
            ),
            "缺少 Refresh Token 时，授权 Microsoft 必须先选择 Cloak Picker 账号"
        )
        try expect(
            !MicrosoftAuthorizationOpenPolicy.shouldChooseCloakAccount(
                requiresInteractiveSignIn: false
            ),
            "已有有效授权时，保存并验证不应无故弹出 Cloak Picker 账号选择器"
        )
        try expect(
            MicrosoftAuthorizationOpenPolicy.browserForSelectedCloakAccount(
                "selected@example.com"
            ) == .cloakPicker,
            "选择 Cloak Picker 账号后必须显式使用 Cloak 浏览器启动授权"
        )
        try expect(
            CloakPickerPolicy.normalizedAccountName("account@example.com") == "account@example.com",
            "Cloak Picker 账号名必须接受现有邮箱式名称"
        )
        try expect(
            CloakPickerPolicy.suggestedAccountName(
                accountName: "target-account@example.com",
                emailAddress: "wrong-account@example.com"
            ) == "target-account@example.com",
            "Cloak Picker 必须优先使用目标账号名称，不能继续打开已串号的邮箱资料目录"
        )
        try expect(
            CloakPickerPolicy.normalizedAccountName("../escape") == nil,
            "Cloak Picker 账号名必须拒绝路径穿越"
        )
        try expect(
            CloakPickerPolicy.normalizedAccountName("中文账号") == nil,
            "账号名校验必须与 NoTrace 启动脚本的 ASCII 白名单一致"
        )
        try expect(
            CloakPickerPolicy.normalizedAccountName("main") == nil,
            "Cloak Picker 保留的 main 资料目录不能作为隔离账号"
        )
        let syntheticHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("mail-reader-cloak-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: syntheticHome) }
        let syntheticAccountBase = CloakPickerPolicy.accountBaseURL(homeDirectory: syntheticHome)
        try FileManager.default.createDirectory(
            at: syntheticAccountBase.appendingPathComponent("selected@example.com", isDirectory: true),
            withIntermediateDirectories: true
        )
        let archivedAccountURL = syntheticAccountBase.appendingPathComponent("archived@example.com", isDirectory: true)
        try FileManager.default.createDirectory(at: archivedAccountURL, withIntermediateDirectories: true)
        try Data().write(to: archivedAccountURL.appendingPathComponent(".cloak-archived"))
        try FileManager.default.createDirectory(
            at: syntheticAccountBase.appendingPathComponent("invalid name", isDirectory: true),
            withIntermediateDirectories: true
        )
        let outsideAccountURL = syntheticHome.appendingPathComponent("outside-account", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideAccountURL, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: syntheticAccountBase.appendingPathComponent("linked@example.com"),
            withDestinationURL: outsideAccountURL
        )
        let listedCloakAccounts = try CloakPickerIntegration.listAccounts(homeDirectory: syntheticHome)
        try expect(
            listedCloakAccounts.map(\.name) == ["selected@example.com"],
            "账号列表必须过滤归档账号、非法目录名和符号链接"
        )
        let syntheticLauncherURL = CloakPickerPolicy.launcherScriptURL(homeDirectory: syntheticHome)
        try FileManager.default.createDirectory(
            at: syntheticLauncherURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("#!/bin/bash\nexit 0\n".utf8).write(to: syntheticLauncherURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: syntheticLauncherURL.path
        )
        let trustedMicrosoftURL = URL(string: "https://microsoft.com/devicelogin")!
        let cloakProcess = try CloakPickerIntegration.makeLaunchProcess(
            accountName: "selected@example.com",
            verificationURL: trustedMicrosoftURL,
            homeDirectory: syntheticHome
        )
        try expect(
            cloakProcess.executableURL?.path == "/bin/bash"
                && cloakProcess.arguments == [
                    syntheticLauncherURL.path,
                    "selected@example.com",
                    trustedMicrosoftURL.absoluteString
                ],
            "Cloak 启动必须使用参数数组传递启动器、账号名和已验证的 Microsoft URL"
        )
        try expect(
            cloakProcess.environment?["CLOAK_ACCOUNT_BASE"] == syntheticAccountBase.path,
            "Cloak 启动必须锁定到 NoTrace 隔离账号目录"
        )
        let sanitizedEnvironment = CloakPickerPolicy.launchEnvironment(
            source: [
                "LANG": "zh_CN.UTF-8",
                "CLOAK_PREFLIGHT": "strict",
                "OPENAI_API_KEY": "must-not-propagate",
                "UNRELATED_SECRET": "must-not-propagate"
            ],
            homeDirectory: syntheticHome,
            repositoryURL: syntheticLauncherURL
                .deletingLastPathComponent()
                .deletingLastPathComponent(),
            accountBaseURL: syntheticAccountBase
        )
        try expect(
            sanitizedEnvironment["LANG"] == "zh_CN.UTF-8"
                && sanitizedEnvironment["CLOAK_PREFLIGHT"] == "strict"
                && sanitizedEnvironment["OPENAI_API_KEY"] == nil
                && sanitizedEnvironment["UNRELATED_SECRET"] == nil,
            "Cloak 浏览器子进程只能继承明确允许的环境变量"
        )
        let rejectedBrowserURL = await MicrosoftBrowserLauncher.open(
            URL(string: "https://example.com")!,
            using: .systemDefault
        )
        try expect(
            !rejectedBrowserURL,
            "浏览器启动器必须拒绝非 Microsoft 登录地址"
        )
        let rejectedBareCloakLaunch = await MicrosoftBrowserLauncher.open(
            trustedMicrosoftURL,
            using: .cloakPicker
        )
        try expect(
            !rejectedBareCloakLaunch,
            "Cloak Picker 模式不能退化为裸 Chromium 或系统浏览器启动"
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

        let eightHyphenImportPreview = AccountImportParser.preview(
            text: "variant@example.com--------synthetic-password----\(syntheticClientID)----\(syntheticToken(81))",
            existingAccounts: []
        )
        try expect(
            eightHyphenImportPreview.uniqueValidCount == 1
                && eightHyphenImportPreview.invalidCount == 0,
            "导入器必须接受邮箱后八横线、其余字段四横线的四段凭据格式"
        )
        try expect(
            eightHyphenImportPreview.rows.first?.credential?.password == "synthetic-password"
                && eightHyphenImportPreview.rows.first?.credential?.clientID == syntheticClientID
                && eightHyphenImportPreview.rows.first?.credential?.refreshToken == syntheticToken(81),
            "八横线兼容格式必须准确拆分密码、Client ID 与 Refresh Token"
        )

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

        let smartNewPlan = try AccountSmartPastePlanner.plan(
            text: syntheticImportLine(9),
            existingAccounts: [existingImportAccount],
            idFactory: { "smart-paste-new" }
        )
        try expect(!smartNewPlan.replacesExisting, "智能粘贴必须识别新账号")
        try expect(
            smartNewPlan.account.id == "smart-paste-new"
                && smartNewPlan.account.emailAddress == "user9@example.com"
                && smartNewPlan.account.clientID == syntheticClientID
                && smartNewPlan.account.imapPassword == "synthetic-password-9"
                && smartNewPlan.account.refreshToken == syntheticToken(9),
            "智能粘贴必须一次识别邮箱、密码、Client ID 与 Refresh Token"
        )
        let smartPlanDescription = String(reflecting: smartNewPlan)
        try expect(!smartPlanDescription.contains("synthetic-password"), "智能粘贴计划的调试文本不得暴露密码")
        try expect(!smartPlanDescription.contains("synthetic-refresh-token"), "智能粘贴计划的调试文本不得暴露 Refresh Token")

        let blankSmartPasteAccount = MailAccountProfile(
            id: "blank-smart-paste-account",
            name: "默认账号",
            clientID: syntheticClientID,
            tenant: "common",
            scope: "https://graph.microsoft.com/Mail.Read",
            clientSecret: "",
            refreshToken: ""
        )
        let reusedBlankSmartPlan = try AccountSmartPastePlanner.plan(
            text: syntheticImportLine(10),
            existingAccounts: [blankSmartPasteAccount],
            preferredPlaceholderID: blankSmartPasteAccount.id
        )
        try expect(
            reusedBlankSmartPlan.account.id == blankSmartPasteAccount.id
                && reusedBlankSmartPlan.account.emailAddress == "user10@example.com",
            "首次智能粘贴必须复用当前空白账号，不能留下多余的默认账号"
        )

        var staleSmartExistingAccount = existingImportAccount
        staleSmartExistingAccount.name = "other-mailbox@example.com"
        staleSmartExistingAccount.readMode = .imap
        staleSmartExistingAccount.clientSecret = "stale-client-secret"
        let smartExistingPlan = try AccountSmartPastePlanner.plan(
            text: syntheticImportLine(8),
            existingAccounts: [staleSmartExistingAccount]
        )
        try expect(smartExistingPlan.replacesExisting, "智能粘贴必须按邮箱识别已有账号")
        try expect(
            smartExistingPlan.account.id == existingImportAccount.id
                && smartExistingPlan.account.name == staleSmartExistingAccount.name
                && smartExistingPlan.account.refreshToken == syntheticToken(8)
                && smartExistingPlan.account.readMode == .graph
                && smartExistingPlan.account.clientSecret.isEmpty
                && smartExistingPlan.validationAccount.name == existingImportAccount.emailAddress
                && existingImportAccount.refreshToken == syntheticToken(80),
            "已有账号必须保留显示名称，并以粘贴邮箱和无陈旧 Client Secret 的 Graph 优先候选凭据验证"
        )

        let smartCommit = AccountSmartPasteCommitter.apply(
            plan: smartNewPlan,
            outcome: AccountFetchOutcome(
                messages: [],
                readMode: .graph,
                refreshToken: syntheticToken(91),
                timingDetail: "Graph"
            ),
            to: [existingImportAccount],
            checkedAt: Date(timeIntervalSince1970: 1_234)
        )
        try expect(smartCommit.accounts.count == 2, "智能粘贴成功后必须新增候选账号")
        try expect(
            smartCommit.account.healthStatus == .healthy
                && smartCommit.account.readMode == .graph
                && smartCommit.account.refreshToken == syntheticToken(91)
                && smartCommit.account.lastMessageCount == 0,
            "智能粘贴只应提交已验证结果和轮换后的 Refresh Token"
        )

        var rejectedMultipleSmartPaste = false
        do {
            _ = try AccountSmartPastePlanner.plan(
                text: [syntheticImportLine(1), syntheticImportLine(2)].joined(separator: "\n"),
                existingAccounts: []
            )
        } catch {
            rejectedMultipleSmartPaste = error.localizedDescription.contains("一次只读取一个账号")
        }
        try expect(rejectedMultipleSmartPaste, "主界面智能粘贴必须拒绝多账号输入并引导批量导入")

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

        let fileVaultURL = temporaryRoot
            .appendingPathComponent("file-vault", isDirectory: true)
            .appendingPathComponent("credentials.json")
        let fileVault = FileAccountCredentialVault(fileURL: fileVaultURL)
        let fileCredential = AccountCredentialPayload(
            clientSecret: syntheticToken(69),
            refreshToken: syntheticToken(70),
            imapPassword: "synthetic-file-password"
        )
        try fileVault.replaceCredentials(
            ["file-account": fileCredential],
            accountIDs: ["file-account"]
        )
        let loadedFileCredential = try fileVault.loadCredentials(accountID: "file-account")
        try expect(
            loadedFileCredential == fileCredential,
            "本地凭据文件必须可保存并读取完整凭据"
        )
        let fileVaultAttributes = try FileManager.default.attributesOfItem(atPath: fileVaultURL.path)
        try expect(
            fileVaultAttributes[.posixPermissions] as? Int == 0o600,
            "本地凭据文件权限必须是 0600"
        )
        try fileVault.replaceCredentials([:], accountIDs: ["file-account"])
        let deletedFileCredential = try fileVault.loadCredentials(accountID: "file-account")
        try expect(
            deletedFileCredential == nil,
            "本地凭据文件必须能删除指定账号凭据"
        )
        try fileVault.replaceCredentials(
            ["file-account": fileCredential],
            accountIDs: ["file-account"]
        )
        let rewrittenFileVaultAttributes = try FileManager.default
            .attributesOfItem(atPath: fileVaultURL.path)
        try expect(
            rewrittenFileVaultAttributes[.posixPermissions] as? Int == 0o600,
            "覆盖写入本地凭据文件后权限必须继续保持 0600"
        )
        let fileVaultDirectoryEntries = try FileManager.default.contentsOfDirectory(
            atPath: fileVaultURL.deletingLastPathComponent().path
        )
        try expect(
            fileVaultDirectoryEntries.allSatisfy { !$0.hasSuffix(".tmp") },
            "本地凭据文件写入不得残留明文临时文件"
        )
        try fileVault.replaceCredentials([:], accountIDs: ["file-account"])

        let defaultStorageRoot = temporaryRoot.appendingPathComponent("default-storage", isDirectory: true)
        let defaultLocalVault = TestCredentialVault()
        let untouchedKeychainVault = TestCredentialVault()
        let defaultStorage = try ConfigStore(
            appSupportDirectory: defaultStorageRoot,
            credentialVault: defaultLocalVault,
            keychainCredentialVault: untouchedKeychainVault
        )
        let storageAccounts = Array(defaultMerge.accounts.prefix(3))
        let storagePayload = MailAccountStorePayload(
            selectedAccountID: storageAccounts.first?.id,
            accounts: storageAccounts
        )
        try defaultStorage.saveAccountState(storagePayload)
        let selectionModel = await MainActor.run {
            MailViewModel(store: defaultStorage)
        }
        await MainActor.run {
            selectionModel.selectAccount(id: storageAccounts[1].id)
        }
        let persistedSelectionState = try defaultStorage.loadAccountState()
        try expect(
            persistedSelectionState.selectedAccountID == storageAccounts[1].id,
            "切换账号必须立即持久化，授权期间重启后不能回到另一个账号"
        )
        try expect(defaultStorage.credentialStorageMode == .localFile, "新安装必须默认使用本地文件")
        try expect(
            untouchedKeychainVault.totalOperationCount == 0,
            "默认本地文件模式不得读取、写入或删除钥匙串凭据"
        )
        try expect(
            storageAccounts.allSatisfy {
                defaultLocalVault.credential(for: $0.id) == AccountCredentialPayload(account: $0)
            },
            "新安装必须把全部账号凭据批量写入本地存储"
        )
        let defaultModeText = try String(
            contentsOf: defaultStorage.credentialStorageModeFile,
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        try expect(defaultModeText == CredentialStorageMode.localFile.rawValue, "默认存储模式必须持久化")
        let defaultModeAttributes = try FileManager.default.attributesOfItem(
            atPath: defaultStorage.credentialStorageModeFile.path
        )
        try expect(
            defaultModeAttributes[.posixPermissions] as? Int == 0o600,
            "存储模式文件权限必须是 0600"
        )

        let legacyKeychainRoot = temporaryRoot.appendingPathComponent("legacy-keychain", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyKeychainRoot, withIntermediateDirectories: true)
        let legacyKeychainAccountsFile = legacyKeychainRoot.appendingPathComponent(".mail-accounts.json")
        let legacyKeychainMetadata = try JSONEncoder().encode(storagePayload)
        try legacyKeychainMetadata.write(to: legacyKeychainAccountsFile, options: .atomic)
        let migratedLocalVault = TestCredentialVault()
        let legacyKeychainVault = TestCredentialVault()
        for account in storageAccounts {
            legacyKeychainVault.seed(
                AccountCredentialPayload(account: account),
                accountID: account.id
            )
        }
        let legacyKeychainStore = try ConfigStore(
            appSupportDirectory: legacyKeychainRoot,
            credentialVault: migratedLocalVault,
            legacyKeychainCredentialVault: legacyKeychainVault
        )
        let migratedKeychainState = try legacyKeychainStore.loadAccountState()
        try expect(
            legacyKeychainVault.bulkLoadCallCount == 1 && legacyKeychainVault.singleLoadCallCount == 0,
            "旧版多账号钥匙串迁移必须由上层一次整批事务发起"
        )
        try expect(
            migratedKeychainState.accounts.map(\.refreshToken) == storageAccounts.map(\.refreshToken),
            "旧版钥匙串迁移必须恢复全部账号凭据"
        )
        try expect(
            storageAccounts.allSatisfy {
                migratedLocalVault.credential(for: $0.id) == AccountCredentialPayload(account: $0)
            },
            "旧版钥匙串凭据必须在校验后迁移到本地文件"
        )
        try expect(legacyKeychainVault.isEmpty, "迁移校验成功后必须清理旧钥匙串记录")
        try expect(
            legacyKeychainStore.credentialStorageMode == .localFile,
            "旧版安装迁移后必须默认切换为本地文件"
        )

        let modeSwitchRoot = temporaryRoot.appendingPathComponent("mode-switch", isDirectory: true)
        let switchLocalVault = TestCredentialVault()
        let switchKeychainVault = TestCredentialVault()
        let modeSwitchStore = try ConfigStore(
            appSupportDirectory: modeSwitchRoot,
            credentialVault: switchLocalVault,
            keychainCredentialVault: switchKeychainVault
        )
        try modeSwitchStore.saveAccountState(storagePayload)
        try modeSwitchStore.setCredentialStorageMode(.keychain, payload: storagePayload)
        try expect(modeSwitchStore.credentialStorageMode == .keychain, "客户选择钥匙串后必须切换成功")
        try expect(switchLocalVault.isEmpty, "切换钥匙串后必须清理本地文件中的对应凭据")
        try expect(
            storageAccounts.allSatisfy {
                switchKeychainVault.credential(for: $0.id) == AccountCredentialPayload(account: $0)
            },
            "切换钥匙串必须一次迁移全部账号"
        )
        try modeSwitchStore.setCredentialStorageMode(.localFile, payload: storagePayload)
        try expect(modeSwitchStore.credentialStorageMode == .localFile, "客户必须能切回本地文件")
        try expect(switchKeychainVault.isEmpty, "切回本地文件后必须清理钥匙串对应记录")
        try expect(
            storageAccounts.allSatisfy {
                switchLocalVault.credential(for: $0.id) == AccountCredentialPayload(account: $0)
            },
            "切回本地文件必须保留全部账号凭据"
        )

        let failedSwitchRoot = temporaryRoot.appendingPathComponent("failed-switch", isDirectory: true)
        let rollbackLocalVault = TestCredentialVault()
        let rollbackKeychainVault = TestCredentialVault()
        let failedSwitchStore = try ConfigStore(
            appSupportDirectory: failedSwitchRoot,
            credentialVault: rollbackLocalVault,
            keychainCredentialVault: rollbackKeychainVault
        )
        try failedSwitchStore.saveAccountState(storagePayload)
        rollbackKeychainVault.failOnSaveAccountID = storageAccounts[1].id
        var modeSwitchFailed = false
        do {
            try failedSwitchStore.setCredentialStorageMode(.keychain, payload: storagePayload)
        } catch {
            modeSwitchFailed = true
        }
        try expect(modeSwitchFailed, "目标存储写入失败时整批切换必须失败")
        try expect(failedSwitchStore.credentialStorageMode == .localFile, "切换失败必须保持原存储模式")
        try expect(
            storageAccounts.allSatisfy {
                rollbackLocalVault.credential(for: $0.id) == AccountCredentialPayload(account: $0)
            },
            "切换失败必须保留原存储中的全部凭据"
        )
        try expect(rollbackKeychainVault.isEmpty, "切换失败必须清理目标存储中的半成品")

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
            "回滚必须删除本次事务中新写入但原先不存在的凭据"
        )

        let batchAccounts = Array(defaultMerge.accounts.prefix(4))
        try expect(
            AccountBatchRunner.defaultMaximumConcurrent == 5,
            "批量任务默认并发上限必须提升到 5"
        )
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

        try expect(AccountNamePolicy.isAutoGeneratedPlaceholder("账号 6"), "“账号 N”是自动占位名")
        try expect(AccountNamePolicy.isAutoGeneratedPlaceholder("  默认账号 "), "“默认账号”是自动占位名")
        try expect(!AccountNamePolicy.isAutoGeneratedPlaceholder("账号 6 号"), "带后缀的名称不是自动占位名")
        try expect(!AccountNamePolicy.isAutoGeneratedPlaceholder("账号 六"), "非阿拉伯数字编号不是自动占位名")
        try expect(!AccountNamePolicy.isAutoGeneratedPlaceholder("账号 "), "缺少编号时不是自动占位名")
        try expect(!AccountNamePolicy.isAutoGeneratedPlaceholder("工作邮箱"), "用户自定义名称不能被当成自动占位名")

        func namingProbe(name: String, emailAddress: String) -> MailAccountProfile {
            MailAccountProfile(
                id: "naming-probe",
                name: name,
                clientID: "11111111-2222-3333-4444-555555555555",
                tenant: "common",
                scope: defaultScope,
                clientSecret: "",
                refreshToken: "",
                emailAddress: emailAddress
            )
        }

        try expect(
            namingProbe(name: "账号 6", emailAddress: "user@example.com").displayName == "user@example.com",
            "填写邮箱后必须默认用邮箱名替换自动占位名"
        )
        try expect(
            namingProbe(name: "默认账号", emailAddress: "user@example.com").displayName == "user@example.com",
            "首个账号的“默认账号”占位名同样要让位给邮箱"
        )
        try expect(
            namingProbe(name: "", emailAddress: "user@example.com").displayName == "user@example.com",
            "没有账号名时必须显示邮箱"
        )
        try expect(
            namingProbe(name: "工作邮箱", emailAddress: "user@example.com").displayName == "工作邮箱",
            "用户重命名后的名称优先于邮箱"
        )
        try expect(
            namingProbe(name: "账号 6", emailAddress: "").displayName == "账号 6",
            "还没有邮箱时必须保留编号占位名，避免多个空账号显示成同一个 Client ID 前缀"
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

        let appSourceDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let appSourceURLs = try FileManager.default
            .contentsOfDirectory(at: appSourceDirectory, includingPropertiesForKeys: nil)
            .filter {
                $0.pathExtension == "swift"
                    && $0.lastPathComponent != URL(fileURLWithPath: #filePath).lastPathComponent
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        try expect(!appSourceURLs.isEmpty, "必须能找到应用源文件")
        let appSource = try appSourceURLs
            .map { try String(contentsOf: $0, encoding: .utf8) }
            .joined(separator: "\n")
        try expect(
            !appSource.contains("Timer.publish(every:"),
            "应用不得通过定时器自动读取邮件"
        )
        try expect(
            !appSource.contains("@Environment(\\.scenePhase) private var scenePhase"),
            "应用不得在启动或回到前台时自动读取邮件"
        )
        try expect(
            !appSource.contains("refreshAutomaticallyIfNeeded"),
            "应用只能由用户主动操作触发读取"
        )
        try expect(
            appSource.contains("Button(\"刷新邮件\") { model.loadMessages() }"),
            "菜单栏必须保留用户主动刷新入口"
        )
        try expect(
            appSource.contains("model.smartPasteCredentialAndLoadFromClipboard()"),
            "主界面必须保留用户主动粘贴整串并读取入口"
        )
        try expect(
            appSource.contains(".sheet(isPresented: $showRenameAccount)"),
            "重命名必须用 sheet 呈现；alert 内嵌 TextField 在本应用的侧边栏层级里不会出现输入框"
        )
        try expect(
            !appSource.contains("isPresented: $showRenameAccount) {\n            TextField"),
            "重命名不得退回 alert 内嵌 TextField 的写法"
        )
        try expect(
            appSource.contains("model.renameSelectedAccount(to: draft)"),
            "重命名对话框必须把输入提交给账号重命名动作"
        )
        try expect(
            appSource.contains("model.resetSelectedAccountNameToAuto()"),
            "重命名对话框必须提供改回邮箱自动命名的入口"
        )
        try expect(
            !appSource.contains("账号 \\(accounts.count + 1)\" : cleanName"),
            "保存账号时不得再写回“账号 N”占位名，否则邮箱自动命名会被永久遮蔽"
        )
        try expect(
            appSource.components(separatedBy: "Button(\"复制邮箱\")").count - 1 == 2,
            "Microsoft 登录浮窗和主窗口授权提示都必须提供复制邮箱按钮"
        )
        try expect(
            appSource.contains("copyEmail: { [weak self] in self?.copyMicrosoftSignInEmail() }"),
            "复制邮箱按钮必须只调用当前授权提示的邮箱复制动作"
        )

        let imapCommands = appSource
            .components(separatedBy: "sendCommand(\"")
            .dropFirst()
            .map { fragment -> String in
                let literal = fragment.components(separatedBy: "\"").first ?? ""
                return (literal.components(separatedBy: "\\(").first ?? "")
                    .split(separator: " ")
                    .prefix(2)
                    .joined(separator: " ")
                    .uppercased()
            }
        try expect(
            !imapCommands.isEmpty,
            "必须能解析出 IMAP 命令，否则只读契约断言会静默失效"
        )
        let readOnlyIMAPCommands: Set<String> = [
            "AUTHENTICATE XOAUTH2",
            "LOGIN",
            "LOGOUT",
            "SELECT",
            "UID SEARCH",
            "UID FETCH"
        ]
        let writeIMAPCommands = imapCommands.filter { !readOnlyIMAPCommands.contains($0) }
        try expect(
            writeIMAPCommands.isEmpty,
            "IMAP 只允许只读命令，不得发送写命令: \(writeIMAPCommands)"
        )
        try expect(
            appSource.components(separatedBy: "BODY.PEEK[").count - 1 > 0,
            "IMAP 取信必须使用 BODY.PEEK"
        )
        try expect(
            appSource.components(separatedBy: "BODY[").count - 1 == 0,
            "IMAP 取信不得使用裸 BODY[，它会在服务器上把邮件隐式标记为已读"
        )
        for writeMethod in ["DELETE", "PATCH", "PUT"] {
            try expect(
                !appSource.contains("httpMethod = \"\(writeMethod)\""),
                "Graph 请求不得使用写方法 \(writeMethod)"
            )
        }
        try expect(
            !appSource.contains("sendMail"),
            "应用不得调用 Graph 发信接口"
        )

        let sessionIdentitySource = (
            appSource
                .components(separatedBy: "static func sessionIdentity(for config: IMAPConfig) -> String")
                .dropFirst()
                .first ?? ""
        )
        .components(separatedBy: "\n    }")
        .first ?? ""
        try expect(
            sessionIdentitySource.contains("config.emailAddress.lowercased()"),
            "IMAP 会话身份必须包含邮箱地址，否则不同账号可能复用同一条已认证连接"
        )
        try expect(
            sessionIdentitySource.contains("config.server.lowercased()"),
            "IMAP 会话身份必须包含服务器地址"
        )
        try expect(
            sessionIdentitySource.contains("config.port"),
            "IMAP 会话身份必须包含端口"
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
    private(set) var singleLoadCallCount = 0
    private(set) var bulkLoadCallCount = 0
    private(set) var saveCallCount = 0
    private(set) var deleteCallCount = 0

    var isEmpty: Bool { values.isEmpty }

    var totalOperationCount: Int {
        singleLoadCallCount + bulkLoadCallCount + saveCallCount + deleteCallCount
    }

    func seed(_ credentials: AccountCredentialPayload, accountID: String) {
        values[accountID] = credentials
    }

    func credential(for accountID: String) -> AccountCredentialPayload? {
        values[accountID]
    }

    func loadCredentials(accountID: String) throws -> AccountCredentialPayload? {
        singleLoadCallCount += 1
        return values[accountID]
    }

    func saveCredentials(_ credentials: AccountCredentialPayload, accountID: String) throws {
        saveCallCount += 1
        if accountID == failOnSaveAccountID {
            throw SyntheticBatchError(message: "synthetic vault failure")
        }
        values[accountID] = credentials
    }

    func deleteCredentials(accountID: String) throws {
        deleteCallCount += 1
        values.removeValue(forKey: accountID)
    }

    func loadCredentials(accountIDs: Set<String>) throws -> [String: AccountCredentialPayload] {
        bulkLoadCallCount += 1
        return values.filter { accountIDs.contains($0.key) }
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
