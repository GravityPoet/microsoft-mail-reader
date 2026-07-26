import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

#if !MAIL_READER_LOGIC_TESTS
@main
struct NativeMailReaderApp: App {
    @StateObject private var model = MailViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 \(appName)") {
                    showAboutPanel()
                }
            }
            CommandGroup(after: .newItem) {
                Button("刷新邮件") { model.loadMessages() }
                    .keyboardShortcut("r", modifiers: [.command])
                Button("打开配置文件") { model.openConfigFolder() }
            }
        }
    }
}
#endif
