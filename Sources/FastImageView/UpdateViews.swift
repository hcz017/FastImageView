import AppKit
import SwiftUI
import FastImageViewCore

/// 检查、下载与安装更新的面板。
struct UpdatePanel: View {
    @Environment(\.appTheme) private var theme
    @Bindable var updates: UpdateCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacingLG) {
            Text(title)
                .font(.title3.weight(.semibold))
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            actions
        }
        .padding(theme.spacingXL)
        .frame(
            width: theme.updatePanelWidth,
            height: theme.updatePanelHeight,
            alignment: .topLeading
        )
        .interactiveDismissDisabled(updates.isBusy)
        .background(UpdateSheetWindowConfigurator())
    }

    private var title: String {
        switch updates.status {
        case .available(let release):
            return "发现新版本 \(release.version.description)"
        case .upToDate:
            return "已是最新版本"
        case .failed:
            return "无法检查更新"
        case .idle, .checking, .downloading, .installing:
            return "软件更新"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch updates.status {
        case .checking:
            statusRow(text: "正在检查更新…")
        case .upToDate(let current):
            Label("已是最新版本（\(current)）", systemImage: "checkmark.circle")
                .imageScale(.large)
        case .available(let release):
            VStack(alignment: .leading, spacing: theme.spacingSM) {
                Text("当前版本 \(updates.currentVersion.description)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(release.notes.isEmpty ? "该版本没有提供更新说明。" : release.notes)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .downloading:
            statusRow(text: "正在下载…")
        case .installing:
            statusRow(text: "正在重启安装…")
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .imageScale(.large)
        case .idle:
            EmptyView()
        }
    }

    private func statusRow(text: String) -> some View {
        HStack(spacing: theme.spacingSM) {
            ProgressView()
                .controlSize(.small)
            Text(text)
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: theme.spacingSM) {
            switch updates.status {
            case .available(let release):
                Button("查看发布页") {
                    NSWorkspace.shared.open(release.htmlURL)
                }
                Spacer()
                Button("稍后") {
                    updates.dismiss()
                }
                Button("下载并安装") {
                    Task { await updates.downloadAndInstall() }
                }
                .keyboardShortcut(.defaultAction)
            case .downloading:
                Spacer()
                Button("取消") {
                    updates.cancelDownload()
                }
            case .installing:
                EmptyView()
            case .failed:
                Spacer()
                Button("重试") {
                    Task { await updates.checkUpdates(manual: true) }
                }
                Button("好") {
                    updates.dismiss()
                }
                .keyboardShortcut(.defaultAction)
            case .upToDate:
                Spacer()
                Button("好") {
                    updates.dismiss()
                }
                .keyboardShortcut(.defaultAction)
            case .idle, .checking:
                Spacer()
            }
        }
    }
}

/// 更新面板是模态 sheet，AppKit 默认会阻止应用退出。
/// 安装更新需要退出当前进程，这里把 sheet 所在窗口的退出限制关掉。
private struct UpdateSheetWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowReader() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowReader: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.preventsApplicationTerminationWhenModal = false
        }
    }
}
