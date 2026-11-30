import AppKit

/// 调用系统分享面板（AirDrop、邮件、信息等）。
@MainActor
enum Sharing {
    /// 面板只弱引用 delegate，必须自己强引用住 picker，否则刚弹出就释放。
    private static var activePicker: NSSharingServicePicker?

    /// 用文件 URL 分享，由系统决定可用的分享方式。
    static func present(urls: [URL]) {
        let existing = urls
            .map(\.standardizedFileURL)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }

        // 从菜单项触发时菜单还在跟踪，等这一轮事件处理完再弹面板。
        DispatchQueue.main.async {
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
                  let view = window.contentView
            else { return }
            let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let anchor = NSRect(x: point.x, y: point.y, width: 1, height: 1)
            let picker = NSSharingServicePicker(items: existing)
            activePicker = picker
            picker.show(relativeTo: anchor, of: view, preferredEdge: .minY)
        }
    }
}
