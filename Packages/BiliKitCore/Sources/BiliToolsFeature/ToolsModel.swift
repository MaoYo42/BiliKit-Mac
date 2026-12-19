import AppKit
import BiliMediaTools
import Combine
import SwiftUI

/// 扩展工具三个页签名：侧栏来源与 `ToolsRootView` 用它选择要呈现的页面。
///
/// 只做页面选择；各页自己的状态在各自的 ViewModel 里，跨页共享的客户端与输出目录在 `ToolsModel`。
public enum ToolsSection: String, CaseIterable, Identifiable, Sendable {
    case feed
    case download
    case comments

    public var id: String { rawValue }
}

/// 扩展工具页共享的模型：三个页签共用的抖音／哔哩哔哩客户端、「我的列表」与下载输出目录。
///
/// 进程内单例（`shared`）：App 的侧栏切走再切回会重建根视图，共享这一份才能保留登录态、下载任务与列表。
/// 只拥有客户端与偏好，不拥有各页的 ViewModel；它们在页面的 `StateObject` 里，随页面存活。
@MainActor
final class ToolsModel: ObservableObject {
    static let shared = ToolsModel()

    var section: ToolsSection = .feed { willSet { objectWillChange.send() } }
    var outputDirectory: URL { willSet { objectWillChange.send() } }
    var refreshFeedToken = 0 { willSet { objectWillChange.send() } }
    var pasteAndParseToken = 0 { willSet { objectWillChange.send() } }
    var feedRevision = 0 { willSet { objectWillChange.send() } }

    let bili: BiliClient
    let douyin: DouyinClient
    let feedStore: FeedListStore

    init() {
        self.bili = BiliClient()
        self.douyin = DouyinClient()
        self.feedStore = FeedListStore()
        self.outputDirectory = SupportPaths.outputDirectory
    }

    func setOutputDirectory(_ url: URL) {
        outputDirectory = url
        UserDefaults.standard.set(url.path, forKey: "outputDirectory")
    }

    func openOutputFolder() {
        try? FileManager.default.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true
        )
        NSWorkspace.shared.open(outputDirectory)
    }

    func reveal(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            openOutputFolder()
        }
    }

    func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    var ffmpegAvailable: Bool { FFmpeg.isAvailable }
}
