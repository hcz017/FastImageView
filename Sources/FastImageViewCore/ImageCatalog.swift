import Foundation

public enum SelectionGesture: Equatable, Sendable {
    case only
    case toggle
    case extend
}

public struct ImageCatalog: Equatable, Sendable {
    public var files: [ImageFile] {
        didSet { rebuildFilterIfNeeded() }
    }
    public var keyword: String {
        didSet { rebuildFilterIfNeeded() }
    }
    public var selectedFormats: Set<ImageFormat> {
        didSet { rebuildFilterIfNeeded() }
    }
    /// 文件 URL → 分级（1...5），由 BrowserModel 同步。
    public var ratings: [URL: Int] {
        didSet { rebuildFilterIfNeeded() }
    }
    public var selectedRatings: Set<Int> {
        didSet { rebuildFilterIfNeeded() }
    }
    public var includesUnrated: Bool {
        didSet { rebuildFilterIfNeeded() }
    }
    public var selectionID: URL?
    public var selectionIDs: Set<URL>
    public var selectionAnchor: URL?
    public private(set) var sort: ImageSort
    public private(set) var sortDirection: ImageSortDirection
    /// 已读到的拍摄时间。没有条目表示还没读到，或这张图没有拍摄时间。
    public var captureDates: [URL: Date]

    /// 当前筛选结果。随输入变化重建，避免每次访问都重新过滤整个目录。
    public private(set) var filtered: [ImageFile]
    /// 可见文件 URL → 在 `filtered` 中的下标。
    private var indexByURL: [URL: Int]
    /// 批量修改筛选输入时，暂缓重建，最后统一刷新一次。
    private var isBatchUpdating = false

    public init() {
        files = []
        keyword = ""
        selectedFormats = []
        ratings = [:]
        selectedRatings = []
        includesUnrated = false
        selectionID = nil
        selectionIDs = []
        selectionAnchor = nil
        sort = .filename
        sortDirection = .ascending
        captureDates = [:]
        filtered = []
        indexByURL = [:]
        rebuildFilter()
    }

    public mutating func setSort(_ sort: ImageSort) {
        guard self.sort != sort else { return }
        self.sort = sort
        reorder()
    }

    public mutating func setSortDirection(_ direction: ImageSortDirection) {
        guard sortDirection != direction else { return }
        sortDirection = direction
        reorder()
    }

    public mutating func mergeCaptureDates(_ dates: [URL: Date]) {
        mergeCaptureDates(dates, reorder: true)
    }

    /// - Parameter reorder: 分批回写时可传 `false`，由调用方在合适时机统一重排。
    public mutating func mergeCaptureDates(_ dates: [URL: Date], reorder: Bool) {
        var changed = false
        for (url, date) in dates where captureDates[url] != date {
            captureDates[url] = date
            changed = true
        }
        if changed, reorder, sort == .captureTime {
            self.reorder()
        }
    }

    public mutating func reorderByCaptureTimeIfNeeded() {
        guard sort == .captureTime else { return }
        reorder()
    }

    public mutating func clearCaptureDates() {
        captureDates = [:]
    }

    public var hasRatingFilter: Bool {
        !selectedRatings.isEmpty || includesUnrated
    }

    public var availableFormats: [ImageFormat] {
        let present = Set(files.map(\.format))
        return ImageFormat.allCases.filter { present.contains($0) }
    }

    public var selectedFile: ImageFile? {
        guard let selectionID, let index = indexByURL[selectionID] else { return nil }
        return filtered[index]
    }

    public var deletionTargets: [ImageFile] {
        let ids = activeSelectionIDs
        return filtered.filter { ids.contains($0.url) }
    }

    private var activeSelectionIDs: Set<URL> {
        if !selectionIDs.isEmpty { return selectionIDs }
        if let selectionID { return [selectionID] }
        return []
    }

    /// 对比模式快照：按网格显示顺序取当前选中项，最多 `limit` 张。
    public func compareSelection(limit: Int = 3) -> [ImageFile] {
        let ids = activeSelectionIDs
        return Array(filtered.filter { ids.contains($0.url) }.prefix(max(0, limit)))
    }

    // MARK: 可见项索引

    public func index(of url: URL) -> Int? {
        indexByURL[url]
    }

