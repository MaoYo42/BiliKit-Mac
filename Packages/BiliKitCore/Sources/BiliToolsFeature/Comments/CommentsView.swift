import AppKit
import BiliMediaTools
import SwiftUI

/// 「评论图片」页：解析 B 站视频 → 扫描评论区（含楼中楼）里的图片 → 勾选 → 批量下载原图。
struct CommentsView: View {
    private let _app: EnvironmentObject<ToolsModel> = EnvironmentObject()
    private var app: ToolsModel { _app.wrappedValue }
    private let _vm = StateObject(wrappedValue: CommentsViewModel())
    private var vm: CommentsViewModel { _vm.wrappedValue }

    private let columns = [GridItem(.adaptive(minimum: 156, maximum: 200), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                inputCard

                if let error = vm.errorText, vm.video != nil || vm.phase == .idle {
                    BannerView(kind: .error, text: error)
                }

                if let video = vm.video {
                    videoCard(video)
                    controlCard(video)
                    if !vm.loggedIn {
                        BannerView(
                            kind: .info,
                            text: "未登录时 B 站只返回每页 3 条评论且几乎无法翻页，很多带图评论扫不到。点右上角「扫码登录」后重新扫描即可完整获取。"
                        )
                    }
                    gallery(video)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 48)
            .frame(maxWidth: 1000, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.svBackground)
        .onAppear { vm.configure(app) }
        .overlay(alignment: .bottom) { toastView }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(loc("评论图片")).font(.system(size: 26, weight: .heavy)).foregroundStyle(.white)
                Text(loc("粘贴哔哩哔哩视频链接，扫描评论区（包括楼中楼回复）里的图片，勾选后一键下载原图。"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.svTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 10) {
                AccountStatusControl(
                    loggedIn: vm.bind(\.loggedIn),
                    accountName: vm.bind(\.accountName)
                )
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill").font(.system(size: 11)).foregroundStyle(
                        Color.svAccentWarm
                    )
                    Text(
                        loc(
                            "保存到：\(app.outputDirectory.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))/评论图片/"
                        )
                    )
                    .font(.system(size: 11.5)).foregroundStyle(Color.svTextSecondary).lineLimit(1)
                    .truncationMode(.middle)
                    Button {
                        app.openOutputFolder()
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(IconCircleButtonStyle(size: 28))
                    .help(loc("在访达中打开下载文件夹"))
                }
            }
        }
    }

