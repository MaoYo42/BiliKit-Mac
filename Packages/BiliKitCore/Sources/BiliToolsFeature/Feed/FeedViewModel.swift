import AVFoundation
import AppKit
import BiliMediaTools
import Combine
import SwiftUI

/// 「刷刷」页的 ViewModel：推荐流加载、当前作品解析无水印地址、AVQueuePlayer + AVPlayerLooper 循环播放、预加载相邻视频。
@MainActor
final class FeedViewModel: ObservableObject {
    enum Source: String, CaseIterable, Identifiable {
        case recommend, list
        var id: String { rawValue }
        var title: String { self == .recommend ? "推荐" : "我的列表" }
    }

    enum LoadState: Equatable {
        case idle, loading, loaded
        case failed(String)
    }

    var source: Source = .recommend { willSet { objectWillChange.send() } }
    var items: [DouyinItem] = [] { willSet { objectWillChange.send() } }
    var currentItemID: String? { willSet { objectWillChange.send() } }
    var loadState: LoadState = .idle { willSet { objectWillChange.send() } }
    var listItems: [DouyinItem] = [] { willSet { objectWillChange.send() } }
    var isMuted = false { willSet { objectWillChange.send() } }
    var player: AVPlayer? { willSet { objectWillChange.send() } }
    var isPlaying = false { willSet { objectWillChange.send() } }
    var progress: Double = 0 { willSet { objectWillChange.send() } }
    var isBuffering = false { willSet { objectWillChange.send() } }
    var toastMessage: String? { willSet { objectWillChange.send() } }
    var pageError: String? { willSet { objectWillChange.send() } }
    var isLoadingMore = false { willSet { objectWillChange.send() } }

    private weak var app: ToolsModel?
    private var recommendItems: [DouyinItem] = []
    private var resolvedURLs: [String: URL] = [:]
    private var resolveTasks: [String: Task<URL?, Never>] = [:]
    private var playTask: Task<Void, Never>?
    private var feedTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var queuePlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var lastFeedFetch = Date.distantPast
    private var didActivate = false

    var currentItem: DouyinItem? { items.first { $0.id == currentItemID } }

    func configure(_ app: ToolsModel) {
        if self.app == nil {
            self.app = app
            listItems = app.feedStore.items
        }
    }

    func activate() {
        listItems = app?.feedStore.items ?? []
        guard !didActivate else { return }
        didActivate = true
        if source == .recommend, items.isEmpty { loadRecommend() }
    }

    func deactivate() {
        playTask?.cancel()
        feedTask?.cancel()
        teardownPlayer()
    }

    // MARK: - 推荐流

