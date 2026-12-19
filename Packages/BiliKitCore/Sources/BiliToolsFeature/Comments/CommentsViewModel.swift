import AppKit
import BiliMediaTools
import Combine
import SwiftUI

/// 「评论图片」页的 ViewModel：解析视频 → 扫描评论区（主评论 + 楼中楼）→ 勾选 → 批量下载原图。
@MainActor
final class CommentsViewModel: ObservableObject {
    enum Phase: Equatable { case idle, resolving, scanning, done }

    enum Mode: Int, CaseIterable, Identifiable {
        case hot = 3
        case latest = 2
        var id: Int { rawValue }
        var title: String { self == .hot ? "热门" : "最新" }
    }

    var input = "" { willSet { objectWillChange.send() } }
    var video: BiliVideoInfo? { willSet { objectWillChange.send() } }
    var phase: Phase = .idle { willSet { objectWillChange.send() } }
    var mode: Mode = .hot { willSet { objectWillChange.send() } }
    var pagesToScan = 2 { willSet { objectWillChange.send() } }
    var pictures: [CommentPictureItem] = [] { willSet { objectWillChange.send() } }
    var selected: Set<String> = [] { willSet { objectWillChange.send() } }
    var commentsScanned = 0 { willSet { objectWillChange.send() } }
    var totalComments = 0 { willSet { objectWillChange.send() } }
    var scannedPages = 0 { willSet { objectWillChange.send() } }
    var reachEnd = false { willSet { objectWillChange.send() } }
    var errorText: String? { willSet { objectWillChange.send() } }
    var loggedIn = false { willSet { objectWillChange.send() } }
    var accountName: String? { willSet { objectWillChange.send() } }
    var isDownloading = false { willSet { objectWillChange.send() } }
    var downloadProgress: MediaProgress? { willSet { objectWillChange.send() } }
    var downloadedFiles: [URL] = [] { willSet { objectWillChange.send() } }
    var toast: String? { willSet { objectWillChange.send() } }

    private weak var app: ToolsModel?
    private var nextOffset = ""
    private var scanTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var didConfigure = false
    private var lastFolder: URL?

    var isBusy: Bool { phase == .scanning || phase == .resolving }
    var selectedCount: Int { selected.count }
    var allSelected: Bool { !pictures.isEmpty && pictures.allSatisfy { selected.contains($0.id) } }
    var selectedPictures: [CommentPictureItem] { pictures.filter { selected.contains($0.id) } }

    func configure(_ app: ToolsModel) {
        guard !didConfigure else { return }
        didConfigure = true
        self.app = app
        refreshAccount()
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

    // MARK: - 解析视频

    func pasteFromClipboard() {
        if let text = NSPasteboard.general.string(forType: .string),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            input = text
            resolve()
        } else {
            showToast("剪贴板里没有文本")
        }
    }

    func resolve(text: String? = nil) {
        guard let app else { return }
        if let text { input = text }
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        scanTask?.cancel()
        downloadTask?.cancel()
        video = nil
        pictures = []
        selected = []
        commentsScanned = 0
        totalComments = 0
        scannedPages = 0
        nextOffset = ""
        reachEnd = false
        errorText = nil
        downloadedFiles = []
        lastFolder = nil
        isDownloading = false
        downloadProgress = nil
        phase = .resolving
        scanTask = Task { @MainActor [weak self] in
            do {
                let info = try await app.bili.resolveInput(raw)
                guard let self, !Task.isCancelled else { return }
                self.video = info
                self.phase = .idle
                self.scan(reset: true)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.phase = .idle
                self.errorText = error.localizedDescription
            }
        }
    }

    // MARK: - 扫描评论

