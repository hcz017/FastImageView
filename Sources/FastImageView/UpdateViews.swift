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
