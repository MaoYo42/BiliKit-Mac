import AppKit
import BiliMediaTools
import Combine
import SwiftUI

enum DownloadPlatform: String, Sendable {
    case bilibili, douyin
}

/// 「解析下载」页的 ViewModel：链接识别、解析结果、画质/分P选择与多任务下载管理。
@MainActor
final class DownloadViewModel: ObservableObject {
    enum ParseState: Equatable {
        case idle, parsing, done
        case failed(String)
    }

    enum ParsedMedia: Equatable {
        case bili(BiliVideoInfo, BiliPlayInfo)
        case douyin(DouyinItem)
    }

    enum RetrySpec {
        case bili(video: BiliVideoInfo, page: BiliPage, quality: Int?)
        case douyin(item: DouyinItem)
    }

    struct TaskItem: Identifiable {
        enum State: Equatable { case running, done, failed, cancelled }
        let id = UUID()
        let platform: DownloadPlatform
        let title: String
        let subtitle: String
        var state: State = .running
        var progress: Double = 0
        var stage: String = "准备中"
        var receivedBytes: Int64 = 0
        var totalBytes: Int64?
        var outputURLs: [URL] = []
        var errorText: String?
    }

    var input = "" { willSet { objectWillChange.send() } }
    var parseState: ParseState = .idle { willSet { objectWillChange.send() } }
    var parsed: ParsedMedia? { willSet { objectWillChange.send() } }
    var selectedPageIndex = 0 { willSet { objectWillChange.send() } }
    var selectedQuality: Int? { willSet { objectWillChange.send() } }
    var loadingPlayInfo = false { willSet { objectWillChange.send() } }
    var tasks: [TaskItem] = [] { willSet { objectWillChange.send() } }
    var loggedIn = false { willSet { objectWillChange.send() } }
    var accountName: String? { willSet { objectWillChange.send() } }
    var toast: String? { willSet { objectWillChange.send() } }

    private weak var app: ToolsModel?
    private var parseTask: Task<Void, Never>?
    private var downloadTasks: [UUID: Task<Void, Never>] = [:]
    private var specs: [UUID: RetrySpec] = [:]
    private var toastTask: Task<Void, Never>?
    private var didConfigure = false

    func configure(_ app: ToolsModel) {
        guard !didConfigure else { return }
        didConfigure = true
        self.app = app
        Task { @MainActor in
            if let account = await app.bili.refreshAccount() {
                loggedIn = true
                accountName = account.name
            } else {
                loggedIn = false
                accountName = nil
            }
        }
    }

    func refreshAccount() {
        guard let app else { return }
        Task { @MainActor in
            if let account = await app.bili.refreshAccount() {
                loggedIn = true
                accountName = account.name
            } else {
                loggedIn = false
                accountName = nil
            }
        }
    }

    // MARK: - 链接识别与解析

    static func detectPlatform(_ text: String) -> DownloadPlatform? {
        if LinkParser.douyinID(from: text) != nil { return .douyin }
        if LinkParser.bvid(from: text) != nil || LinkParser.aid(from: text) != nil {
            return .bilibili
        }
        if let url = LinkParser.firstURL(in: text) {
            if LinkParser.isDouyinShortLink(url) || LinkParser.isDouyinHost(url) { return .douyin }
            if LinkParser.isBilibiliShortLink(url) || LinkParser.isBilibiliHost(url) {
                return .bilibili
            }
        }
        return nil
    }

