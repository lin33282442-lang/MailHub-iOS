import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// 用系统 UIDocumentPickerViewController 选择 TXT / CSV / XLSX 文件。
/// 比 SwiftUI 的 .fileImporter 在 iOS 16 上更可靠（避免与多个 .sheet 叠加时冲突）。
/// 支持单选（老界面）与多选（资料页一次选邮箱/接码/邮编三个文件）。
struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onPickMany: (([URL]) -> Void)?
    let onDone: () -> Void

    init(onPick: @escaping (URL) -> Void, onDone: @escaping () -> Void) {
        self.onPick = onPick
        self.onPickMany = nil
        self.onDone = onDone
    }

    init(onPickMany: @escaping ([URL]) -> Void, onDone: @escaping () -> Void) {
        self.onPick = { _ in }
        self.onPickMany = onPickMany
        self.onDone = onDone
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        var types: [UTType] = [.plainText, .commaSeparatedText, .data]
        if let xlsx = UTType(filenameExtension: "xlsx") { types.append(xlsx) }
        if let xls = UTType(filenameExtension: "xls") { types.append(xls) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = onPickMany != nil
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onPickMany: onPickMany, onDone: onDone)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        let onPickMany: (([URL]) -> Void)?
        let onDone: () -> Void

        init(onPick: @escaping (URL) -> Void,
             onPickMany: (([URL]) -> Void)?,
             onDone: @escaping () -> Void) {
            self.onPick = onPick
            self.onPickMany = onPickMany
            self.onDone = onDone
        }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            if let many = onPickMany {
                many(urls)
            } else if let url = urls.first {
                onPick(url)
            }
            onDone()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onDone()
        }
    }
}