    // MARK: - 输入

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.bubble.right.fill").font(
                        .system(size: 13, weight: .semibold)
                    ).foregroundStyle(Color.svTextSecondary)
                    TextField(loc("粘贴 B 站视频链接 / BV 号 / av 号 / b23.tv 短链"), text: vm.bind(\.input))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.white)
                        .onSubmit { vm.resolve() }
                    if !vm.input.isEmpty {
                        Button {
                            vm.input = ""
                            vm.reset()
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(
                                Color.svTextSecondary
                            )
                        }
                        .buttonStyle(.plain)
                        .help(loc("清空"))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.svPanel)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(
                        Color.white.opacity(0.08),
                        lineWidth: 1
                    )
                )

                Button {
                    vm.pasteFromClipboard()
                } label: {
                    Label(loc("粘贴"), systemImage: "doc.on.clipboard")
                }
                .buttonStyle(PillButtonStyle(color: .white.opacity(0.12), filled: false))

                Button {
                    vm.resolve()
                } label: {
                    HStack(spacing: 6) {
                        if vm.phase == .resolving {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: "magnifyingglass")
                        }
                        Text(vm.phase == .resolving ? "解析中" : "解析并扫描")
                    }
                }
                .buttonStyle(PillButtonStyle(color: .svAccent))
                .disabled(
                    vm.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.isBusy
                )
                .opacity(
                    vm.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.55 : 1
                )
            }
            Text(loc("图片来自评论与回复中附带的表情/配图（content.pictures），自动去掉尺寸后缀下载原图；文件名包含评论 ID，方便追溯来源。"))
                .font(.system(size: 11.5)).foregroundStyle(Color.svTextSecondary.opacity(0.85))
        }
    }

    // MARK: - 视频卡片

    private func videoCard(_ video: BiliVideoInfo) -> some View {
        HStack(alignment: .top, spacing: 14) {
            RemoteImage(
                url: video.cover,
                contentMode: .fill,
                placeholderSymbol: "play.rectangle.fill"
            )
            .frame(width: 150, height: 88)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    PlatformBadge(platform: .bilibili)
                    Text(video.bvid).font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.svTextSecondary)
                }
                Text(video.title).font(.system(size: 15.5, weight: .bold)).foregroundStyle(.white)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Text(
                    loc(
                        "UP：\(video.ownerName) · 评论总数 \(compactCount(vm.totalComments)) · 已扫描 \(vm.scannedPages) 页 / \(vm.commentsScanned) 条评论 · 发现 \(vm.pictures.count) 张图片"
                    )
                )
                .font(.system(size: 12)).foregroundStyle(Color.svTextSecondary)
            }
            Spacer(minLength: 0)
            if vm.phase == .scanning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text(loc("扫描中…")).font(.system(size: 12)).foregroundStyle(Color.svTextSecondary)
                }
                .padding(.top, 4)
            }
        }
        .padding(14)
        .background(cardBackground)
    }

    // MARK: - 扫描控制

    private func controlCard(_ video: BiliVideoInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                HStack(spacing: 8) {
                    Text(loc("排序")).font(.system(size: 12, weight: .semibold)).foregroundStyle(
                        Color.svTextSecondary
                    )
                    Picker(loc("排序"), selection: vm.bind(\.mode)) {
                        ForEach(CommentsViewModel.Mode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 128)
                    .disabled(vm.isBusy)
                }

                HStack(spacing: 8) {
                    Text(loc("每轮扫描")).font(.system(size: 12, weight: .semibold)).foregroundStyle(
                        Color.svTextSecondary
                    )
                    HStack(spacing: 0) {
                        Button {
                            vm.pagesToScan = max(1, vm.pagesToScan - 1)
                        } label: {
                            Image(systemName: "minus").frame(width: 26, height: 24)
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.isBusy || vm.pagesToScan <= 1)
                        Text(loc("\(vm.pagesToScan) 页")).font(
                            .system(size: 12.5, weight: .semibold).monospacedDigit()
                        )
                        .foregroundStyle(.white).frame(minWidth: 40)
                        Button {
                            vm.pagesToScan = min(10, vm.pagesToScan + 1)
                        } label: {
                            Image(systemName: "plus").frame(width: 26, height: 24)
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.isBusy || vm.pagesToScan >= 10)
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.08)))
                }

                Spacer(minLength: 0)

                if vm.phase == .scanning {
                    Button {
                        vm.cancelScan()
                    } label: {
                        Label(loc("停止扫描"), systemImage: "stop.fill")
                    }
                    .buttonStyle(PillButtonStyle(color: .white.opacity(0.12), filled: false))
                } else {
                    if !vm.reachEnd && vm.scannedPages > 0 {
                        Button {
                            vm.scan(reset: false)
                        } label: {
                            Label(
                                loc("继续扫描 \(vm.pagesToScan) 页"),
                                systemImage: "arrow.down.to.line"
                            )
                        }
                        .buttonStyle(PillButtonStyle(color: .white.opacity(0.12), filled: false))
                    }
                    Button {
                        vm.scan(reset: true)
                    } label: {
                        Label(
                            vm.scannedPages == 0 ? "开始扫描" : "重新扫描",
                            systemImage: "arrow.clockwise"
                        )
                    }
                    .buttonStyle(PillButtonStyle(color: .svAccent))
                }
            }

            Text(statusLine)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.svTextSecondary.opacity(0.9))
        }
        .padding(14)
        .background(cardBackground)
    }

    private var statusLine: String {
        if vm.reachEnd && vm.scannedPages > 0 {
            return vm.loggedIn
                ? "已扫描到评论区末尾（共 \(vm.commentsScanned) 条评论）。"
                : "未登录状态下 B 站已经返回全部可见评论（仅 \(vm.commentsScanned) 条，每页 3 条上限）。扫码登录后点「重新扫描」可获取完整评论区。"
        }
        return "每页约 20 条主评论，并自动展开带图/高楼的楼中楼（每条最多 3 页回复）。"
    }

    // MARK: - 图片网格

    @ViewBuilder
    private func gallery(_ video: BiliVideoInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(loc("图片结果")).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                Text(loc("\(vm.pictures.count) 张"))
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color.svTextSecondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.08)))

                Spacer()

                if !vm.pictures.isEmpty {
                    Button(vm.allSelected ? "取消全选" : "全选") { vm.toggleSelectAll() }
                        .buttonStyle(PillButtonStyle(color: .white.opacity(0.12), filled: false))
                        .disabled(vm.isDownloading)

                    Button {
                        vm.downloadSelected()
                    } label: {
                        HStack(spacing: 6) {
                            if vm.isDownloading {
                                ProgressView().controlSize(.small).tint(.white)
                                Text(
                                    loc(
                                        "下载中 \(Int(((vm.downloadProgress?.fraction ?? 0) * 100).rounded()))%"
                                    )
                                )
                            } else {
                                Image(systemName: "arrow.down.circle.fill")
                                Text(loc("下载选中（\(vm.selectedCount)）"))
                            }
                        }
                    }
                    .buttonStyle(PillButtonStyle(color: .svAccent))
                    .disabled(vm.isDownloading || vm.selectedCount == 0)
                    .opacity(vm.selectedCount == 0 ? 0.55 : 1)

                    if vm.isDownloading {
                        Button(loc("取消")) { vm.cancelDownload() }
                            .buttonStyle(
                                PillButtonStyle(color: .white.opacity(0.12), filled: false)
                            )
                    }
                }
            }

            if vm.isDownloading, let progress = vm.downloadProgress {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: max(0, min(1, progress.fraction)))
                        .progressViewStyle(.linear)
                        .tint(Color.svAccent)
                    HStack {
                        Text(progress.stage).font(.system(size: 11.5)).foregroundStyle(
                            Color.svTextSecondary
                        )
                        Spacer()
                        Text(
                            [byteText(progress.receivedBytes), byteText(progress.totalBytes)].filter
                            { !$0.isEmpty }.joined(separator: " / ")
                        )
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.svTextSecondary)
                    }
                }
            }

            if !vm.downloadedFiles.isEmpty {
                BannerView(
                    kind: .success,
                    text:
                        "已保存 \(vm.downloadedFiles.count) 张图片到「评论图片/\(vm.downloadedFiles.first?.deletingLastPathComponent().lastPathComponent ?? "")」",
                    actionTitle: "在访达中显示",
                    action: { if let first = vm.downloadedFiles.first { app.reveal(first) } }
                )
            }

            if vm.pictures.isEmpty {
                emptyGallery
            } else {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(vm.pictures) { pic in
                        CommentPictureCell(picture: pic, isSelected: vm.selected.contains(pic.id)) {
                            if !vm.isDownloading { vm.toggle(pic.id) }
                        }
                        .environmentObject(app)
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private var emptyGallery: some View {
        VStack(spacing: 10) {
            if vm.phase == .scanning {
                ProgressView().controlSize(.large).tint(.white)
                Text(loc("正在扫描评论区，展开楼中楼需要一点时间…")).font(.system(size: 12.5)).foregroundStyle(
                    Color.svTextSecondary
                )
            } else {
                Image(systemName: vm.loggedIn ? "photo.on.rectangle.angled" : "lock.fill")
                    .font(.system(size: 30)).foregroundStyle(.white.opacity(0.3))
                Text(vm.loggedIn ? "已扫描的评论里没有图片" : "还没扫到图片——很可能是因为未登录")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                Text(
                    vm.loggedIn
                        ? "可以增加「每轮扫描」页数、切换「热门 / 最新」排序后再扫，或换一个评论更多的视频试试。"
                        : "B 站对未登录用户只放行每页 3 条评论，翻页受限。点击右上角「扫码登录」后再点「重新扫描」，即可完整扫描评论区图片。"
                )
                .font(.system(size: 12)).foregroundStyle(Color.svTextSecondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 36)
            }
        }
        .padding(.vertical, 34)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.svPanel.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(
                Color.white.opacity(0.05),
                lineWidth: 1
            )
        )
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.svPanel)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(
                    Color.white.opacity(0.07),
                    lineWidth: 1
                )
            )
    }

    @ViewBuilder
    private var toastView: some View {
        if let text = vm.toast {
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(Capsule().fill(Color.black.opacity(0.82)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                .padding(.bottom, 26)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(.easeInOut(duration: 0.2), value: vm.toast)
        }
    }
}

// MARK: - 图片单元格

private struct CommentPictureCell: View {
    private let _app: EnvironmentObject<ToolsModel> = EnvironmentObject()
    private var app: ToolsModel { _app.wrappedValue }
    let picture: CommentPictureItem
    let isSelected: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                RemoteImage(url: picture.url, contentMode: .fill, placeholderSymbol: "photo")
                    .frame(height: 132)
                    .frame(maxWidth: .infinity)
                    .clipped()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.svAccent : .white.opacity(0.88))
                    .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                    .padding(8)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(picture.author).font(.system(size: 11, weight: .semibold)).foregroundStyle(
                        .white
                    ).lineLimit(1)
                    if picture.isSubComment {
                        Text(loc("回复")).font(.system(size: 9, weight: .bold)).foregroundStyle(
                            .white.opacity(0.85)
                        )
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                    }
                    Spacer(minLength: 0)
                    Text(loc("\(picture.width)×\(picture.height)")).font(
                        .system(size: 9.5).monospacedDigit()
                    ).foregroundStyle(Color.svTextSecondary)
                }
                Text(picture.commentText.isEmpty ? "（无文字）" : picture.commentText)
                    .font(.system(size: 11)).foregroundStyle(Color.svTextSecondary).lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 9).padding(.vertical, 8)
        }
        .background(Color.svPanelLight.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.svAccent.opacity(0.9) : Color.white.opacity(0.07),
                    lineWidth: isSelected ? 2 : 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
        .contextMenu {
            Button(isSelected ? "取消选择" : "选择") { onToggle() }
            Button(loc("复制图片链接")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(picture.url, forType: .string)
            }
        }
        .animation(.easeInOut(duration: 0.12), value: isSelected)
    }
}
