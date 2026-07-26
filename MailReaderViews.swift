import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct ContentView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        HSplitView {
            SidebarView()
                .frame(minWidth: 320, idealWidth: 340, maxWidth: 390)

            VStack(spacing: 12) {
                DashboardHeaderView()
                if let error = model.errorMessage, !error.isEmpty {
                    ErrorBanner(message: error)
                }

                HSplitView {
                    MessageListView()
                        .frame(minWidth: 380, idealWidth: 470)
                    MessageDetailView()
                        .frame(minWidth: 420)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.04), radius: 10, y: 3)
            }
            .padding(12)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 1080, maxWidth: .infinity, minHeight: 700, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if model.isMicrosoftSignInActive {
                MicrosoftSignInProgressView()
                    .frame(maxWidth: 500)
                    .padding(.top, 18)
                    .padding(.horizontal, 18)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.isMicrosoftSignInActive)
    }
}

struct SidebarView: View {
    @EnvironmentObject private var model: MailViewModel
    @State private var showAdvancedConfig = false
    @State private var showReadOptions = false
    @State private var showRenameAccount = false
    @State private var showAccountManager = false
    @State private var showCloakAccountPicker = false
    @State private var renameDraft = ""

    var body: some View {
        sidebarScrollView { viewportHeight in
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 11) {
                    MicrosoftMark()
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Microsoft Mail Reader")
                            .font(.title3.weight(.semibold))
                        Label("本机只读", systemImage: "lock.shield.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 2)

                Spacer(minLength: 14)

                SidebarSection(title: "账号与连接", systemImage: "person.crop.circle") {
                    VStack(alignment: .leading, spacing: 12) {
                        SmartCredentialPasteAction()

                        Divider()

                        Picker("当前账号", selection: $model.selectedAccountID) {
                            ForEach(model.accounts) { account in
                                Text(account.displayName).tag(account.id)
                            }
                        }
                        .onChange(of: model.selectedAccountID) { _, newValue in
                            model.selectAccount(id: newValue)
                        }
                        HStack(spacing: 8) {
                            Button {
                                model.addAccount()
                            } label: {
                                Label("新增", systemImage: "plus")
                            }
                            .buttonStyle(.bordered)
                            Button {
                                showAccountManager = true
                            } label: {
                                Label("管理", systemImage: "person.3")
                            }
                            .buttonStyle(.bordered)
                            Button {
                                renameDraft = model.selectedAccountRenameValue
                                showRenameAccount = true
                            } label: {
                                Label("重命名", systemImage: "pencil")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.bordered)
                            .help("重命名当前账号…")
                            Button(role: .destructive) {
                                model.removeSelectedAccount()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.bordered)
                            .disabled(model.accounts.count <= 1)
                            .help("删除当前账号")
                            Spacer(minLength: 0)
                        }
                        switch model.readPreference {
                        case .automatic:
                            AutomaticCredentialFields()
                        case .graph:
                            GraphCredentialFields()
                        case .imap:
                            IMAPCredentialFields()
                        }

                        DisclosureGroup("高级设置", isExpanded: $showAdvancedConfig) {
                            VStack(alignment: .leading, spacing: 10) {
                                Picker(
                                    "读取方式",
                                    selection: Binding(
                                        get: { model.readPreference },
                                        set: { model.setReadPreference($0) }
                                    )
                                ) {
                                    ForEach(MailReadPreference.allCases) { preference in
                                        Text(preference.label).tag(preference)
                                    }
                                }
                                .pickerStyle(.menu)
                                .help("自动模式复用上次成功方式，只在权限不匹配时尝试另一种方式")

                                if model.readPreference == .graph || model.imapAuthenticationMode == .oauth2 {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("应用 Client ID")
                                            .font(.caption.weight(.medium))
                                        TextField("Microsoft 应用 Client ID", text: $model.clientID)
                                            .textFieldStyle(.roundedBorder)
                                        Text("默认已填写；所有账号通常共用同一个 Client ID，新账号也会自动复用。")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    TextField("Tenant", text: $model.tenant)
                                        .textFieldStyle(.roundedBorder)
                                }
                                if model.readPreference == .graph
                                    || (model.readPreference == .automatic && model.imapAuthenticationMode == .oauth2) {
                                    TextField("Scope", text: $model.scope)
                                        .textFieldStyle(.roundedBorder)
                                }
                                if model.readPreference == .graph || model.imapAuthenticationMode == .oauth2 {
                                    Picker("首次授权打开方式", selection: $model.microsoftSignInBrowser) {
                                        ForEach(MicrosoftSignInBrowser.allCases) { browser in
                                            Text(browser.label).tag(browser)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                    .help("仅用于“保存并验证”触发的首次登录；账号管理的“重新授权”会固定先选择 Cloak Picker 账号")
                                    SecureField("Client Secret（可选）", text: $model.clientSecret)
                                        .textFieldStyle(.roundedBorder)
                                }
                                if model.readPreference != .graph {
                                    TextField("IMAP Server", text: $model.imapServer)
                                        .textFieldStyle(.roundedBorder)
                                    Stepper(value: $model.imapPort, in: 1...65535) {
                                        Text("端口: \(model.imapPort)")
                                    }
                                }
                                Button {
                                    model.openConfigFolder()
                                } label: {
                                    Label("打开配置文件", systemImage: "folder")
                                }
                            }
                            .padding(.top, 8)
                        }

                        Button {
                            if model.shouldChooseCloakAccountBeforeSaving {
                                showCloakAccountPicker = true
                            } else {
                                model.saveConfig()
                            }
                        } label: {
                            Label(
                                model.configurationActionLabel,
                                systemImage: model.isBusy ? "hourglass" : "checkmark.shield"
                            )
                                .frame(maxWidth: .infinity)
                        }
                            .buttonStyle(.bordered)
                            .keyboardShortcut("s", modifiers: [.command])
                            .disabled(model.isBusy)
                            .acceptsFirstMouse()

                    }
                }

                Spacer(minLength: 14)

                SidebarSection(title: "读取选项", systemImage: "slider.horizontal.3") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("只看未读", isOn: $model.unreadOnly)
                        Stepper(value: $model.top, in: 1...50) {
                            Text("每页邮件: \(model.top) 封")
                        }
                        Stepper(value: $model.pages, in: 1...5) {
                            Text("读取页数: \(model.pages) 页")
                        }
                        DisclosureGroup("高级读取设置", isExpanded: $showReadOptions) {
                            VStack(alignment: .leading, spacing: 10) {
                                Toggle("读取完整正文（默认开启）", isOn: $model.includeBody)
                                Text("邮件文件夹")
                                    .font(.caption.weight(.medium))
                                TextField(
                                    model.readPreference == .imap || (model.readPreference == .automatic && model.readMode == .imap)
                                        ? "收件箱（INBOX）"
                                        : "收件箱（inbox）",
                                    text: $model.folder
                                )
                                    .textFieldStyle(.roundedBorder)
                                Text("inbox 就是“收件箱”。留空或填写 inbox 都会读取收件箱；也可以填写其他邮件文件夹名称。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Toggle("加载远程图片", isOn: $model.allowRemoteImages)
                                Text("默认关闭，避免邮件图片服务器记录你的打开行为。打开后需要重新读取邮件。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 8)
                        }
                        Button {
                            model.loadMessages()
                        } label: {
                            Label(model.isBusy ? "正在读取..." : "读取邮件列表", systemImage: model.isBusy ? "hourglass" : "tray.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.isBusy)
                            .acceptsFirstMouse()
                    }
                }

                Spacer(minLength: 14)

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: model.isBusy ? "arrow.triangle.2.circlepath" : "checkmark.circle")
                        .foregroundStyle(model.isBusy ? Color.accentColor : Color.secondary)
                    Text(model.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.25), lineWidth: 1)
                )
            }
            .frame(
                maxWidth: .infinity,
                minHeight: max(0, viewportHeight - 32),
                alignment: .topLeading
            )
            .padding(16)
        }
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.055), Color(nsColor: .windowBackgroundColor)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .sheet(isPresented: $showRenameAccount) {
            AccountRenameView(draft: $renameDraft)
                .environmentObject(model)
        }
        .sheet(isPresented: $showAccountManager) {
            AccountManagerView()
                .environmentObject(model)
                .presentationSizing(.fitted)
        }
        .sheet(isPresented: $showCloakAccountPicker) {
            CloakPickerAccountSelectionView(
                suggestedAccountName: model.currentCloakAccountSuggestion,
                onSelect: { account in
                    model.saveConfig(cloakAccountName: account.name)
                },
                onUseSystemDefaultBrowser: {
                    model.saveConfigUsingSystemDefaultBrowser()
                }
            )
        }
    }

    private func sidebarScrollView<Content: View>(
        @ViewBuilder content: @escaping (CGFloat) -> Content
    ) -> some View {
        GeometryReader { geometry in
            ScrollView {
                content(geometry.size.height)
            }
        }
    }
}

struct AccountRenameView: View {
    @EnvironmentObject private var model: MailViewModel
    @Environment(\.dismiss) private var dismiss
    @Binding var draft: String