    func loadRecommend() {
        guard let app else { return }
        if case .loading = loadState { return }
        loadState = .loading
        feedTask?.cancel()
        feedTask = Task { @MainActor [weak self] in
            do {
                let fetched = try await app.douyin.fetchFeed()
                guard let self, !Task.isCancelled else { return }
                self.lastFeedFetch = Date()
                self.appendUnique(fetched)
                self.loadState = .loaded
                if self.currentItemID == nil, let first = self.items.first {
                    self.currentItemID = first.id
                    self.startPlayback(for: first)
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                if self.source != .recommend { return }
                if self.items.isEmpty {
                    self.loadState = .failed(error.localizedDescription)
                } else {
                    self.loadState = .loaded
                    self.showToast("推荐流暂时不可用，稍后再试")
                }
            }
        }
    }

    private func appendUnique(_ fetched: [DouyinItem]) {
        var existing = Set(items.map { $0.id })
        for item in fetched where !existing.contains(item.id) {
            existing.insert(item.id)
            // 推荐流里的 play_addr 直接请求会 403，播放时统一经分享页解析，这里丢弃
            items.append(item.with(playURL: nil))
        }
        if source == .recommend { recommendItems = items }
    }

    /// 快刷到列表尾部时后台补充一批推荐视频。
    func fetchMoreIfNeeded() {
        guard source == .recommend, loadState == .loaded, !isLoadingMore, let app else { return }
        guard let idx = items.firstIndex(where: { $0.id == currentItemID }) else { return }
        guard idx >= items.count - 3 else { return }
        guard Date().timeIntervalSince(lastFeedFetch) > 3 else { return }
        isLoadingMore = true
        Task { @MainActor [weak self] in
            defer { self?.isLoadingMore = false }
            do {
                let fetched = try await app.douyin.fetchFeed()
                guard let self else { return }
                self.lastFeedFetch = Date()
                if self.source == .recommend {
                    self.appendUnique(fetched)
                }
            } catch {
                self?.lastFeedFetch = Date()
            }
        }
    }

    // MARK: - 切换来源

    func switchSource(_ newSource: Source) {
        guard newSource != source else { return }
        teardownPlayer()
        pageError = nil
        source = newSource
        currentItemID = nil
        switch newSource {
        case .recommend:
            items = recommendItems
            loadState = items.isEmpty ? .idle : .loaded
            if let first = items.first {
                currentItemID = first.id
                startPlayback(for: first)
            } else {
                loadRecommend()
            }
        case .list:
            listItems = app?.feedStore.items ?? []
            items = listItems.map { $0.with(playURL: nil) }
            loadState = .loaded
            if let first = items.first {
                currentItemID = first.id
                startPlayback(for: first)
            }
        }
    }

    func refresh() {
        guard source == .recommend else {
            listItems = app?.feedStore.items ?? []
            switchSource(.recommend)
            return
        }
        feedTask?.cancel()
        teardownPlayer()
        recommendItems = []
        items = []
        currentItemID = nil
        loadState = .idle
        lastFeedFetch = .distantPast
        loadRecommend()
    }

    // MARK: - 滚动/翻页

    /// 滚动到某条视频（ScrollView 的 scrollPosition 回调）。
    func didScroll(to newID: String?) {
        guard let newID, newID != currentItemID, let item = items.first(where: { $0.id == newID })
        else { return }
        currentItemID = newID
        startPlayback(for: item)
        fetchMoreIfNeeded()
    }

    func goToOffset(_ delta: Int) {
        guard let idx = items.firstIndex(where: { $0.id == currentItemID }) else {
            if let first = items.first { didScroll(to: first.id) }
            return
        }
        let target = idx + delta
        guard items.indices.contains(target) else { return }
        let item = items[target]
        currentItemID = item.id
        startPlayback(for: item)
        fetchMoreIfNeeded()
    }

    // MARK: - 播放

    private func startPlayback(for item: DouyinItem) {
        playTask?.cancel()
        teardownPlayer()
        pageError = nil
        guard !item.isImagePost, let app else { return }
        isBuffering = true
        playTask = Task { @MainActor [weak self] in
            do {
                let url: URL
                if let cached = self?.resolvedURLs[item.id] {
                    url = cached
                } else {
                    let resolved = try await app.douyin.resolveShare(awemeID: item.id)
                    guard let play = resolved.playURL, let parsed = URL(string: play) else {
                        throw DouyinError.notFound
                    }
                    self?.resolvedURLs[item.id] = parsed
                    url = parsed
                }
                guard let self, !Task.isCancelled, self.currentItemID == item.id else { return }
                self.configurePlayer(url: url)
                self.preloadNeighbors(around: item.id)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.currentItemID == item.id else { return }
                self.isBuffering = false
                self.pageError = error.localizedDescription
            }
        }
    }

    private func configurePlayer(url: URL) {
        let template = AVPlayerItem(url: url)
        let queue = AVQueuePlayer()
        queue.automaticallyWaitsToMinimizeStalling = true
        queue.isMuted = isMuted
        let loop = AVPlayerLooper(player: queue, templateItem: template)
        queue.play()

        queuePlayer = queue
        looper = loop
        player = queue
        progress = 0
        isPlaying = true
        isBuffering = false

        timeObserver = queue.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, let qp = self.queuePlayer else { return }
                let duration = qp.currentItem?.duration.seconds ?? 0
                if duration.isFinite, duration > 0 {
                    self.progress = min(1, max(0, time.seconds / duration))
                }
            }
        }
        statusObservation = queue.observe(\.timeControlStatus, options: [.new]) {
            [weak self] observed, _ in
            Task { @MainActor in
                guard let self, self.queuePlayer === observed else { return }
                switch observed.timeControlStatus {
                case .playing:
                    self.isPlaying = true
                    self.isBuffering = false
                case .waitingToPlayAtSpecifiedRate:
                    self.isBuffering = true
                case .paused:
                    self.isPlaying = false
                @unknown default:
                    break
                }
            }
        }
    }

    private func teardownPlayer() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let observer = timeObserver, let queue = queuePlayer {
            queue.removeTimeObserver(observer)
        }
        timeObserver = nil
        queuePlayer?.pause()
        queuePlayer = nil
        looper = nil
        player = nil
        isPlaying = false
        isBuffering = false
        progress = 0
    }

    /// 提前解析后续两条的无水印地址，滑动时更快起播。
    private func preloadNeighbors(around id: String) {
        guard let app, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let neighborIDs = [idx + 1, idx + 2].compactMap {
            items.indices.contains($0) ? items[$0].id : nil
        }
        for nextID in neighborIDs where resolvedURLs[nextID] == nil && resolveTasks[nextID] == nil {
            guard let item = items.first(where: { $0.id == nextID }), !item.isImagePost else {
                continue
            }
            resolveTasks[nextID] = Task { @MainActor [weak self] in
                defer { self?.resolveTasks[nextID] = nil }
                guard let resolved = try? await app.douyin.resolveShare(awemeID: nextID),
                    let play = resolved.playURL, let url = URL(string: play)
                else { return nil }
                self?.resolvedURLs[nextID] = url
                return url
            }
        }
    }

    func togglePlayPause() {
        guard let queue = queuePlayer else { return }
        if queue.timeControlStatus == .paused {
            queue.play()
            isPlaying = true
        } else {
            queue.pause()
            isPlaying = false
        }
    }

    func toggleMute() {
        isMuted.toggle()
        queuePlayer?.isMuted = isMuted
        showToast(isMuted ? "已静音" : "已取消静音")
    }

    func retryCurrent() {
        guard let item = currentItem else { return }
        resolvedURLs[item.id] = nil
        startPlayback(for: item)
    }

    // MARK: - 列表操作与提示

    func addToMyList(_ item: DouyinItem) {
        guard let app else { return }
        listItems = app.feedStore.add(item)
        app.feedRevision &+= 1
        showToast("已加入「我的列表」")
    }

    func removeFromMyList(_ item: DouyinItem) {
        guard let app else { return }
        listItems = app.feedStore.remove(id: item.id)
        app.feedRevision &+= 1
        if source == .list {
            let wasCurrent = item.id == currentItemID
            items.removeAll { $0.id == item.id }
            showToast("已从「我的列表」移除")
            if wasCurrent {
                teardownPlayer()
                currentItemID = nil
                if let first = items.first {
                    currentItemID = first.id
                    startPlayback(for: first)
                }
            }
        }
    }

    func copyLink(for item: DouyinItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("https://www.douyin.com/video/\(item.id)", forType: .string)
        showToast("已复制作品链接")
    }

    func showToast(_ text: String) {
        toastMessage = text
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if !Task.isCancelled { self?.toastMessage = nil }
        }
    }
}
