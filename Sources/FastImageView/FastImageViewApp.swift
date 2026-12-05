import AppKit
import SwiftUI
import FastImageViewCore

@main
struct FastImageViewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = BrowserModel.live()
    @State private var updates = UpdateCoordinator.live()
    @AppStorage(AppearancePreference.defaultsKey) private var appearance = AppearancePreference.system.rawValue
    @AppStorage(UpdatePreferences.autoCheckKey) private var autoCheckUpdates = true

    /// system 返回 nil，窗口跟随系统外观。
    private var preferredScheme: ColorScheme? {
        switch AppearancePreference(rawValue: appearance) {
        case .light: return .light
        case .dark: return .dark
        default: return nil
        }
    }

    init() {
        // `swift run` 启动的是裸可执行文件，没有 app bundle。
        // AppKit 因此不会把它变成前台应用，窗口也不会显示。
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
        }
    }

    private var updatePanelPresented: Binding<Bool> {
        Binding(
            get: { updates.isPresented },
            set: { if !$0 { updates.dismiss() } }
        )
    }

    private var canShare: Bool {
        guard model.mode == .grid || model.mode == .viewer else { return false }
        return model.catalog.selectedFile != nil
    }

    /// 启动 3 秒后检查一次，避免与首屏扫描、解码抢资源。
    private func runAutomaticUpdateCheck() async {
        let enabled = autoCheckUpdates
        do {
            try await Task.sleep(for: .seconds(3))
        } catch {
            return
        }
        await updates.checkAutomatically(enabled: enabled)
    }

    var body: some Scene {
        Window("FastImageView", id: "browser") {
            ContentView(model: model)
                .environment(\.appTheme, AppTheme())
                .background(SingleWindow())
                .background(AppearanceApplier(scheme: preferredScheme))
                .sheet(isPresented: updatePanelPresented) {
                    UpdatePanel(updates: updates)
                }
                .task { await runAutomaticUpdateCheck() }
                .onAppear { appDelegate.attach(model) }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开文件夹") { chooseFolder(model) }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .newItem) {
                Button("搜索文件名") {
                    NotificationCenter.default.post(name: .focusSearchRequested, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(model.mode == .noFolder)
                Menu("打开最近") {
                    ForEach(model.recentFolders, id: \.path) { url in
                        Button(url.lastPathComponent) { model.open(folder: url) }
                    }
                }
                .disabled(model.recentFolders.isEmpty)
            }
            CommandGroup(after: .undoRedo) {
                Button("撤销移到废纸篓") {
                    NotificationCenter.default.post(name: .undoTrashRequested, object: nil)
                }
                .disabled(!model.canUndo)
            }
            CommandGroup(after: .pasteboard) {
                Button("拷贝图片") {
                    NotificationCenter.default.post(name: .copyImageRequested, object: nil)
                }
                .disabled(model.catalog.selectedFile == nil)
                Button("拷贝路径") {
                    NotificationCenter.default.post(name: .copyPathsRequested, object: nil)
                }
                .disabled(model.catalog.selectedFile == nil)
            }
            CommandGroup(after: .importExport) {
                Button("分享…") {
                    NotificationCenter.default.post(name: .shareRequested, object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!canShare)
            }
            // 文件菜单里原来的「关闭」组用「返回主页」替代。
            CommandGroup(replacing: .saveItem) {
                Button("返回主页") {
                    model.returnHome()
                }
                .disabled(model.mode == .noFolder)
            }
            CommandGroup(after: .toolbar) {
                Button("放大") {
                    if model.mode == .compare {
                        model.zoomCompare(by: ZoomMath.step, screenLongEdge: screenLongEdge())
                    } else {
                        model.zoom(by: ZoomMath.step, screenLongEdge: screenLongEdge())
                    }
                }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(model.mode != .viewer && model.mode != .compare)
                Button("缩小") {
                    if model.mode == .compare {
                        model.zoomCompare(by: 1 / ZoomMath.step, screenLongEdge: screenLongEdge())
                    } else {
                        model.zoom(by: 1 / ZoomMath.step, screenLongEdge: screenLongEdge())
                    }
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(model.mode != .viewer && model.mode != .compare)
                Button("适合窗口") {
                    if model.mode == .compare {
                        model.setCompareFit(.fit, screenLongEdge: screenLongEdge())
                    } else {
                        model.setFit(.fit, screenLongEdge: screenLongEdge())
                    }
                }
                .disabled(model.mode != .viewer && model.mode != .compare)
                Button("实际像素") {
                    if model.mode == .compare {
                        model.setCompareFit(.actual, screenLongEdge: screenLongEdge())
                    } else {
                        model.setFit(.actual, screenLongEdge: screenLongEdge())
                    }
                }
                .disabled(model.mode != .viewer && model.mode != .compare)
                Picker("主题", selection: $appearance) {
                    Text("跟随系统").tag(AppearancePreference.system.rawValue)
                    Text("浅色").tag(AppearancePreference.light.rawValue)
                    Text("深色").tag(AppearancePreference.dark.rawValue)
                }
            }
            CommandGroup(replacing: .appInfo) {
                Button("关于 FastImageView") { showAbout() }
                Divider()
                Button("检查更新…") {
                    Task { await updates.checkUpdates(manual: true) }
                }
                .disabled(updates.isBusy)
            }
            CommandGroup(replacing: .help) {
                Button("键盘快捷键…") { showShortcutsHelp() }
            }
        }

        Settings {
            Form {
                Picker("主题", selection: $appearance) {
                    Text("跟随系统").tag(AppearancePreference.system.rawValue)
                    Text("浅色").tag(AppearancePreference.light.rawValue)
                    Text("深色").tag(AppearancePreference.dark.rawValue)
                }
                .pickerStyle(.segmented)
                Divider()
                Toggle("自动检查更新", isOn: $autoCheckUpdates)
            }
            .padding()
            .frame(width: 320)
        }
    }
}

/// 把外观偏好应用到整个 App。直接设置 `NSApp.appearance`，让工具栏等 AppKit
/// 托管视图立即跟随；只用 `preferredColorScheme` 时工具栏要等窗口重新激活才刷新。
private struct AppearanceApplier: NSViewRepresentable {
    let scheme: ColorScheme?

    func makeNSView(context: Context) -> NSView {
        apply()
        return NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        apply()
    }

    private func apply() {
        let appearance: NSAppearance?
        switch scheme {
        case .light:
            appearance = NSAppearance(named: .aqua)
        case .dark:
            appearance = NSAppearance(named: .darkAqua)
        default:
            appearance = nil
        }
        if NSApp.appearance !== appearance {
            NSApp.appearance = appearance
        }
        for window in NSApp.windows where window.appearance !== appearance {
            window.appearance = appearance
        }
    }
}

private struct SingleWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SingleWindowView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class SingleWindowView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.tabbingMode = .disallowed
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: BrowserModel?
    private var pendingFile: URL?
    private var didRestoreSession = false

    func attach(_ model: BrowserModel) {
        self.model = model
        if let file = pendingFile {
            pendingFile = nil
            didRestoreSession = true
            model.openImageFile(file, screenLongEdge: screenLongEdge())
        } else if !didRestoreSession {
            didRestoreSession = true
            model.restoreLastSession(screenLongEdge: screenLongEdge())
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let file = urls.first else { return }
        if let model {
            model.openImageFile(file, screenLongEdge: screenLongEdge())
        } else {
            pendingFile = file
        }
    }

    /// 退出前把 debounce 中的磁盘索引刷出去，避免丢最后一批缓存记录。
    func applicationWillTerminate(_ notification: Notification) {
        model?.saveSession()
        model?.flushCaches()
    }
}

extension Notification.Name {
    static let undoTrashRequested = Notification.Name("FastImageView.undoTrashRequested")
    static let copyImageRequested = Notification.Name("FastImageView.copyImageRequested")
    static let copyPathsRequested = Notification.Name("FastImageView.copyPathsRequested")
    static let shareRequested = Notification.Name("FastImageView.shareRequested")
    static let focusSearchRequested = Notification.Name("FastImageView.focusSearchRequested")
    static let toggleCaptureInfoRequested = Notification.Name("FastImageView.toggleCaptureInfoRequested")
}

@MainActor
func showShortcutsHelp() {
    let shortcuts: [(keys: String, action: String)] = [
        ("⌘O", "打开文件夹"),
        ("← →", "上一张 / 下一张"),
        ("↑ ↓", "在网格中按行移动"),
        ("⌘F", "搜索文件名"),
        ("空格", "打开 / 关闭大图"),
        ("1–5", "设置分级"),
        ("⇧1–⇧5", "切换分级筛选（仅网格）"),
        ("P", "对比选中的 2–3 张图片"),
        ("I", "显示 / 隐藏图片信息"),
        ("⌘+ / ⌘−", "放大 / 缩小"),
        ("⌘滚轮 / 捏合", "连续缩放"),
        ("拖拽", "放大后平移"),
        ("⌘点击 / ⇧点击", "多选"),
        ("Return", "打开大图"),
        ("Delete / ⌘⌫", "移到废纸篓"),
        ("⌘C", "拷贝图片"),
        ("⌘⇧S", "分享"),
        ("⌘Z", "撤销移到废纸篓"),
        ("Esc", "回到网格"),
    ]

    let keyFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    // 按键列宽度取内容最宽者，保证两列对齐。
    let keyColumnWidth = shortcuts.reduce(CGFloat(0)) { width, shortcut in
        let size = (shortcut.keys as NSString).size(withAttributes: [.font: keyFont])
        return max(width, ceil(size.width))
    } + 8

    let rows = shortcuts.map { shortcut -> NSStackView in
        let keyLabel = NSTextField(labelWithString: shortcut.keys)
        keyLabel.font = keyFont
        keyLabel.textColor = .labelColor
        keyLabel.alignment = .right
        keyLabel.widthAnchor.constraint(equalToConstant: keyColumnWidth).isActive = true

        let actionLabel = NSTextField(labelWithString: shortcut.action)
        actionLabel.font = .systemFont(ofSize: 12)
        actionLabel.textColor = .secondaryLabelColor

        let row = NSStackView(views: [keyLabel, actionLabel])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 12
        return row
    }

    let grid = NSStackView(views: rows)
    grid.orientation = .vertical
    grid.alignment = .leading
    grid.spacing = 6
    grid.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
    grid.setFrameSize(grid.fittingSize)

    let alert = NSAlert()
    alert.messageText = "键盘快捷键"
    alert.accessoryView = grid
    alert.addButton(withTitle: "好")
    alert.runModal()
}

@MainActor
func showAbout() {
    let downloadURL = URL(string: "https://github.com/hcz017/FastImageView/releases")!
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"

    let alert = NSAlert()
    alert.messageText = "FastImageView"
    alert.icon = NSApplication.shared.applicationIconImage
    alert.informativeText = """
    一款专注快速打开与切换的 macOS 看图工具。

    • 缩略图网格浏览，双击或空格秒开大图，方向键连续切图
    • 支持 JPG、PNG、HEIC、GIF、TIFF、WebP 及主流相机原片（读取内嵌预览）
    • 1–5 设置分级，⇧1–⇧5 按分级筛选，⌘F 按文件名搜索，工具栏可按文件名或拍摄时间升序、降序排序
    • 选中 2–3 张图片按 P 进入同步对比
    • Delete / ⌘⌫ 移到废纸篓，⌘Z 撤销
    • 大图按 I 查看拍摄信息，⌘滚轮或捏合连续缩放

    版本 \(version)
    """

    // 弹窗中的下载链接：用无边框按钮呈现，点击后打开浏览器。
    let linkTarget = URLButtonTarget(url: downloadURL)
    let linkButton = NSButton(title: "打开发布下载页面", target: linkTarget, action: #selector(URLButtonTarget.openURL))
    linkButton.bezelStyle = .inline
    linkButton.isBordered = false
    linkButton.attributedTitle = NSAttributedString(
        string: downloadURL.absoluteString,
        attributes: [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
        ]
    )

    let linkRow = NSStackView(views: [linkButton])
    linkRow.orientation = .vertical
    linkRow.alignment = .leading
    // NSAlert 没有直接设置宽度的属性，宽度由正文与附件视图共同撑开；
    // 给附件视图一个固定宽度，即可把整个弹窗放宽，正文也随之少换行。
    linkRow.setFrameSize(NSSize(width: 460, height: linkRow.fittingSize.height))
    alert.accessoryView = linkRow

    alert.addButton(withTitle: "好")
    alert.runModal()
}

/// 为弹窗里的链接按钮提供 target/action（NSButton 的 target 不会强引用）。
private final class URLButtonTarget: NSObject {
    private let url: URL

    init(url: URL) {
        self.url = url
    }

    @objc func openURL() {
        NSWorkspace.shared.open(url)
    }
}

@MainActor
func chooseFolder(_ model: BrowserModel) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "打开"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    model.open(folder: url)
}
