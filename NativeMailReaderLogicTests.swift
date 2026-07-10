import Foundation

@main
struct NativeMailReaderLogicTests {
    private static var passed = 0

    static func main() throws {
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

        print("NativeMailReaderLogicTests: \(passed) passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else {
            throw TestFailure(message: message)
        }
        passed += 1
    }
}

private struct TestFailure: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}
