import Foundation

/// 「我的列表」：用户从解析页加入的抖音作品，持久化为 JSON，供竖屏页离线/绕过推荐流限制继续刷。
public final class FeedListStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var cached: [DouyinItem]

    public init(fileURL: URL = SupportPaths.feedListFile()) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
            let items = try? JSONDecoder().decode([DouyinItem].self, from: data)
        {
            cached = items
        } else {
            cached = []
        }
    }

    public var items: [DouyinItem] {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    /// 加入列表（按 aweme id 去重；已存在则替换为最新解析结果并移到最前）。
    @discardableResult
    public func add(_ item: DouyinItem) -> [DouyinItem] {
        lock.lock()
        defer { lock.unlock() }
        cached.removeAll { $0.id == item.id }
        cached.insert(item.with(playURL: nil), at: 0)
        persistLocked()
        return cached
    }

    @discardableResult
    public func remove(id: String) -> [DouyinItem] {
        lock.lock()
        defer { lock.unlock() }
        cached.removeAll { $0.id == id }
        persistLocked()
        return cached
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        cached.removeAll()
        persistLocked()
    }

    private func persistLocked() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(cached) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
