import SwiftUI

@main
struct MailHubApp: App {
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                // 从「文件」App 分享 TXT/XLSX 进来时触发
                .onOpenURL { url in
                    store.importFile(from: url)
                }
        }
    }
}
