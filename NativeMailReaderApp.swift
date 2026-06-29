import AppKit
import Combine
import Foundation
import SwiftUI

private let appName = "Microsoft Mail Reader"
private let defaultScope = "https://graph.microsoft.com/Mail.Read"
private let graphBaseURL = "https://graph.microsoft.com/v1.0"
private let placeholderClientID = "00000000-0000-0000-0000-000000000000"
private let placeholderRefreshToken = "PASTE_REFRESH_TOKEN_HERE"

struct MailConfig: Sendable {
    let clientID: String
    let refreshToken: String
    let tenant: String
    let scope: String
    let clientSecret: String?
    let cacheFile: URL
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
}

struct TokenResponse: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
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
    let content: String?
}

enum MailReaderError: LocalizedError {
    case config(String)
    case api(String)

    var errorDescription: String? {
        switch self {
        case .config(let message), .api(let message):
            return message
        }
    }
}

final class ConfigStore {
    let appSupportDirectory: URL
    let envFile: URL
    let cacheFile: URL

    init() throws {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        appSupportDirectory = base.appendingPathComponent(appName, isDirectory: true)
        envFile = appSupportDirectory.appendingPathComponent(".env")
        cacheFile = appSupportDirectory.appendingPathComponent(".ms-mail-token-cache.json")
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
                "MS_CLIENT_ID=00000000-0000-0000-0000-000000000000",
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

    func saveEnv(clientID: String, tenant: String, scope: String, clientSecret: String?, refreshToken: String?) throws {
        let lines = [
            "MS_CLIENT_ID=\(clientID)",
            "MS_TENANT=\(tenant)",
            "MS_SCOPE=\(scope)",
            "MS_REFRESH_TOKEN=\(refreshToken ?? "")",
            "MS_CLIENT_SECRET=\(clientSecret ?? "")",
            ""
        ]
        try lines.joined(separator: "\n").write(to: envFile, atomically: true, encoding: .utf8)
        try setPrivatePermissions(envFile)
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

    func writeCachedRefreshToken(_ token: String) throws {
        let payload: [String: String] = [
            "refresh_token": token,
            "note": "Sensitive token cache. Do not commit or share this file."
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: cacheFile, options: .atomic)
        try setPrivatePermissions(cacheFile)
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

    static func listMessages(
        accessToken: String,
        folder: String,
        top: Int,
        pages: Int,
        includeBody: Bool,
        unreadOnly: Bool
    ) async throws -> [MailMessage] {
        var messages: [MailMessage] = []
        var nextURL: URL? = buildMessagesURL(folder: folder, top: top, includeBody: includeBody, unreadOnly: unreadOnly)

        for _ in 0..<max(1, min(pages, 5)) {
            guard let url = nextURL else {
                break
            }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("outlook.body-content-type=\"text\"", forHTTPHeaderField: "Prefer")

            let data = try await requestData(request)
            let response: GraphMessagesResponse
            do {
                response = try JSONDecoder().decode(GraphMessagesResponse.self, from: data)
            } catch {
                throw MailReaderError.api("Graph messages 响应结构不符合预期")
            }

            messages.append(contentsOf: response.value.map(normalize))
            if let rawNext = response.nextLink {
                nextURL = URL(string: rawNext)
            } else {
                nextURL = nil
            }
        }
        return messages
    }

    private static func buildMessagesURL(folder: String, top: Int, includeBody: Bool, unreadOnly: Bool) -> URL {
        var pathAllowed = CharacterSet.urlPathAllowed
        pathAllowed.remove(charactersIn: "/")
        let safeFolder = folder.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? "inbox"

        var components = URLComponents(string: "\(graphBaseURL)/me/mailFolders/\(safeFolder)/messages")!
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
        return components.url!
    }

    private static func normalize(_ item: GraphMessage) -> MailMessage {
        let name = item.from?.emailAddress?.name ?? ""
        let mailbox = item.from?.emailAddress?.mailbox ?? ""
        let sender: String
        if !name.isEmpty && !mailbox.isEmpty && name != mailbox {
            sender = "\(name) <\(mailbox)>"
        } else {
            sender = mailbox
        }

        return MailMessage(
            id: item.id ?? UUID().uuidString,
            receivedDateTime: item.receivedDateTime ?? "",
            subject: item.subject?.isEmpty == false ? item.subject! : "(no subject)",
            sender: sender,
            isRead: item.isRead ?? true,
            webLink: item.webLink ?? "",
            bodyPreview: item.bodyPreview ?? "",
            body: item.body?.content ?? ""
        )
    }

    private static func requestData(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MailReaderError.api("网络响应不是 HTTP")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MailReaderError.api(parseAPIError(data, statusCode: http.statusCode))
        }
        return data
    }

    private static func parseAPIError(_ data: Data, statusCode: Int) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any] {
                let code = error["code"] ?? error["error"] ?? "error"
                let message = error["message"] ?? error["error_description"] ?? "no message"
                return "HTTP \(statusCode): \(code) - \(message)"
            }
            if let error = object["error"] as? String {
                let description = object["error_description"] as? String ?? "no description"
                return "HTTP \(statusCode): \(error) - \(description)"
            }
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        return "HTTP \(statusCode): \(body.prefix(500))"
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

@MainActor
final class MailViewModel: ObservableObject {
    @Published var clientID = ""
    @Published var tenant = "common"
    @Published var scope = defaultScope
    @Published var clientSecret = ""
    @Published var refreshTokenInput = ""
    @Published var hasRefreshToken = false

    @Published var folder = "inbox"
    @Published var top = 10
    @Published var pages = 1
    @Published var unreadOnly = false
    @Published var includeBody = false

    @Published var messages: [MailMessage] = []
    @Published var selectedMessageID: MailMessage.ID?
    @Published var isBusy = false
    @Published var statusText = ""
    @Published var errorMessage: String?

    let store: ConfigStore

    init() {
        do {
            store = try ConfigStore()
            try store.ensureFiles()
            loadStoredValues()
        } catch {
            fatalError(error.localizedDescription)
        }
    }

    var selectedMessage: MailMessage? {
        messages.first { $0.id == selectedMessageID }
    }

    func loadStoredValues() {
        do {
            let env = try store.loadEnv()
            let storedClientID = env["MS_CLIENT_ID"] ?? ""
            clientID = storedClientID == placeholderClientID ? "" : storedClientID
            tenant = env["MS_TENANT"] ?? "common"
            scope = env["MS_SCOPE"] ?? defaultScope
            clientSecret = env["MS_CLIENT_SECRET"] ?? ""
            hasRefreshToken = store.readCachedRefreshToken() != nil || !normalizedEnvRefreshToken(env).isEmpty
            statusText = "配置文件: \(store.envFile.path)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveConfig() {
        run {
            let config = try self.currentConfig()
            let token = try await GraphClient.exchangeRefreshToken(config)
            try self.store.saveEnv(
                clientID: config.clientID,
                tenant: config.tenant,
                scope: config.scope,
                clientSecret: config.clientSecret,
                refreshToken: self.refreshTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? self.existingEnvRefreshToken() : self.refreshTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if let rotated = token.refreshToken, !rotated.isEmpty {
                try self.store.writeCachedRefreshToken(rotated)
            }
            self.refreshTokenInput = ""
            self.hasRefreshToken = true
            self.statusText = "配置保存并验证成功"
        }
    }

    func loadMessages() {
        run {
            let config = try self.currentConfig()
            let token = try await GraphClient.exchangeRefreshToken(config)
            if let rotated = token.refreshToken, !rotated.isEmpty {
                try self.store.writeCachedRefreshToken(rotated)
                self.hasRefreshToken = true
            }
            let loaded = try await GraphClient.listMessages(
                accessToken: token.accessToken,
                folder: self.folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "inbox" : self.folder.trimmingCharacters(in: .whitespacesAndNewlines),
                top: self.top,
                pages: self.pages,
                includeBody: self.includeBody,
                unreadOnly: self.unreadOnly
            )
            self.messages = loaded
            self.selectedMessageID = loaded.first?.id
            self.statusText = loaded.isEmpty ? "没有读取到邮件" : "已读取 \(loaded.count) 封邮件"
        }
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

    private func run(_ operation: @escaping () async throws -> Void) {
        isBusy = true
        errorMessage = nil
        Task {
            do {
                try await operation()
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.isBusy = false
        }
    }

    private func currentConfig() throws -> MailConfig {
        let cleanClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTenant = tenant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "common" : tenant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanScope = scope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultScope : scope.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let typedToken = refreshTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let refreshToken = typedToken.isEmpty ? (store.readCachedRefreshToken() ?? existingEnvRefreshToken()) : typedToken

        try validateClientID(cleanClientID)
        try validateTenant(cleanTenant)
        try validateValue(cleanScope, name: "Scope")
        if !cleanScope.hasPrefix("https://graph.microsoft.com/") {
            throw MailReaderError.config("Scope 必须以 https://graph.microsoft.com/ 开头")
        }
        if refreshToken.count < 40 {
            throw MailReaderError.config("缺少 Refresh Token，或格式不正确（长度应至少为 40 字符）")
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

    private func existingEnvRefreshToken() -> String {
        guard let env = try? store.loadEnv() else {
            return ""
        }
        return normalizedEnvRefreshToken(env)
    }

    private func normalizedEnvRefreshToken(_ env: [String: String]) -> String {
        let token = env["MS_REFRESH_TOKEN"] ?? ""
        if token == placeholderRefreshToken {
            return ""
        }
        return token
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
                .frame(minWidth: 300, idealWidth: 330, maxWidth: 380)

            VStack(spacing: 0) {
                ToolbarView()
                if let error = model.errorMessage, !error.isEmpty {
                    Text(error)
                        .foregroundStyle(.red)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.red.opacity(0.08))
                }

                HSplitView {
                    MessageListView()
                        .frame(minWidth: 340, idealWidth: 430)
                    MessageDetailView()
                        .frame(minWidth: 420)
                }
            }
        }
        .frame(minWidth: 980, minHeight: 640)
    }
}

struct SidebarView: View {
    @EnvironmentObject private var model: MailViewModel
    @State private var showAdvancedConfig = false
    @State private var showReadOptions = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    MicrosoftMark()
                        .frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Microsoft Mail Reader")
                            .font(.title2.weight(.semibold))
                        Text("本机只读收件箱")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("必要配置")
                            .font(.headline)
                        TextField("Client ID", text: $model.clientID)
                            .textFieldStyle(.roundedBorder)
                        SecureField(model.hasRefreshToken ? "Refresh Token（留空表示不修改）" : "Refresh Token", text: $model.refreshTokenInput)
                            .textFieldStyle(.roundedBorder)
                        if model.hasRefreshToken {
                            Text("已保存 Refresh Token。留空不会覆盖现有 token。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        DisclosureGroup("高级设置", isExpanded: $showAdvancedConfig) {
                            VStack(alignment: .leading, spacing: 10) {
                                TextField("Tenant", text: $model.tenant)
                                    .textFieldStyle(.roundedBorder)
                                TextField("Scope", text: $model.scope)
                                    .textFieldStyle(.roundedBorder)
                                SecureField("Client Secret（可选）", text: $model.clientSecret)
                                    .textFieldStyle(.roundedBorder)
                                Text("通常保持默认即可。个人账号失败时可把 Tenant 改为 consumers。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button {
                                    model.openConfigFolder()
                                } label: {
                                    Label("打开配置文件", systemImage: "folder")
                                }
                            }
                            .padding(.top, 8)
                        }

                        Button("保存并验证") { model.saveConfig() }
                            .keyboardShortcut("s", modifiers: [.command])
                    }
                    .padding(.vertical, 4)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("读取")
                            .font(.headline)
                        Toggle("只看未读", isOn: $model.unreadOnly)
                        Toggle("读取正文", isOn: $model.includeBody)
                        DisclosureGroup("更多读取选项", isExpanded: $showReadOptions) {
                            VStack(alignment: .leading, spacing: 10) {
                                TextField("文件夹", text: $model.folder)
                                    .textFieldStyle(.roundedBorder)
                                Stepper(value: $model.top, in: 1...50) {
                                    Text("每页数量: \(model.top)")
                                }
                                Stepper(value: $model.pages, in: 1...5) {
                                    Text("页数: \(model.pages)")
                                }
                            }
                            .padding(.top, 8)
                        }
                        Button("读取邮件") { model.loadMessages() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut("r", modifiers: [.command])
                            .disabled(model.isBusy)
                    }
                    .padding(.vertical, 4)
                }

                Text(model.statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(18)
        }
        .background(Color(nsColor: .windowBackgroundColor))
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

struct ToolbarView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        HStack {
            Text(model.messages.isEmpty ? "邮件" : "邮件 \(model.messages.count)")
                .font(.headline)
            Spacer()
            if model.isBusy {
                ProgressView()
                    .controlSize(.small)
            }
            Button("刷新") { model.loadMessages() }
                .disabled(model.isBusy)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

struct MessageListView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        List(selection: $model.selectedMessageID) {
            ForEach(model.messages) { message in
                VStack(alignment: .leading, spacing: 5) {
                    Text(message.subject)
                        .font(message.isRead ? .body : .body.weight(.semibold))
                        .lineLimit(1)
                    Text("\(message.receivedDateTime)  |  \(message.sender)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !message.bodyPreview.isEmpty {
                        Text(message.bodyPreview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 5)
                .tag(Optional(message.id))
            }
        }
        .overlay {
            if model.messages.isEmpty {
                ContentUnavailableView("没有邮件", systemImage: "tray", description: Text("点击“读取邮件”后会显示结果。"))
            }
        }
    }
}

struct MessageDetailView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        Group {
            if let message = model.selectedMessage {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(message.subject)
                            .font(.title2.weight(.semibold))
                            .textSelection(.enabled)
                        Text("\(message.receivedDateTime)  |  \(message.sender)  |  \(message.isRead ? "read" : "unread")")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)

                        if !message.webLink.isEmpty {
                            Button("在 Outlook 打开") {
                                model.openSelectedInOutlook()
                            }
                        }

                        Divider()

                        Text(message.body.isEmpty ? (message.bodyPreview.isEmpty ? "没有正文内容。勾选“读取正文”后重新读取可获取更多内容。" : message.bodyPreview) : message.body)
                            .font(.body)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
            } else {
                ContentUnavailableView("选择一封邮件", systemImage: "envelope.open", description: Text("读取邮件后，在左侧选择一封查看详情。"))
            }
        }
    }
}

@main
struct NativeMailReaderApp: App {
    @StateObject private var model = MailViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("读取邮件") { model.loadMessages() }
                    .keyboardShortcut("r", modifiers: [.command])
                Button("打开配置文件") { model.openConfigFolder() }
            }
        }
    }
}