    private var normalizedDraft: String? {
        AccountNamePolicy.normalized(draft)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Label("重命名账号", systemImage: "pencil")
                    .font(.title2.weight(.semibold))
                Text("名称只用于在本机区分账号，不会改动邮箱本身。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                TextField("账号名称", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commit)
                if let autoName = model.selectedAccountAutoName {
                    Button {
                        model.resetSelectedAccountNameToAuto()
                        dismiss()
                    } label: {
                        Label("改用邮箱名：\(autoName)", systemImage: "envelope")
                    }
                    .buttonStyle(.link)
                    .help("清除自定义名称，账号列表直接显示邮箱地址")
                }
                Text("最多 \(AccountNamePolicy.maximumLength) 个字符，不能只有空白或换行。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)

            Divider()

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("取消", role: .cancel) {
                    dismiss()
                }
                Button("重命名", action: commit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(normalizedDraft == nil)
            }
            .padding(16)
        }
        .frame(width: 440)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func commit() {
        guard normalizedDraft != nil else {
            return
        }
        model.renameSelectedAccount(to: draft)
        dismiss()
    }
}

private enum AccountManagerStatusFilter: String, CaseIterable, Identifiable {
    case all
    case healthy
    case needsAttention
    case unchecked

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部状态"
        case .healthy: return "正常"
        case .needsAttention: return "需处理"
        case .unchecked: return "未检查"
        }
    }

    func matches(_ status: AccountHealthStatus) -> Bool {
        switch self {
        case .all:
            return true
        case .healthy:
            return status == .healthy
        case .needsAttention:
            return [.authorizationRequired, .expired, .permissionMismatch, .invalid, .failed].contains(status)
        case .unchecked:
            return status == .unknown || status == .checking
        }
    }
}

struct CloakPickerAccountSelectionView: View {
    @Environment(\.dismiss) private var dismiss
    let suggestedAccountName: String?
    let onSelect: (CloakPickerAccount) -> Void
    let onUseSystemDefaultBrowser: () -> Void