    func pasteFromClipboard() {
        if let text = NSPasteboard.general.string(forType: .string),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            input = text
            parse()
        } else {
            showToast("剪贴板里没有文本")
        }
    }

    func parse(text: String? = nil) {
        guard let app else { return }
        if let text { input = text }
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        parseTask?.cancel()
        parsed = nil
        parseState = .parsing
        let platform = Self.detectPlatform(raw)
        parseTask = Task { @MainActor [weak self] in
            do {
                switch platform {
                case .bilibili:
                    let info = try await app.bili.resolveInput(raw)
                    let firstPage = info.pages[0]
                    let play = try await app.bili.fetchPlayInfo(bvid: info.bvid, cid: firstPage.cid)
                    guard let self, !Task.isCancelled else { return }
                    self.parsed = .bili(info, play)
                    self.selectedPageIndex = 0
                    self.selectedQuality =
                        BiliDownloader.pickVideoStream(
                            from: play.videoStreams,
                            preferredQuality: nil
                        )?.id
                    self.parseState = .done
                case .douyin:
                    let item = try await app.douyin.resolveInput(raw)
                    guard let self, !Task.isCancelled else { return }
                    self.parsed = .douyin(item)
                    self.parseState = .done
                case .none:
                    self?.parseState = .failed(
                        "没有识别到抖音或哔哩哔哩链接。支持 BV 号、av 号、b23.tv 短链、douyin.com 视频链接以及抖音分享文本。"
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.parseState = .failed(error.localizedDescription)
            }
        }
    }

    func selectPage(_ index: Int) {
        guard case .bili(let info, _) = parsed, info.pages.indices.contains(index) else { return }
        selectedPageIndex = index
        guard let app else { return }
        loadingPlayInfo = true
        let page = info.pages[index]
        Task { @MainActor [weak self] in
            defer { self?.loadingPlayInfo = false }
            do {
                let play = try await app.bili.fetchPlayInfo(bvid: info.bvid, cid: page.cid)
                guard let self, self.selectedPageIndex == index else { return }
                self.parsed = .bili(info, play)
                self.selectedQuality =
                    BiliDownloader.pickVideoStream(from: play.videoStreams, preferredQuality: nil)?
                    .id
            } catch {
                guard let self else { return }
                self.showToast("切换分P失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 下载

    func startDownload() {
        guard let parsed else { return }
        switch parsed {
        case .bili(let info, let play):
            let page = info.pages[min(selectedPageIndex, info.pages.count - 1)]
            let quality = selectedQuality
            let qualityName =
                play.qualities.first { $0.id == quality }?.name
                ?? BiliParser.qualityName(quality ?? 0)
            let title =
                info.pages.count > 1 ? "\(info.title) · P\(page.page) \(page.part)" : info.title
            let subtitle =
                "\(info.ownerName) · \(qualityName)"
                + (info.pages.count > 1 ? " · \(durationText(page.duration))" : "")
            let spec = RetrySpec.bili(video: info, page: page, quality: quality)
            let task = TaskItem(platform: .bilibili, title: title, subtitle: subtitle)
            tasks.insert(task, at: 0)
            specs[task.id] = spec
            launch(taskID: task.id, spec: spec)
        case .douyin(let item):
            let spec = RetrySpec.douyin(item: item)
            let title = item.desc.isEmpty ? item.authorName : item.desc
            let subtitle =
                "\(item.authorName) · "
                + (item.isImagePost ? "图文 \(item.imageURLs.count) 张" : "视频 \(item.durationText)")
            let task = TaskItem(platform: .douyin, title: title, subtitle: subtitle)
            tasks.insert(task, at: 0)
            specs[task.id] = spec
            launch(taskID: task.id, spec: spec)
        }
    }

    private func launch(taskID: UUID, spec: RetrySpec) {
        guard let app else { return }
        let bili = app.bili
        let douyin = app.douyin
        let outputDirectory = app.outputDirectory
        downloadTasks[taskID]?.cancel()
        let vmRef: DownloadViewModel? = self
        downloadTasks[taskID] = Task.detached(priority: .userInitiated) {
            let update: @Sendable (MediaProgress) -> Void = { progress in
                Task { @MainActor in
                    vmRef?.apply(progress: progress, to: taskID)
                }
            }
            do {
                let urls: [URL]
                switch spec {
                case .bili(let video, let page, let quality):
                    guard FFmpeg.isAvailable else { throw FFmpegError.notFound }
                    urls = [
                        try await BiliDownloader.download(
                            client: bili,
                            video: video,
                            page: page,
                            preferredQuality: quality,
                            outputDirectory: outputDirectory,
                            onProgress: update
                        )
                    ]
                case .douyin(let item):
                    urls = try await DouyinDownloader.download(
                        client: douyin,
                        item: item,
                        outputDirectory: outputDirectory,
                        onProgress: update
                    )
                }
                await MainActor.run { vmRef?.finish(taskID: taskID, urls: urls) }
            } catch is CancellationError {
                await MainActor.run { vmRef?.markCancelled(taskID: taskID) }
            } catch FileDownloadError.cancelled {
                await MainActor.run { vmRef?.markCancelled(taskID: taskID) }
            } catch {
                await MainActor.run {
                    vmRef?.markFailed(taskID: taskID, message: error.localizedDescription)
                }
            }
        }
    }

    private func apply(progress: MediaProgress, to taskID: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        tasks[index].progress = progress.fraction
        tasks[index].stage = progress.stage
        tasks[index].receivedBytes = progress.receivedBytes
        tasks[index].totalBytes = progress.totalBytes
    }

    private func finish(taskID: UUID, urls: [URL]) {
        downloadTasks[taskID] = nil
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        tasks[index].state = .done
        tasks[index].progress = 1
        tasks[index].stage = "已完成"
        tasks[index].outputURLs = urls
        let name = urls.first?.lastPathComponent ?? ""
        showToast(urls.count > 1 ? "已保存 \(urls.count) 张图片：\(name)" : "已保存：\(name)")
    }

    private func markFailed(taskID: UUID, message: String) {
        downloadTasks[taskID] = nil
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        tasks[index].state = .failed
        tasks[index].errorText = message
        tasks[index].stage = "失败"
    }

    private func markCancelled(taskID: UUID) {
        downloadTasks[taskID] = nil
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        tasks[index].state = .cancelled
        tasks[index].stage = "已取消"
    }

    func cancel(taskID: UUID) {
        downloadTasks[taskID]?.cancel()
    }

    func retry(taskID: UUID) {
        guard let spec = specs[taskID], let index = tasks.firstIndex(where: { $0.id == taskID })
        else { return }
        tasks[index].state = .running
        tasks[index].progress = 0
        tasks[index].stage = "准备中"
        tasks[index].receivedBytes = 0
        tasks[index].totalBytes = nil
        tasks[index].errorText = nil
        tasks[index].outputURLs = []
        launch(taskID: taskID, spec: spec)
    }

    func clearResult() {
        parseTask?.cancel()
        parsed = nil
        parseState = .idle
    }

    func clearFinished() {
        for task in tasks where task.state == .done || task.state == .cancelled {
            specs[task.id] = nil
        }
        tasks.removeAll { $0.state == .done || $0.state == .cancelled }
    }

    func remove(taskID: UUID) {
        downloadTasks[taskID]?.cancel()
        downloadTasks[taskID] = nil
        specs[taskID] = nil
        tasks.removeAll { $0.id == taskID }
    }

    // MARK: - 其他

    func addCurrentDouyinToFeedList() {
        guard let app, case .douyin(let item) = parsed else { return }
        app.feedStore.add(item)
        app.feedRevision &+= 1
        showToast("已加入「我的列表」，到「刷刷」页切换来源即可竖屏观看")
    }

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }
}
