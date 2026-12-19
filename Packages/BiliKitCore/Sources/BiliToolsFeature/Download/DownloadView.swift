import AppKit
import BiliMediaTools
import SwiftUI

/// 「解析下载」页：粘贴链接 → 解析 → 选择分P/画质 → 下载为可直接播放的文件。
struct DownloadView: View {
    private let _app: EnvironmentObject<ToolsModel> = EnvironmentObject()
    private var app: ToolsModel { _app.wrappedValue }
    private let _vm = StateObject(wrappedValue: DownloadViewModel())
    private var vm: DownloadViewModel { _vm.wrappedValue }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                inputCard
                resultSection
                tasksSection
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 44)
            .frame(maxWidth: 1000, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.svBackground)
        .onAppear { vm.configure(app) }
        .onChange(of: app.pasteAndParseToken) { _, _ in vm.pasteFromClipboard() }
        .overlay(alignment: .bottom) { toastView }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(loc("解析下载")).font(.system(size: 26, weight: .heavy)).foregroundStyle(.white)
                Text(loc("粘贴抖音或哔哩哔哩链接即可下载。B 站会自动下载音视频分片并合并为普通 MP4，不再是播放不了的加密分片。"))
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
                        app.outputDirectory.path.replacingOccurrences(
                            of: NSHomeDirectory(),
                            with: "~"
                        )
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.svTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    Button(loc("更改…")) { chooseOutputFolder() }
                        .buttonStyle(PillButtonStyle(color: .white.opacity(0.12), filled: false))
                        .controlSize(.small)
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

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = app.outputDirectory
        panel.prompt = "保存到这里"
        panel.message = "选择 SwipeVid 的下载保存文件夹"
        if panel.runModal() == .OK, let url = panel.url {
            app.setOutputDirectory(url)
            vm.showToast(
                "下载目录已改为：\(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))"
            )
        }
    }

    // MARK: - 输入卡片

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "link").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.svTextSecondary)
                    TextField(
                        loc("粘贴抖音分享文本 / 视频链接 / BV 号 / av 号 / b23.tv 短链"),
                        text: vm.bind(\.input)
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white)
                    .onSubmit { vm.parse() }
                    if !vm.input.isEmpty {
                        Button {
                            vm.input = ""
                            vm.clearResult()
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
                .help(loc("读取剪贴板并自动解析（⇧⌘V）"))

                Button {
                    vm.parse()
                } label: {
                    HStack(spacing: 6) {
                        if vm.parseState == .parsing {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: "sparkle.magnifyingglass")
                        }
                        Text(vm.parseState == .parsing ? "解析中" : "解析")
                    }
                }
                .buttonStyle(PillButtonStyle(color: .svAccent))
                .disabled(
                    vm.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || vm.parseState == .parsing
                )
                .opacity(
                    vm.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.55 : 1
                )
            }
            Text(
                loc(
                    "支持：BV 号、av 号、bilibili.com / b23.tv 链接；douyin.com / v.douyin.com 分享文本、纯数字作品 ID。抖音视频会解析为无水印 MP4。"
                )
            )
            .font(.system(size: 11.5))
            .foregroundStyle(Color.svTextSecondary.opacity(0.85))
        }
    }

    // MARK: - 解析结果

    @ViewBuilder
    private var resultSection: some View {
        switch vm.parseState {
        case .idle:
            EmptyView()
        case .parsing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(.white)
                Text(loc("正在解析链接，请稍候…")).font(.system(size: 13)).foregroundStyle(
                    Color.svTextSecondary
                )
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground)
        case .failed(let message):
            BannerView(kind: .error, text: message)
        case .done:
            if let parsed = vm.parsed {
                switch parsed {
                case .bili(let info, let play):
                    biliCard(info, play)
                case .douyin(let item):
                    douyinCard(item)
                }
            }
        }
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

    private func availableQualities(_ play: BiliPlayInfo) -> [BiliQualityOption] {
        let list = play.qualities.filter { $0.available }
        if !list.isEmpty { return list }
        var seen = Set<Int>()
        var result: [BiliQualityOption] = []
        for stream in play.videoStreams where seen.insert(stream.id).inserted {
            result.append(
                BiliQualityOption(
                    id: stream.id,
                    name: BiliParser.qualityName(stream.id),
                    available: true
                )
            )
        }
        return result.sorted { $0.id > $1.id }
    }

    private func biliCard(_ info: BiliVideoInfo, _ play: BiliPlayInfo) -> some View {
        let available = availableQualities(play)
        let locked = play.qualities.filter { !$0.available }
        let selectedID: Int = {
            if let q = vm.selectedQuality, available.contains(where: { $0.id == q }) { return q }
            return available.first?.id ?? 0
        }()
        let selectedName =
            available.first { $0.id == selectedID }?.name ?? BiliParser.qualityName(selectedID)
        let totalDuration = info.pages.reduce(0) { $0 + $1.duration }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                RemoteImage(
                    url: info.cover,
                    contentMode: .fill,
                    placeholderSymbol: "play.rectangle.fill"
                )
                .frame(width: 176, height: 102)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        PlatformBadge(platform: .bilibili)
                        Text(info.bvid).font(
                            .system(size: 11, weight: .medium, design: .monospaced)
                        ).foregroundStyle(Color.svTextSecondary)
                        if info.pages.count > 1 {
                            Text(loc("\(info.pages.count) P")).font(
                                .system(size: 10.5, weight: .bold)
                            ).foregroundStyle(.white.opacity(0.85))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                        }
                    }
                    Text(info.title).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    Text(
                        loc(
                            "UP：\(info.ownerName) · 总时长 \(durationText(totalDuration)) · \(compactCount(info.pages.count)) P"
                        )
                    )
                    .font(.system(size: 12)).foregroundStyle(Color.svTextSecondary)
                    if !info.desc.isEmpty {
                        Text(info.desc).font(.system(size: 11.5)).foregroundStyle(
                            .white.opacity(0.42)
                        ).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }

            Divider().overlay(Color.white.opacity(0.06))

            HStack(spacing: 18) {
                if info.pages.count > 1 {
                    HStack(spacing: 8) {
                        Text(loc("分P")).font(.system(size: 12, weight: .semibold)).foregroundStyle(
                            Color.svTextSecondary
                        )
                        Picker(
                            loc("分P"),
                            selection: Binding(
                                get: { vm.selectedPageIndex },
                                set: { vm.selectPage($0) }
                            )
                        ) {
                            ForEach(Array(info.pages.enumerated()), id: \.offset) { index, page in
                                Text(
                                    loc(
                                        "P\(page.page) \(page.part)（\(durationText(page.duration))）"
                                    )
                                ).tag(index)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 320)
                    }
                }
                HStack(spacing: 8) {
                    Text(loc("画质")).font(.system(size: 12, weight: .semibold)).foregroundStyle(
                        Color.svTextSecondary
                    )
                    Picker(
                        loc("画质"),
                        selection: Binding(get: { selectedID }, set: { vm.selectedQuality = $0 })
                    ) {
                        ForEach(available) { option in
                            Text(option.name).tag(option.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }
                if vm.loadingPlayInfo {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text(loc("切换分P…")).font(.system(size: 11.5)).foregroundStyle(
                            Color.svTextSecondary
                        )
                    }
                }
                Spacer(minLength: 0)
            }

            if !locked.isEmpty {
                Text(
                    loc("更高画质（\(locked.map { $0.name }.joined(separator: "、"))）需要扫码登录或大会员，登录后可选用。")
                )
                .font(.system(size: 11.5)).foregroundStyle(Color.svTextSecondary.opacity(0.9))
            }

            HStack(spacing: 12) {
                Button {
                    vm.startDownload()
                } label: {
                    Label(loc("下载视频（\(selectedName)）"), systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(PillButtonStyle(color: .svAccent))
                .disabled(!play.hasDash && play.durlSegments.isEmpty)
                .opacity((!play.hasDash && play.durlSegments.isEmpty) ? 0.5 : 1)

                Text(loc("音视频分片自动无损合并为 MP4（faststart），可直接用 QuickTime / 访达预览播放"))
                    .font(.system(size: 11.5)).foregroundStyle(Color.svTextSecondary)
                Spacer(minLength: 0)
            }

            if !app.ffmpegAvailable {
                BannerView(
                    kind: .info,
                    text: "未检测到 ffmpeg：B 站下载需要它合并分片。请先执行 brew install ffmpeg 后重试（抖音下载不受影响）。"
                )
            }
        }
        .padding(16)
        .background(cardBackground)
    }

    private func douyinCard(_ item: DouyinItem) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                RemoteImage(
                    url: item.coverURL,
                    contentMode: .fill,
                    placeholderSymbol: item.isImagePost
                        ? "photo.on.rectangle" : "play.rectangle.fill"
                )
                .frame(width: 136, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        PlatformBadge(platform: .douyin)
                        Text(
                            item.isImagePost
                                ? "图文 · \(item.imageURLs.count) 张" : "视频 · \(item.durationText)"
                        )
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(
                            Color.svTextSecondary
                        )
                    }
                    Text(item.desc.isEmpty ? "（无文案）" : item.desc)
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(
                        loc(
                            "@\(item.authorName) · 点赞 \(compactCount(item.diggCount)) · 评论 \(compactCount(item.commentCount)) · 收藏 \(compactCount(item.collectCount))"
                        )
                    )
                    .font(.system(size: 12)).foregroundStyle(Color.svTextSecondary)
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 11))
                            .foregroundStyle(Color.svGreen)
                        Text(
                            item.isImagePost ? "已解析到 \(item.imageURLs.count) 张原图地址" : "已解析到无水印视频地址"
                        )
                        .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.72))
                    }
                }
                Spacer(minLength: 0)
            }

            Divider().overlay(Color.white.opacity(0.06))

            HStack(spacing: 10) {
                Button {
                    vm.startDownload()
                } label: {
                    Label(
                        item.isImagePost ? "下载全部图片（\(item.imageURLs.count) 张）" : "下载无水印视频（MP4）",
                        systemImage: "arrow.down.circle.fill"
                    )
                }
                .buttonStyle(PillButtonStyle(color: .svAccent))

                Button {
                    vm.addCurrentDouyinToFeedList()
                } label: {
                    Label(loc("加入「我的列表」"), systemImage: "text.badge.plus")
                }
                .buttonStyle(PillButtonStyle(color: .white.opacity(0.12), filled: false))
                .help(loc("加入后可在「刷刷」页切换来源，竖屏连续观看自己的视频"))

                Spacer(minLength: 0)
                Text(item.isImagePost ? "图片保存到同名子文件夹（01.jpg、02.jpg…）" : "保存为「作者 - 文案.mp4」")
                    .font(.system(size: 11.5)).foregroundStyle(Color.svTextSecondary).lineLimit(1)
            }
        }
        .padding(16)
        .background(cardBackground)
    }

    // MARK: - 任务列表

    private var tasksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(loc("下载任务")).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                Text(loc("\(vm.tasks.count)"))
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color.svTextSecondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                Spacer()
                if vm.tasks.contains(where: { $0.state == .done || $0.state == .cancelled }) {
                    Button(loc("清除已完成")) { vm.clearFinished() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.svTextSecondary)
                }
            }

            if vm.tasks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle").font(.system(size: 26)).foregroundStyle(
                        .white.opacity(0.25)
                    )
                    Text(loc("还没有下载任务。解析成功后点「下载」，任务会显示在这里，可查看进度、取消、重试，并在访达中定位。"))
                        .font(.system(size: 12)).foregroundStyle(Color.svTextSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .padding(.vertical, 26)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(
                        Color.svPanel.opacity(0.55)
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(
                        Color.white.opacity(0.05),
                        lineWidth: 1
                    )
                )
            } else {
                VStack(spacing: 8) {
                    ForEach(vm.tasks) { task in
                        TaskRow(task: task)
                    }
                }
            }
        }
        .padding(.top, 4)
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

