import SwiftUI

/// 扩展工具的 SwiftUI 根视图：按侧栏来源呈现「刷刷」「解析下载」「评论图片」之一，并注入进程共享的 `ToolsModel`。
public struct ToolsRootView: View {
    public let section: ToolsSection
    public init(section: ToolsSection) {
        self.section = section
    }

    public var body: some View {
        Group {
            switch section {
            case .feed:
                FeedView()
            case .download:
                DownloadView()
            case .comments:
                CommentsView()
            }
        }
        .environmentObject(ToolsModel.shared)
        .background(Color.svBackground)
    }
}
