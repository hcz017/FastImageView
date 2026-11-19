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

    /// 把工具栏搜索框收成给定宽度。系统会在聚焦时用 preferred，空间够时再拉到上限约束。
    static func applyWidth(preferred: CGFloat, maximum: CGFloat, in window: NSWindow) {
        guard let item = window.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first else { return }
        if item.preferredWidthForSearchField != preferred {
            item.preferredWidthForSearchField = preferred
        }
        guard let itemView = item.searchField.superview else { return }
        var changed = false
        for constraint in itemView.constraints where constraint.firstAttribute == .width
            && constraint.relation == .lessThanOrEqual
            && constraint.constant > maximum {
            constraint.constant = maximum
            changed = true
        }
        if changed {
            window.layoutIfNeeded()
        }
    }
}

/// 网格出现后把搜索框收短，并在窗口尺寸变化时重新套上，避免系统把宽度设回去。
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
    private var resizeObserver: NSObjectProtocol?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
            self.resizeObserver = nil
        }
        guard let window else { return }
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleApply()
        }
        scheduleApply()
    }

    func scheduleApply() {
        DispatchQueue.main.async { [weak self] in
            self?.apply()
        }
    }

    private func apply() {
        guard let window else { return }
        SearchFieldFinder.applyWidth(preferred: preferredWidth, maximum: maximumWidth, in: window)
    }

    deinit {
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
        }
    }
}