// MARK: - 单条任务

private struct TaskRow: View {
    private let _app: EnvironmentObject<ToolsModel> = EnvironmentObject()
    private var app: ToolsModel { _app.wrappedValue }
    private let _vm: EnvironmentObject<DownloadViewModel> = EnvironmentObject()
    private var vm: DownloadViewModel { _vm.wrappedValue }
    let task: DownloadViewModel.TaskItem

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PlatformBadge(platform: task.platform)
                .frame(width: 64, alignment: .center)

            VStack(alignment: .leading, spacing: 6) {
                Text(task.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(task.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.svTextSecondary)
                    .lineLimit(1)

                switch task.state {
                case .running:
                    ProgressView(value: max(0, min(1, task.progress)))
                        .progressViewStyle(.linear)
                        .tint(Color.svAccent)
                    HStack(spacing: 6) {
                        Text(task.stage).font(.system(size: 11)).foregroundStyle(
                            Color.svTextSecondary
                        )
                        Spacer()
                        Text(progressDetail).font(
                            .system(size: 11, weight: .medium).monospacedDigit()
                        ).foregroundStyle(.white.opacity(0.72))
                    }
                case .done:
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 11))
                            .foregroundStyle(Color.svGreen)
                        Text(
                            task.outputURLs.count > 1
                                ? "已保存 \(task.outputURLs.count) 个文件到「\(task.outputURLs.first?.deletingLastPathComponent().lastPathComponent ?? "")」"
                                : "已保存：\(shortPath(task.outputURLs.first))"
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.svGreen)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    }
                case .failed:
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                            .foregroundStyle(Color.svAccent)
                        Text(task.errorText ?? "下载失败").font(.system(size: 11.5)).foregroundStyle(
                            Color.svAccent
                        ).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                case .cancelled:
                    Text(loc("已取消")).font(.system(size: 11.5)).foregroundStyle(
                        Color.svTextSecondary
                    )
                }
            }

            Spacer(minLength: 6)

            trailingButtons
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.svPanel)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(
                        Color.white.opacity(0.06),
                        lineWidth: 1
                    )
                )
        )
    }

    private var progressDetail: String {
        var parts = ["\(Int((task.progress * 100).rounded()))%"]
        let received = byteText(task.receivedBytes)
        let total = byteText(task.totalBytes)
        if !received.isEmpty {
            parts.append(total.isEmpty ? received : "\(received) / \(total)")
        }
        return parts.joined(separator: " · ")
    }

    private func shortPath(_ url: URL?) -> String {
        guard let url else { return "" }
        return url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    @ViewBuilder
    private var trailingButtons: some View {
        switch task.state {
        case .running:
            Button(loc("取消")) { vm.cancel(taskID: task.id) }
                .buttonStyle(PillButtonStyle(color: .white.opacity(0.12), filled: false))
        case .done:
            HStack(spacing: 6) {
                Button {
                    if let url = task.outputURLs.first { app.reveal(url) }
                } label: {
                    Label(loc("在访达中显示"), systemImage: "folder")
                }
                .buttonStyle(PillButtonStyle(color: .white.opacity(0.12), filled: false))

                Button {
                    if let url = task.outputURLs.first { app.open(url) }
                } label: {
                    Label(loc("打开"), systemImage: "play.circle")
                }
                .buttonStyle(PillButtonStyle(color: Color.svGreen.opacity(0.85)))
            }
        case .failed, .cancelled:
            HStack(spacing: 6) {
                Button(loc("重试")) { vm.retry(taskID: task.id) }
                    .buttonStyle(PillButtonStyle(color: .svAccent))
                Button(loc("移除")) { vm.remove(taskID: task.id) }
                    .buttonStyle(PillButtonStyle(color: .white.opacity(0.12), filled: false))
            }
        }
    }
}