    /// 扫描至多 `pagesToScan` 页评论并累计去重后的图片。
    func scan(reset: Bool) {
        guard let app, let video else { return }
        if isBusy { return }
        if reset {
            nextOffset = ""
            reachEnd = false
            scannedPages = 0
            commentsScanned = 0
            pictures = []
            selected = []
            downloadedFiles = []
            errorText = nil
            phase = .idle
        }
        guard !reachEnd else { return }
        let oid = video.aid
        let scanMode = mode.rawValue
        let maxPages = max(1, min(10, pagesToScan))
        let startOffset = nextOffset
        let startPage = scannedPages
        phase = .scanning
        errorText = nil
        scanTask = Task { @MainActor [weak self] in
            var pagesDone = 0
            var offset = startOffset
            var reached = false
            do {
                while pagesDone < maxPages && !reached {
                    if Task.isCancelled { return }
                    let result = try await CommentScanner.scanPage(
                        client: app.bili,
                        oid: oid,
                        mode: scanMode,
                        offset: offset,
                        maxSubPages: 3
                    )
                    if Task.isCancelled { return }
                    guard let self else { return }
                    pagesDone += 1
                    self.scannedPages = startPage + pagesDone
                    self.totalComments = result.allCount
                    self.commentsScanned += result.commentsScanned
                    var existing = Set(self.pictures.map { $0.id })
                    for pic in result.pictures where existing.insert(pic.id).inserted {
                        self.pictures.append(pic)
                        self.selected.insert(pic.id)
                    }
                    offset = result.nextOffset ?? ""
                    reached = result.isEnd || offset.isEmpty
                    self.nextOffset = offset
                }
                guard let self else { return }
                self.reachEnd = reached
                self.phase = .done
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                self.reachEnd = reached
                self.phase = .done
                self.errorText = error.localizedDescription
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        phase = .done
    }

    // MARK: - 选择

    func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    func toggleSelectAll() {
        if allSelected {
            selected.removeAll()
        } else {
            selected = Set(pictures.map { $0.id })
        }
    }

    func reset() {
        scanTask?.cancel()
        downloadTask?.cancel()
        video = nil
        pictures = []
        selected = []
        commentsScanned = 0
        totalComments = 0
        scannedPages = 0
        nextOffset = ""
        reachEnd = false
        errorText = nil
        downloadedFiles = []
        isDownloading = false
        downloadProgress = nil
        phase = .idle
    }

    // MARK: - 下载

    func downloadFolder(for video: BiliVideoInfo) -> URL {
        if let lastFolder { return lastFolder }
        let app = self.app
        let base = app?.outputDirectory ?? SupportPaths.outputDirectory
        let folder =
            base
            .appendingPathComponent("评论图片", isDirectory: true)
            .appendingPathComponent(
                "\(video.bvid)_\(SupportPaths.sanitizeFilename(video.title))",
                isDirectory: true
            )
        lastFolder = folder
        return folder
    }

    func downloadSelected() {
        guard let video else { return }
        let items = selectedPictures
        guard !items.isEmpty else {
            showToast("请先勾选要下载的图片")
            return
        }
        let folder = downloadFolder(for: video)
        isDownloading = true
        downloadProgress = MediaProgress(fraction: 0, stage: "准备下载 \(items.count) 张图片")
        downloadedFiles = []
        downloadTask?.cancel()
        let vmRef: CommentsViewModel? = self
        downloadTask = Task.detached(priority: .userInitiated) {
            let update: @Sendable (MediaProgress) -> Void = { progress in
                Task { @MainActor in vmRef?.downloadProgress = progress }
            }
            do {
                let files = try await CommentImageDownloader.download(
                    items: items,
                    to: folder,
                    onProgress: update
                )
                await MainActor.run {
                    vmRef?.isDownloading = false
                    vmRef?.downloadedFiles = files
                    if files.count == items.count {
                        vmRef?.showToast(
                            "已保存 \(files.count) 张图片到「评论图片/\(folder.lastPathComponent)」"
                        )
                    } else if files.isEmpty {
                        vmRef?.showToast("图片下载失败，请稍后重试")
                    } else {
                        vmRef?.showToast("已保存 \(files.count)/\(items.count) 张，其余下载失败")
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    vmRef?.isDownloading = false
                    vmRef?.showToast("已取消下载")
                }
            } catch {
                await MainActor.run {
                    vmRef?.isDownloading = false
                    vmRef?.showToast("下载失败：\(error.localizedDescription)")
                }
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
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