    @State private var accounts: [CloakPickerAccount] = []
    @State private var selectedAccountName: String?
    @State private var searchText = ""
    @State private var errorMessage: String?
    @State private var statusMessage = "在 Cloak Picker 新建账号后，返回这里刷新列表。"

    private var filteredAccounts: [CloakPickerAccount] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return accounts
        }
        return accounts.filter {
            $0.name.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Label("选择 Cloak Picker 账号", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.title2.weight(.semibold))
                Text("Microsoft 授权页会使用所选账号的独立资料目录、指纹、代理和区域设置打开。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)

            Divider()

            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    TextField("搜索 Cloak 账号", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        reloadAccounts()
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .help("重新读取 Cloak Picker 账号列表")
                }

                if accounts.isEmpty {
                    ContentUnavailableView(
                        "尚无可用 Cloak 账号",
                        systemImage: "person.crop.circle.badge.plus",
                        description: Text("先打开 Cloak Picker 创建账号，再返回刷新；不需要隔离账号时，也可以直接用系统默认浏览器完成本次授权。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredAccounts.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(filteredAccounts, selection: $selectedAccountName) { account in
                        HStack(spacing: 9) {
                            Image(systemName: "person.crop.circle")
                                .foregroundStyle(Color.accentColor)
                            Text(account.name)
                                .privacySensitive()
                            Spacer(minLength: 0)
                            if suggestedAccountName.map({
                                account.name.caseInsensitiveCompare($0) == .orderedSame
                            }) == true {
                                Text("同名账号")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tag(account.name)
                        .contentShape(Rectangle())
                    }
                    .listStyle(.inset)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                    )
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(statusMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    dismiss()
                    onUseSystemDefaultBrowser()
                } label: {
                    Label("改用系统默认浏览器完成本次授权", systemImage: "safari")
                }
                .buttonStyle(.link)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("不使用 Cloak 隔离账号，直接在系统默认浏览器打开 Microsoft 登录页")
            }
            .padding(20)

            Divider()

            HStack(spacing: 10) {
                Button {
                    if CloakPickerIntegration.openPicker() {
                        errorMessage = nil
                        statusMessage = "Cloak Picker 已打开；创建账号后回到这里，列表会自动刷新。"
                    } else {
                        errorMessage = "未找到 /Applications/Cloak Picker.app"
                    }
                } label: {
                    Label("打开 Cloak Picker 新建账号", systemImage: "plus.app")
                }

                Spacer(minLength: 0)

                Text("\(accounts.count) 个可用账号")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button("取消", role: .cancel) {
                    dismiss()
                }

                Button("使用所选账号") {
                    guard let selectedAccountName,
                          let account = accounts.first(where: { $0.name == selectedAccountName }) else {
                        return
                    }
                    onSelect(account)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    selectedAccountName == nil
                        || !accounts.contains(where: { $0.name == selectedAccountName })
                )
            }
            .padding(16)
        }
        .frame(width: 660, height: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            reloadAccounts()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reloadAccounts()
        }
    }

    private func reloadAccounts() {
        do {
            let refreshedAccounts = try CloakPickerIntegration.listAccounts()
            accounts = refreshedAccounts
            errorMessage = nil
            statusMessage = refreshedAccounts.isEmpty
                ? "尚无可用账号；请先在 Cloak Picker 创建。"
                : "账号列表已刷新。"

            if let selectedAccountName,
               refreshedAccounts.contains(where: { $0.name == selectedAccountName }) {
                return
            }
            if let suggestedAccountName,
               let suggestedAccount = refreshedAccounts.first(where: {
                   $0.name.caseInsensitiveCompare(suggestedAccountName) == .orderedSame
               }) {
                selectedAccountName = suggestedAccount.name
            } else {
                selectedAccountName = nil
            }
        } catch {
            accounts = []
            selectedAccountName = nil
            errorMessage = error.localizedDescription
        }
    }
}

struct AccountManagerView: View {
    @EnvironmentObject private var model: MailViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var statusFilter: AccountManagerStatusFilter = .all
    @State private var showImport = false
    @State private var showDeleteConfirmation = false
    @State private var showCloakAccountPicker = false

    private var filteredAccounts: [MailAccountProfile] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return model.accounts.filter { account in
            let matchesSearch = query.isEmpty
                || account.displayName.lowercased().contains(query)
                || account.emailAddress.lowercased().contains(query)
            return matchesSearch && statusFilter.matches(account.healthStatus)
        }
    }

    private var selectedCount: Int {
        model.managedAccountSelection.intersection(Set(model.accounts.map(\.id))).count
    }

    private var credentialStorageSelection: Binding<CredentialStorageMode> {
        Binding(
            get: { model.credentialStorageMode },
            set: { model.setCredentialStorageMode($0) }
        )
    }

    private var reauthorizationAccountID: String? {
        guard selectedCount == 1,
              let id = model.managedAccountSelection.first,
              let account = model.accounts.first(where: { $0.id == id }),
              account.requiresMicrosoftInteractiveSignIn else {
            return nil
        }
        return id
    }

    private var suggestedCloakAccountName: String? {
        reauthorizationAccountID.flatMap(model.cloakAccountSuggestion(forManagedAccountID:))
    }

    private func reauthorize(
        using browser: MicrosoftSignInBrowser = MicrosoftAuthorizationOpenPolicy.primaryBrowser
    ) {
        let selectedBrowser = browser
        if selectedBrowser == .cloakPicker {
            showCloakAccountPicker = true
            return
        }
        guard let id = reauthorizationAccountID,
              model.reauthorizeManagedAccount(id: id, browser: selectedBrowser) else {
            return
        }
        dismiss()
    }

    private func reauthorize(using account: CloakPickerAccount) {
        guard let id = reauthorizationAccountID,
              model.reauthorizeManagedAccount(
                id: id,
                browser: .cloakPicker,
                cloakAccountName: account.name
              ) else {
            return
        }
        showCloakAccountPicker = false
        DispatchQueue.main.async {
            dismiss()
        }
    }

    private func reauthorizeUsingSystemDefaultBrowser() {
        guard let id = reauthorizationAccountID,
              model.reauthorizeManagedAccount(id: id, browser: .systemDefault) else {
            return
        }
        showCloakAccountPicker = false
        DispatchQueue.main.async {
            dismiss()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("账号管理")
                            .font(.title2.weight(.semibold))
                        Text("\(model.accounts.count) 个本机账号 · 选中 \(selectedCount) 个")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        showImport = true
                    } label: {
                        Label("导入 TXT", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    Button("完成") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }

                HStack(spacing: 10) {
                    TextField("搜索账号名称或邮箱", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 360)
                    Picker("状态", selection: $statusFilter) {
                        ForEach(AccountManagerStatusFilter.allCases) { filter in
                            Text(filter.label).tag(filter)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                    Button("选择可见") {
                        model.managedAccountSelection.formUnion(filteredAccounts.map(\.id))
                    }
                    .disabled(filteredAccounts.isEmpty || model.isAccountBatchRunning)
                    Button("取消选择") {
                        model.managedAccountSelection.removeAll()
                    }
                    .disabled(model.managedAccountSelection.isEmpty || model.isAccountBatchRunning)
                    Spacer()
                    if model.isCredentialStorageMigrating {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text("凭据存储")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("凭据存储", selection: credentialStorageSelection) {
                        ForEach(CredentialStorageMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                    .disabled(
                        model.isBusy
                            || model.isAccountBatchRunning
                            || model.isMicrosoftSignInActive
                            || model.isCredentialStorageMigrating
                    )
                    .help("默认使用权限为 0600 的本地文件；只有主动选择钥匙串时才使用 macOS 钥匙串。切换会一次迁移全部账号。")
                }
            }
            .padding(20)
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            Table(filteredAccounts, selection: $model.managedAccountSelection) {
                TableColumn("账号") { account in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.displayName)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        if account.emailAddress != account.displayName, !account.emailAddress.isEmpty {
                            Text(account.emailAddress)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .width(min: 190, ideal: 250)

                TableColumn("状态") { account in
                    AccountHealthBadge(status: account.healthStatus)
                }
                .width(min: 95, ideal: 110, max: 130)

                TableColumn("读取") { account in
                    Text(account.readPreference == .automatic
                         ? "自动 · \(account.readMode.label)"
                         : account.readPreference.label)
                        .foregroundStyle(.secondary)
                }
                .width(min: 90, ideal: 110, max: 130)

                TableColumn("邮件") { account in
                    Text(account.lastMessageCount.map(String.init) ?? "—")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .width(min: 55, ideal: 65, max: 75)

                TableColumn("上次检查") { account in
                    Text(account.lastCheckedAt?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .width(min: 125, ideal: 145)

                TableColumn("结果") { account in
                    Text(account.lastErrorSummary.isEmpty ? "—" : account.lastErrorSummary)
                        .foregroundStyle(account.lastErrorSummary.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                        .lineLimit(2)
                        .help(account.lastErrorSummary)
                }
                .width(min: 170, ideal: 260)
            }
            .overlay {
                if filteredAccounts.isEmpty {
                    ContentUnavailableView(
                        "没有匹配的账号",
                        systemImage: "person.crop.circle.badge.questionmark",
                        description: Text("调整搜索词或状态筛选。")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)

            Divider()

            VStack(spacing: 10) {
                if model.isAccountBatchRunning {
                    HStack(spacing: 12) {
                        ProgressView(
                            value: Double(model.accountBatchCompleted),
                            total: Double(max(1, model.accountBatchTotal))
                        )
                        .frame(maxWidth: 280)
                        Text("\(model.accountBatchPurpose?.label ?? "批量任务")：\(model.accountBatchCompleted) / \(model.accountBatchTotal)")
                            .font(.callout)
                            .monospacedDigit()
                        Spacer()
                        Button("取消") { model.cancelAccountBatch() }
                    }
                }
                if reauthorizationAccountID != nil && model.isBusy && !model.isAccountBatchRunning {
                    Label("当前读取完成后即可重新授权", systemImage: "hourglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 10) {
                    Button {
                        if let id = model.managedAccountSelection.first {
                            model.selectAccount(id: id)
                            dismiss()
                        }
                    } label: {
                        Label("打开所选账号", systemImage: "envelope.open")
                    }
                    .disabled(selectedCount != 1 || model.isAccountBatchRunning)

                    HStack(spacing: 4) {
                        Button {
                            reauthorize()
                        } label: {
                            Label(model.isBusy ? "读取中…" : "重新授权", systemImage: model.isBusy ? "hourglass" : "key.fill")
                        }
                        .acceptsFirstMouse()
                        .help("先选择 Cloak Picker 隔离账号，再重新登录 Microsoft")
                        Menu {
                            ForEach(MicrosoftAuthorizationOpenPolicy.fallbackBrowsers) { browser in
                                Button {
                                    reauthorize(using: browser)
                                } label: {
                                    Label("改用\(browser.label)", systemImage: browser.systemImage)
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .acceptsFirstMouse()
                        .accessibilityLabel("备用授权打开方式")
                        .help("主按钮固定打开 Cloak Picker 账号选择器；这里可改用系统默认浏览器")
                        .background(
                            Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1)
                        )
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(reauthorizationAccountID == nil || model.isBusy || model.isAccountBatchRunning)

                    Button {
                        model.validateManagedAccounts(ids: model.managedAccountSelection)
                    } label: {
                        Label("批量验证", systemImage: "checkmark.shield")
                    }
                    .disabled(selectedCount == 0 || model.isAccountBatchRunning)

                    Button {
                        model.fetchManagedAccounts(ids: model.managedAccountSelection)
                    } label: {
                        Label("批量取件", systemImage: "tray.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedCount == 0 || model.isAccountBatchRunning)

                    Spacer()

                    Button {
                        model.exportManagedAccounts(ids: model.managedAccountSelection)
                    } label: {
                        Label("导出凭据…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(selectedCount == 0 || model.isAccountBatchRunning)

                    Button(role: .destructive) {
                        showDeleteConfirmation = true
                    } label: {
                        Label("删除本机记录", systemImage: "trash")
                    }
                    .disabled(selectedCount == 0 || model.isAccountBatchRunning)
                }
                Text("验证与取件只读取邮件；删除仅移除本机记录，不会修改服务器邮件或 Microsoft 账号。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(
            minWidth: 980,
            idealWidth: 1_160,
            maxWidth: 1_400,
            minHeight: 650,
            idealHeight: 760,
            maxHeight: 900
        )
        .onAppear {
            if model.managedAccountSelection.isEmpty, !model.selectedAccountID.isEmpty {
                model.managedAccountSelection = [model.selectedAccountID]
            }
        }
        .sheet(isPresented: $showImport) {
            AccountImportView()
                .environmentObject(model)
        }
        .sheet(isPresented: $showCloakAccountPicker) {
            CloakPickerAccountSelectionView(
                suggestedAccountName: suggestedCloakAccountName,
                onSelect: reauthorize(using:),
                onUseSystemDefaultBrowser: reauthorizeUsingSystemDefaultBrowser
            )
        }
        .alert("删除本机账号记录？", isPresented: $showDeleteConfirmation) {
            Button("取消", role: .cancel) {}
            Button("删除 \(selectedCount) 个", role: .destructive) {
                do {
                    try model.deleteManagedAccounts(ids: model.managedAccountSelection)
                } catch {
                    model.errorMessage = error.localizedDescription
                }
            }
        } message: {
            Text("会删除所选账号在本机的配置与当前凭据存储记录；不会删除服务器邮件，也不会注销 Microsoft 账号。")
        }
    }
}

struct AccountImportView: View {
    @EnvironmentObject private var model: MailViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var preview = AccountImportPreview(rows: [])
    @State private var sourceDescription = "尚未读取文件或剪贴板"
    @State private var updateExisting = false
    @State private var showFileImporter = false
    @State private var importError: String?

    private var importableCount: Int {
        preview.newCount + (updateExisting ? preview.existingCount : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("批量导入账号")
                            .font(.title2.weight(.semibold))
                        Text("格式：邮箱----密码----client_id----refresh_token（兼容邮箱后八横线）")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("取消") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }

                HStack(spacing: 10) {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("选择 TXT 文件", systemImage: "doc.text")
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        readClipboard()
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                    }
                    Text(sourceDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }

                Text("密码和 Token 不会显示在预览中；确认后存入\(model.credentialStorageMode.label)。文件上限 2 MB、最多 2,000 条记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)

            HStack(spacing: 8) {
                ImportSummaryBadge(title: "记录", value: preview.recordCount, color: .secondary)
                ImportSummaryBadge(title: "新增", value: preview.newCount, color: .green)
                ImportSummaryBadge(title: "已有", value: preview.existingCount, color: .blue)
                ImportSummaryBadge(title: "重复", value: preview.duplicateCount, color: .orange)
                ImportSummaryBadge(title: "无效", value: preview.invalidCount, color: .red)
                Spacer()
                Toggle("更新已有账号", isOn: $updateExisting)
                    .help("按邮箱匹配并替换已有账号的 Client ID、Refresh Token 与兼容导出密码")
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            Divider()

            Table(preview.rows) {
                TableColumn("行") { row in
                    Text(String(row.lineNumber))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .width(min: 45, ideal: 55, max: 65)
                TableColumn("邮箱") { row in
                    Text(row.emailAddress.isEmpty ? "—" : row.emailAddress)
                        .lineLimit(1)
                }
                .width(min: 240, ideal: 320)
                TableColumn("状态") { row in
                    AccountImportDispositionBadge(disposition: row.disposition)
                }
                .width(min: 105, ideal: 120, max: 135)
                TableColumn("说明") { row in
                    Text(row.reason)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .width(min: 220, ideal: 320)
            }
            .overlay {
                if preview.rows.isEmpty {
                    ContentUnavailableView(
                        "等待导入内容",
                        systemImage: "square.and.arrow.down",
                        description: Text("选择 TXT 文件，或从剪贴板粘贴四段格式账号。")
                    )
                }
            }

            Divider()

            HStack {
                if let importError {
                    Label(importError, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                } else {
                    Text("将导入 \(importableCount) 个账号")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("确认导入 \(importableCount) 个") {
                    commitImport()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(importableCount == 0)
            }
            .padding(16)
        }
        .frame(minWidth: 820, minHeight: 600)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.plainText],
            allowsMultipleSelection: false
        ) { result in
            do {
                guard let url = try result.get().first else { return }
                try readFile(url)
            } catch {
                importError = "无法读取文件：\(error.localizedDescription)"
            }
        }
    }

    private func readClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            importError = "剪贴板中没有文本"
            return
        }
        analyze(text: text, source: "已读取剪贴板")
    }

    private func readFile(_ url: URL) throws {
        let isSecurityScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isSecurityScoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else {
            throw MailReaderError.config("请选择普通 TXT 文件")
        }
        guard let fileSize = values.fileSize,
              fileSize <= AccountImportParser.maximumInputBytes else {
            throw MailReaderError.config("TXT 文件超过 2 MB 限制")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= AccountImportParser.maximumInputBytes else {
            throw MailReaderError.config("TXT 文件超过 2 MB 限制")
        }
        guard let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16) else {
            throw MailReaderError.config("TXT 文件不是 UTF-8 或 UTF-16 文本")
        }
        analyze(text: text, source: "已读取 \(url.lastPathComponent)")
    }

    private func analyze(text: String, source: String) {
        preview = model.importPreview(text: text)
        sourceDescription = source
        importError = nil
    }

    private func commitImport() {
        do {
            let result = try model.commitAccountImport(preview: preview, updateExisting: updateExisting)
            guard result.addedCount > 0 || result.updatedCount > 0 else {
                importError = "没有可导入或更新的账号"
                return
            }
            dismiss()
        } catch {
            importError = "导入失败：\(error.localizedDescription)"
        }
    }
}

struct AccountHealthBadge: View {
    let status: AccountHealthStatus

    private var color: Color {
        switch status {
        case .healthy: return .green
        case .checking: return .blue
        case .unknown: return .secondary
        case .permissionMismatch: return .orange
        case .authorizationRequired, .expired, .invalid, .failed: return .red
        }
    }

    var body: some View {
        Label(status.label, systemImage: status == .checking ? "arrow.triangle.2.circlepath" : "circle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
    }
}

struct AccountImportDispositionBadge: View {
    let disposition: AccountImportDisposition

    private var color: Color {
        switch disposition {
        case .new: return .green
        case .existing: return .blue
        case .duplicate: return .orange
        case .invalid: return .red
        }
    }

    var body: some View {
        Text(disposition.label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.1), in: Capsule())
    }
}

struct ImportSummaryBadge: View {
    let title: String
    let value: Int
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            Text(String(value))
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(0.09), in: Capsule())
    }
}

struct SidebarSection<Content: View>: View {
    let title: String
    let systemImage: String
    let content: Content

    init(title: String, systemImage: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title)
                    .font(.callout.weight(.semibold))
            }
            content
        }
        .padding(14)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.88), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.25), lineWidth: 1)
        )
    }
}

struct SmartCredentialPasteAction: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                model.smartPasteCredentialAndLoadFromClipboard()
            } label: {
                HStack(spacing: 8) {
                    if model.isSmartCredentialPasteActive {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "doc.on.clipboard.fill")
                    }
                    Text(model.isSmartCredentialPasteActive ? "正在验证并读取..." : "粘贴整串并读取")
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .disabled(model.isBusy || model.isAccountBatchRunning || model.isMicrosoftSignInActive)
            .help("从剪贴板识别一个四段格式账号，验证成功后保存并读取邮件（⌘⇧V）")

            Text("自动识别“邮箱----密码----Client ID----Refresh Token”；先核对账号身份，成功后才保存，密码和 Token 不会显示。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AutomaticCredentialFields: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("认证方式", selection: $model.imapAuthenticationMode) {
                ForEach(IMAPAuthenticationMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            TextField(
                model.imapAuthenticationMode == .oauth2 ? "邮箱地址（可选）" : "邮箱地址",
                text: $model.emailAddress
            )
            .textFieldStyle(.roundedBorder)
            if model.imapAuthenticationMode == .oauth2 {
                MicrosoftAuthorizationStatusView()
                SecretField(
                    placeholder: "Refresh Token",
                    text: $model.refreshTokenInput,
                    isRevealed: $model.showRefreshToken,
                    revealHelp: "显示 Refresh Token",
                    hideHelp: "隐藏 Refresh Token"
                )
            } else {
                IMAPPasswordCredentialField()
            }
        }
    }
}

struct GraphCredentialFields: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("认证方式")
                Spacer(minLength: 0)
                Text(IMAPAuthenticationMode.oauth2.label)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }
            TextField("邮箱地址（授权后自动核对）", text: $model.emailAddress)
                .textFieldStyle(.roundedBorder)
            MicrosoftAuthorizationStatusView()
            SecretField(
                placeholder: "Refresh Token",
                text: $model.refreshTokenInput,
                isRevealed: $model.showRefreshToken,
                revealHelp: "显示 Refresh Token",
                hideHelp: "隐藏 Refresh Token"
            )
        }
    }
}

struct IMAPCredentialFields: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("认证方式", selection: $model.imapAuthenticationMode) {
                ForEach(IMAPAuthenticationMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            TextField("邮箱地址", text: $model.emailAddress)
                .textFieldStyle(.roundedBorder)
            if model.imapAuthenticationMode == .oauth2 {
                MicrosoftAuthorizationStatusView()
                SecretField(
                    placeholder: "Refresh Token",
                    text: $model.refreshTokenInput,
                    isRevealed: $model.showRefreshToken,
                    revealHelp: "显示 Refresh Token",
                    hideHelp: "隐藏 Refresh Token"
                )
            } else {
                IMAPPasswordCredentialField()
            }
        }
    }
}

struct MicrosoftAuthorizationStatusView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: model.requiresMicrosoftSignInBeforeSaving
                  ? "exclamationmark.circle.fill"
                  : "checkmark.circle.fill")
                .foregroundStyle(model.requiresMicrosoftSignInBeforeSaving ? Color.orange : Color.green)
            Text("Microsoft 授权：\(model.microsoftAuthorizationStatusLabel)")
                .font(.caption.weight(.medium))
            Spacer(minLength: 0)
            if model.requiresMicrosoftSignInBeforeSaving {
                Text("点击下方“授权 Microsoft”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct MicrosoftSignInFloatingPanelView: View {
    let prompt: MicrosoftSignInPrompt
    let copyCode: () -> Void
    let copyEmail: () -> Void
    let reopenPage: () -> Void
    let cancel: () -> Void
    @State private var copiedItem = MicrosoftSignInClipboardItem.verificationCode

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Microsoft 登录验证码", systemImage: "key.fill")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                Spacer(minLength: 0)
                Text(copiedItem.copiedStatusText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(prompt.userCode)
                .font(.system(size: 27, weight: .bold, design: .monospaced))
                .textSelection(.enabled)
                .privacySensitive()
                .accessibilityLabel("Microsoft 登录验证码")
                .accessibilityValue(prompt.userCode)
            Text("在 Microsoft 网页的“代码”框按 ⌘V，再点“下一步”。这不是邮箱密码。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if prompt.emailAddress != nil {
                    Button("复制邮箱") {
                        copyEmail()
                        copiedItem = .emailAddress
                    }
                    .acceptsFirstMouse()
                }
                Button("复制验证码") {
                    copyCode()
                    copiedItem = .verificationCode
                }
                .acceptsFirstMouse()
                Button(action: reopenPage) {
                    Label("重新打开网页", systemImage: "safari")
                        .fixedSize()
                }
                    .acceptsFirstMouse()
                Spacer(minLength: 0)
                Button("取消", role: .cancel, action: cancel)
                    .acceptsFirstMouse()
            }
            .buttonStyle(.bordered)
        }
        .padding(16)
        .frame(width: 470, height: 196, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
        )
    }
}

struct MicrosoftSignInProgressView: View {
    @EnvironmentObject private var model: MailViewModel
    @State private var copiedItem = MicrosoftSignInClipboardItem.verificationCode

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let prompt = model.microsoftSignInPrompt {
                Label("Microsoft \(copiedItem.copiedStatusText)", systemImage: "checkmark.shield.fill")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                Text(prompt.userCode)
                    .font(.system(size: 30, weight: .bold, design: .monospaced))
                    .textSelection(.enabled)
                    .privacySensitive()
                    .accessibilityLabel("Microsoft 登录验证码")
                    .accessibilityValue(prompt.userCode)
                Text("在已打开的 Microsoft 网页“代码”框中按 ⌘V，然后点“下一步”。这不是邮箱密码。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if prompt.emailAddress != nil {
                        Button("复制邮箱") {
                            model.copyMicrosoftSignInEmail()
                            copiedItem = .emailAddress
                        }
                        .acceptsFirstMouse()
                    }
                    Button("复制验证码") {
                        model.copyMicrosoftSignInCode()
                        copiedItem = .verificationCode
                    }
                    .acceptsFirstMouse()
                    Button {
                        model.reopenMicrosoftSignInPage()
                    } label: {
                        Label("重新打开网页", systemImage: "safari")
                            .fixedSize()
                    }
                        .acceptsFirstMouse()
                    Spacer(minLength: 0)
                    Button("取消", role: .cancel) { model.cancelMicrosoftSignIn() }
                        .acceptsFirstMouse()
                }
                .buttonStyle(.bordered)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("正在申请 Microsoft 登录验证码…")
                            .font(.headline)
                        Text("只需点击一次，请稍候；验证码生成后会自动复制并打开网页。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("取消", role: .cancel) { model.cancelMicrosoftSignIn() }
                        .buttonStyle(.bordered)
                        .acceptsFirstMouse()
                }
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 18, y: 6)
        .onChange(of: model.microsoftSignInPrompt?.userCode) { _, newCode in
            if newCode != nil {
                copiedItem = .verificationCode
            }
        }
    }
}

struct IMAPPasswordCredentialField: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        if model.passwordAuthenticationBlocked {
            VStack(alignment: .leading, spacing: 4) {
                Label(
                    "Microsoft 邮箱不支持账号密码登录",
                    systemImage: "exclamationmark.shield.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                Text("点击“保存并验证”后，将通过 Microsoft 网页完成授权。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            SecretField(
                placeholder: "邮箱密码 / 应用专用密码",
                text: $model.imapPassword,
                isRevealed: $model.showIMAPPassword,
                revealHelp: "显示 IMAP 密码",
                hideHelp: "隐藏 IMAP 密码"
            )
        }
    }
}

struct SecretField: View {
    let placeholder: String
    @Binding var text: String
    @Binding var isRevealed: Bool
    let revealHelp: String
    let hideHelp: String

    var body: some View {
        HStack(spacing: 6) {
            if isRevealed {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.roundedBorder)
            } else {
                SecureField(placeholder, text: $text)
                    .textFieldStyle(.roundedBorder)
            }
            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help(isRevealed ? hideHelp : revealHelp)
        }
    }
}

private struct FirstMouseHostingView<Content: View>: NSViewRepresentable {
    final class HostingView: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }
    }

    let content: Content

    func makeNSView(context: Context) -> HostingView {
        HostingView(rootView: content)
    }

    func updateNSView(_ nsView: HostingView, context: Context) {
        nsView.rootView = content
    }
}

private extension View {
    func acceptsFirstMouse() -> some View {
        FirstMouseHostingView(content: self)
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

struct DashboardHeaderView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "envelope.open.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("收件箱")
                    .font(.headline)
                Text(model.selectedAccountDisplay)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                model.loadMessages()
            } label: {
                HStack(spacing: 8) {
                    if model.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .bold))
                    }
                    Text(model.isBusy ? "正在刷新" : "刷新邮件")
                        .fontWeight(.semibold)
                }
                .frame(minWidth: 104, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(model.isBusy)
            .help("立即刷新当前账号的邮件")
            .acceptsFirstMouse()
        }
        .padding(12)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.96), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.25), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.035), radius: 8, y: 2)
    }
}