    /// 当前可见序列中相对 `url` 偏移 `offset` 的文件；越界返回 nil。
    public func neighbor(of url: URL, offset: Int) -> ImageFile? {
        guard let index = indexByURL[url] else { return nil }
        let target = index + offset
        guard filtered.indices.contains(target) else { return nil }
        return filtered[target]
    }

    public var visibleCount: Int { filtered.count }

    /// 只移动当前图，保留多选集合，供对比模式单击进入单图。
    public mutating func focus(url: URL) {
        selectionID = url
    }

    /// - Parameter alreadySorted: `files` 已按文件名升序（扫描器直接产出），可省掉一次重排。
    public mutating func refresh(with files: [ImageFile], renamedSelection: URL? = nil, alreadySorted: Bool = false) {
        let previousID = selectionID
        let previousIDs = selectionIDs
        let previousAnchor = selectionAnchor
        let previousItems = filtered
        let previousIndex = previousID.flatMap { id in previousItems.firstIndex { $0.url == id } }
        isBatchUpdating = true
        self.files = files
        if !alreadySorted || sort != .filename || sortDirection != .ascending {
            reorder()
        }
        isBatchUpdating = false
        rebuildFilter()
        let surviving = Set(files.map(\.url))
        if let previousID, surviving.contains(previousID) {
            selectionID = previousID
            if !previousIDs.isEmpty {
                selectionIDs = previousIDs.intersection(surviving)
            }
            clampSelection()
            return
        }
        if let renamedSelection, surviving.contains(renamedSelection) {
            selectionID = renamedSelection
            if !previousIDs.isEmpty {
                var ids = previousIDs.intersection(surviving)
                if let previousID { ids.remove(previousID) }
                ids.insert(renamedSelection)
                selectionIDs = ids
                selectionAnchor = previousAnchor == previousID ? renamedSelection : previousAnchor
            }
            clampSelection()
            return
        }
        let items = filtered
        if items.isEmpty {
            selectionID = nil
            selectionIDs = []
            selectionAnchor = nil
        } else if let previousIndex, previousIndex < items.count {
            selectionID = items[previousIndex].url
            selectionIDs = [items[previousIndex].url]
            selectionAnchor = selectionID
        } else {
            selectionID = items[items.count - 1].url
            selectionIDs = selectionID.map { [$0] } ?? []
            selectionAnchor = selectionID
        }
    }

    /// - Parameter alreadySorted: `files` 已按文件名升序（扫描器直接产出），可省掉一次重排。
    public mutating func replaceFiles(
        _ files: [ImageFile],
        ratings: [URL: Int]? = nil,
        alreadySorted: Bool = false
    ) {
        isBatchUpdating = true
        self.files = files
        if !alreadySorted || sort != .filename || sortDirection != .ascending {
            reorder()
        }
        if let ratings {
            self.ratings = ratings
        }
        keyword = ""
        selectedFormats = []
        selectedRatings = []
        includesUnrated = false
        isBatchUpdating = false
        rebuildFilter()
        selectionID = filtered.first?.url
        selectionIDs = selectionID.map { [$0] } ?? []
        selectionAnchor = selectionID
    }

    public mutating func clampSelection() {
        selectionIDs = selectionIDs.filter { indexByURL[$0] != nil }
        if let selectionID, indexByURL[selectionID] != nil { return }
        // 直接按索引取可见选中项里最靠前的一张，不再线性扫描 filtered。
        if let next = selectionIDs.compactMap({ indexByURL[$0] }).min() {
            selectionID = filtered[next].url
        } else if let first = filtered.first?.url {
            selectionID = first
        } else {
            selectionID = nil
            selectionIDs = []
            selectionAnchor = nil
        }
    }

