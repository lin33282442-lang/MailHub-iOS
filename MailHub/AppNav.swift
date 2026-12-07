import SwiftUI
import UIKit

/// 兼容容器：iOS 16+ 走 NavigationStack，iOS 15（iPhone 6s 这类最高只能到 15.8 的机器）
/// 退回 NavigationView。直接把 NavigationStack 写死会让 15 上根本装不上。
struct AppNav<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        Group {
            if #available(iOS 16.0, *) {
                NavigationStack { content }
            } else {
                NavigationView { content }
                    .navigationViewStyle(StackNavigationViewStyle())
            }
        }
    }
}

extension View {
    /// iOS 16 有 scrollDismissesKeyboard；iOS 15 没有这个 API，
    /// 用「拖拽结束时收键盘」顶上，效果接近。
    @ViewBuilder
    func dismissKeyboardOnScroll() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.immediately)
        } else {
            self.simultaneousGesture(
                DragGesture(minimumDistance: 12).onEnded { _ in
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                    to: nil, from: nil, for: nil)
                }
            )
        }
    }
}