struct ErrorBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .foregroundStyle(.red)
                .font(.callout)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.red.opacity(0.22), lineWidth: 1)
        )
    }
}

struct MailEmptyState: View {
    let title: String
    let message: String
    let systemImage: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 58, height: 58)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .padding(28)
    }
}

struct MessageListView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        ZStack {
            Color(nsColor: .textBackgroundColor)
            if model.messages.isEmpty {
                MailEmptyState(
                    title: "还没有邮件",
                    message: "配置账号后点击左侧“读取邮件列表”，或使用右上角“刷新”。",
                    systemImage: "tray"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(model.messages) { message in
                            MessageRow(
                                message: message,
                                isSelected: model.selectedMessageID == message.id,
                                isUnread: model.isUnread(message)
                            )
                            .onTapGesture {
                                model.selectMessage(id: message.id)
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct MessageRow: View {
    let message: MailMessage
    let isSelected: Bool
    let isUnread: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(isUnread ? Color.accentColor : Color.secondary.opacity(0.25))
                .frame(width: 7, height: 7)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 6) {
                Text(message.subject)
                    .font(isUnread ? .callout.weight(.semibold) : .callout)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(message.senderText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(message.receivedUTC8Text)
                        .monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !message.previewText.isEmpty {
                    Text(message.previewText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.12)
                        : isHovering
                            ? Color(nsColor: .controlBackgroundColor).opacity(0.70)
                            : Color.clear
                )
        )
        .overlay(alignment: .leading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: 3)
                    .padding(.vertical, 8)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isSelected ? Color.accentColor.opacity(0.28) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering in
            isHovering = hovering
        }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .animation(.easeOut(duration: 0.12), value: isSelected)
    }
}

struct MessageDetailView: View {
    @EnvironmentObject private var model: MailViewModel

    var body: some View {
        Group {
            if let message = model.selectedMessage {
                VStack(spacing: 0) {
                    detailHeader(for: message)
                    Divider()
                    detailBody(for: message)
                }
                .background(Color(nsColor: .textBackgroundColor))
            } else {
                MailEmptyState(
                    title: "选择一封邮件",
                    message: "读取或刷新邮件后，在左侧选择一封查看详情。",
                    systemImage: "envelope.open"
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func detailHeader(for message: MailMessage) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "envelope.open")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text(message.subject)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Chip(text: model.readStatusText(for: message), color: model.isUnread(message) ? .blue : .secondary)
                    Text(message.receivedUTC8Text)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Label(message.senderText, systemImage: "person.crop.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            if !message.webLink.isEmpty {
                Button {
                    model.openSelectedInOutlook()
                } label: {
                    Label("Outlook", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(18)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.94))
    }

    @ViewBuilder
    private func detailBody(for message: MailMessage) -> some View {
        if !message.bodyHTML.isEmpty {
            SafeHTMLMailView(html: message.bodyHTML)
                .id(message.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            plainTextBody(for: message)
        }
    }

    private func plainTextBody(for message: MailMessage) -> some View {
        let displayedBody = message.body.isEmpty ? MailMIME.compactText(message.bodyPreview, limit: 600) : message.body
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label("邮件内容", systemImage: "doc.text")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(displayedBody.isEmpty ? "没有正文内容。勾选“读取完整正文”后重新读取可查看详情正文。" : displayedBody)
                    .font(.body)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color(nsColor: .separatorColor).opacity(0.25), lineWidth: 1)
                    )
            }
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(22)
        }
    }
}

struct SafeHTMLMailView: NSViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = NSColor.textBackgroundColor
        webView.allowsMagnification = true
        load(html, in: webView, coordinator: context.coordinator)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.loadedHTML != html else {
            return
        }
        load(html, in: webView, coordinator: context.coordinator)
    }

    private func load(_ html: String, in webView: WKWebView, coordinator: Coordinator) {
        coordinator.loadedHTML = html
        let document = """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <style>
            :root { color-scheme: light dark; }
            html, body { margin: 0; padding: 0; background: #ffffff; color: #202124; }
            body {
              padding: 24px;
              overflow-wrap: anywhere;
              font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif;
              line-height: 1.55;
            }
            img { max-width: 100% !important; height: auto !important; }
            img:not([src]), img[src=""] { display: none !important; }
            table { max-width: 100% !important; }
            a { color: #0969da; }
            blockquote {
              margin: 16px 0;
              padding: 10px 14px;
              border-left: 3px solid #8c8c8c;
              background: rgba(127, 127, 127, 0.08);
            }
            @media (prefers-color-scheme: dark) {
              html, body { background: #1c1c1e; color: #f2f2f7; }
              a { color: #6cb6ff; }
            }
          </style>
        </head>
        <body>\(html)</body>
        </html>
        """
        webView.loadHTMLString(document, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedHTML = ""

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.navigationType == .linkActivated,
                  let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            let allowedSchemes = ["http", "https", "mailto"]
            if let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}

struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(color.opacity(0.18), lineWidth: 1)
            )
    }
}

func showAboutPanel() {
    let credits = NSAttributedString(
        string: """
        \(thirdPartyDisclaimer)

        本工具仅在本机读取用户已授权的邮箱。
        """,
        attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
    )

    NSApplication.shared.orderFrontStandardAboutPanel(options: [
        .applicationName: appName,
        .credits: credits
    ])
}