    public mutating func applySelection(url: URL, gesture: SelectionGesture) {
        guard let endIndex = indexByURL[url] else { return }
        switch gesture {
        case .only:
            selectionIDs = [url]
            selectionID = url
            selectionAnchor = url
        case .toggle:
            var ids = activeSelectionIDs
            if ids.contains(url) {
                ids.remove(url)
                selectionIDs = ids
                if ids.isEmpty {
                    selectionID = nil
                    selectionAnchor = nil
                } else if !(selectionID.map(ids.contains) ?? false) {
                    selectionID = filtered.last(where: { ids.contains($0.url) })?.url
                    if selectionAnchor == nil || !(selectionAnchor.map(ids.contains) ?? false) {
                        selectionAnchor = selectionID
                    }
                }
            } else {
                ids.insert(url)
                selectionIDs = ids
                selectionID = url
                if selectionAnchor == nil { selectionAnchor = url }
            }
        case .extend:
            let anchor = selectionAnchor ?? selectionID ?? url
            guard let startIndex = indexByURL[anchor] else {
                applySelection(url: url, gesture: .only)
                return
            }
            let slice = filtered[min(startIndex, endIndex)...max(startIndex, endIndex)]
            selectionIDs = Set(slice.map(\.url))
            selectionID = url
            selectionAnchor = anchor
        }
    }

    public mutating func moveSelection(by delta: Int) {
        guard let selectionID, let index = indexByURL[selectionID] else { return }
        let next = index + delta
        guard filtered.indices.contains(next) else { return }
        selectOnly(filtered[next].url)
    }

    public mutating func moveSelection(byRows rows: Int, columns: Int) {
        guard let selectionID, let index = indexByURL[selectionID] else { return }
        let next = GridLayout.rowIndex(from: index, count: filtered.count, columns: columns, deltaRows: rows)
        guard next != index else { return }
        selectOnly(filtered[next].url)
    }

    private mutating func selectOnly(_ url: URL) {
        selectionID = url
        selectionIDs = [url]
        selectionAnchor = url
    }

    @discardableResult
    public mutating func removeSelected() -> [ImageFile] {
        remove(urls: activeSelectionIDs)
    }

    @discardableResult
    public mutating func remove(urls: Set<URL>) -> [ImageFile] {
        // 可见下标记在索引里，避免为每个待删文件扫描一遍 filtered。
        let indexes = urls.compactMap { indexByURL[$0] }.sorted()
        guard let last = indexes.last else { return [] }
        let removed = indexes.map { filtered[$0] }
        files.removeAll { urls.contains($0.url) }
        let remaining = filtered
        if remaining.isEmpty {
            selectionID = nil
            selectionIDs = []
            selectionAnchor = nil
        } else {
            let following = last + 1 - indexes.count
            let next = remaining.indices.contains(following) ? remaining[following].url : remaining[remaining.count - 1].url
            selectionID = next
            selectionIDs = [next]
            selectionAnchor = next
        }
        return removed
    }

    public mutating func restore(_ file: ImageFile) {
        restore([file])
    }

    public mutating func restore(_ incoming: [ImageFile]) {
        guard !incoming.isEmpty else { return }
        let previous = selectionID
        isBatchUpdating = true
        files.append(contentsOf: incoming)
        reorder()
        isBatchUpdating = false
        rebuildFilter()
        let visible = incoming.filter { indexByURL[$0.url] != nil }
        if !visible.isEmpty {
            selectionIDs = Set(visible.map(\.url))
            selectionID = visible.last?.url
            selectionAnchor = visible.first?.url
        } else if let previous, indexByURL[previous] != nil {
            selectionID = previous
        } else {
            selectionID = filtered.first?.url
            selectionIDs = selectionID.map { [$0] } ?? []
            selectionAnchor = selectionID
        }
    }

    private mutating func reorder() {
        files = ImageOrdering.sorted(files, by: sort, direction: sortDirection, captureDates: captureDates)
    }

    private mutating func rebuildFilterIfNeeded() {
        guard !isBatchUpdating else { return }
        rebuildFilter()
    }

    private mutating func rebuildFilter() {
        filtered = files.filter { file in
            let keywordOK = keyword.isEmpty || file.filename.localizedCaseInsensitiveContains(keyword)
            let formatOK = selectedFormats.isEmpty || selectedFormats.contains(file.format)
            let ratingOK: Bool
            if selectedRatings.isEmpty && !includesUnrated {
                ratingOK = true
            } else {
                let level = ratings[file.url]
                ratingOK = (level.map(selectedRatings.contains) ?? false)
                    || (includesUnrated && level == nil)
            }
            return keywordOK && formatOK && ratingOK
        }
        indexByURL = [:]
        indexByURL.reserveCapacity(filtered.count)
        for (offset, file) in filtered.enumerated() {
            indexByURL[file.url] = offset
        }
    }
}
