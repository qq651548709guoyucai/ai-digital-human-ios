import SwiftUI
import UniformTypeIdentifiers

/// 系统原生文件选择器封装。
///
/// SwiftUI 自带的 `.fileImporter` 在真机上存在「点选文件后不回调、选择器不关闭」的问题，
/// 尤其是文件位于「我的 iPhone」下的 App 目录时更容易复现。
/// 这里直接用 `UIDocumentPickerViewController` 并开启 `asCopy`：
/// 选中后系统会把文件复制到 App 的临时目录，读到的是真实副本，不受跨 App 沙盒授权影响。
struct AudioPicker: UIViewControllerRepresentable {
    /// 选中文件后的回调，URL 已经是可读的本地副本。
    var onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // 音频 + 常见视频容器 + 兜底 item，避免文件被判成 mp4 家族后变灰或点不动
        let types: [UTType] = [.audio, .movie, .mpeg4Movie, .mp3, .item]
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        vc.allowsMultipleSelection = false
        vc.shouldShowFileExtensions = true
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {}
    }
}
