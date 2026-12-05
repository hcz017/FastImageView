import AppKit
import SwiftUI
import FastImageViewCore

@MainActor
final class GIFClip: ObservableObject {
    @Published private(set) var url: URL?
    @Published private(set) var frames: [CGImage] = []
    @Published private(set) var delays: [Double] = []

    func clear() {
        url = nil
        frames = []
        delays = []
    }

    func load(url: URL, maxPixelSize: Int) {
        self.url = url
        frames = []
        delays = []
        Task.detached(priority: .userInitiated) {
            let decoded = GIFDecoder.decode(url: url, maxPixelSize: maxPixelSize)
            await MainActor.run {
                guard self.url == url else { return }
                self.frames = decoded?.frames ?? []
                self.delays = decoded?.delays ?? []
            }
        }
    }
}

enum SearchFieldFinder {
    static func find(in window: NSWindow) -> NSTextField? {
        var root: NSView? = window.contentView
        while let parent = root?.superview { root = parent }
        return root.flatMap(searchField(in:))
    }

    private static func searchField(in view: NSView) -> NSTextField? {
        if let field = view as? NSSearchField { return field }
        if let field = view as? NSTextField {
            let placeholder = field.placeholderString ?? field.placeholderAttributedString?.string ?? ""
            if placeholder.contains("搜索") { return field }
        }
        for subview in view.subviews {
            if let found = searchField(in: subview) { return found }
        }
        return nil
    }

    /// 常驻最大宽度约束的标识，便于在系统重建视图后找到它。
    private static let maxWidthConstraintIdentifier = "local.FastImageView.searchFieldMaxWidth"

    /// 把工具栏搜索框收成给定宽度。系统会在聚焦时用 preferred，空间够时再拉到上限约束。
    ///
    /// `NSSearchToolbarItem` 在窗口尺寸变化、进入/退出全屏、聚焦等时机，会把它自己的宽度约束
    /// 重置回系统默认值（最宽 325）。只逐个修改系统约束，会在重置后失效，表现为搜索框突然变长。
    /// 因此这里额外挂一条常驻的「最大宽度」约束：它不依赖系统的约束实例，窗口怎么变都能兜住上限。
    static func applyWidth(preferred: CGFloat, maximum: CGFloat, in window: NSWindow) {
        guard let item = window.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first else { return }
        if item.preferredWidthForSearchField != preferred {
            item.preferredWidthForSearchField = preferred
        }
        guard let itemView = item.searchField.superview else { return }

        var changed = false

        // 1. 维护我们自己的常驻上限约束。
        if let existing = itemView.constraints.first(where: { $0.identifier == maxWidthConstraintIdentifier }) {
            if existing.constant != maximum {
                existing.constant = maximum
                changed = true
            }
            if !existing.isActive {
                existing.isActive = true
                changed = true
            }
        } else {
            let constraint = itemView.widthAnchor.constraint(lessThanOrEqualToConstant: maximum)
            constraint.identifier = maxWidthConstraintIdentifier
            constraint.priority = .required
            constraint.isActive = true
            changed = true
        }

        // 2. 顺手把系统自带的宽度上限也收一收，避免常驻约束安装前的那一帧被撑长。
        for constraint in itemView.constraints
        where constraint.identifier != maxWidthConstraintIdentifier
            && constraint.firstItem as? NSView === itemView
            && constraint.firstAttribute == .width {
            switch constraint.relation {
            case .lessThanOrEqual, .equal:
                if constraint.constant > maximum {
                    constraint.constant = maximum
                    changed = true
                }
            case .greaterThanOrEqual:
                // 下限由系统控制，不去动它，避免与偏好宽度冲突。
                break
            @unknown default:
                break
            }
        }

        if changed {
            window.layoutIfNeeded()
        }
    }
}

/// 网格出现后把搜索框收短，并在窗口尺寸/全屏状态变化时重新套上，避免系统把宽度设回去。
struct SearchFieldWidthSetter: NSViewRepresentable {
    var preferredWidth: CGFloat
    var maximumWidth: CGFloat

    func makeNSView(context: Context) -> NSView {
        let view = SearchFieldWidthAnchor()
        view.preferredWidth = preferredWidth
        view.maximumWidth = maximumWidth
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? SearchFieldWidthAnchor else { return }
        view.preferredWidth = preferredWidth
        view.maximumWidth = maximumWidth
        view.scheduleApply()
    }
}

private final class SearchFieldWidthAnchor: NSView {
    var preferredWidth: CGFloat = 0
    var maximumWidth: CGFloat = 0
    private var observers: [NSObjectProtocol] = []

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeObservers()
        guard let window else { return }

        let center = NotificationCenter.default
        let windowEvents: [Notification.Name] = [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.willEnterFullScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification,
            NSWindow.didExitFullScreenNotification
        ]
        // 全屏切换的动画开始前后同步套一次，避免动画过程中先看到被系统撑长的搜索框。
        let immediateEvents: Set<Notification.Name> = [
            NSWindow.willEnterFullScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification,
            NSWindow.didExitFullScreenNotification
        ]
        for name in windowEvents {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                guard let self else { return }
                if immediateEvents.contains(name) {
                    self.apply()
                }
                self.scheduleApply()
            })
        }
        // 工具栏重建（如切换模式、进入/退出全屏）会换一个新的 searchField 视图，
        // 常驻约束随之丢失，需要重新安装。
        if let toolbar = window.toolbar {
            for name in [NSToolbar.willAddItemNotification, NSToolbar.didRemoveItemNotification] {
                observers.append(center.addObserver(forName: name, object: toolbar, queue: .main) { [weak self] _ in
                    self?.scheduleApply()
                })
            }
        }

        // 先同步装一次，尺寸变化时再异步补两轮，压住系统在布局末尾的重置。
        apply()
        scheduleApply()
    }

    /// 连续两轮异步应用：系统的工具栏布局可能在本轮 runloop 之后才完成，
    /// 只跑一次会落在系统重置之前，搜索框就会先变长再缩回。
    func scheduleApply() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.apply()
            DispatchQueue.main.async { [weak self] in
                self?.apply()
            }
        }
    }

    private func apply() {
        guard let window else { return }
        SearchFieldFinder.applyWidth(preferred: preferredWidth, maximum: maximumWidth, in: window)
    }

    private func removeObservers() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    deinit {
        removeObservers()
    }
}
