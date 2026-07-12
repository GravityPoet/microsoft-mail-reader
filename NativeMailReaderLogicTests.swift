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

private struct TestFailure: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}
