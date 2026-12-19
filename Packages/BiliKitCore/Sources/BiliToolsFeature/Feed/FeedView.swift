import AppKit
import BiliMediaTools
import SwiftUI

/// 竖屏「刷刷」页：居中手机比例舞台，上下滑动/方向键逐条切换，自动循环播放，右侧信息列，底部作者与文案。
struct FeedView: View {
    private let _app: EnvironmentObject<ToolsModel> = EnvironmentObject()
    private var app: ToolsModel { _app.wrappedValue }
    private let _vm = StateObject(wrappedValue: FeedViewModel())
    private var vm: FeedViewModel { _vm.wrappedValue }
    private let _scrollID = State<String?>(initialValue: nil)
    private var scrollID: String? {
        get { _scrollID.wrappedValue }
        nonmutating set { _scrollID.wrappedValue = newValue }
    }
    private let _keyMonitor = State<Any?>(initialValue: nil)
    private var keyMonitor: Any? {
        get { _keyMonitor.wrappedValue }
        nonmutating set { _keyMonitor.wrappedValue = newValue }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ambientBackground
                stage(width: stageWidth(geo), height: max(420, geo.size.height - 30))
                    .environmentObject(vm)
                    .padding(.top, 30)
                VStack {
                    topBar
                    Spacer()
                }
                toastOverlay
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.svBackground)
        .onAppear {
            vm.configure(app)
            vm.activate()
            scrollID = vm.currentItemID
            installKeyMonitor()
        }
        .onDisappear {
            vm.deactivate()
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
        .onChange(of: app.refreshFeedToken) { _, _ in vm.refresh() }
        .onChange(of: app.feedRevision) { _, _ in
            vm.listItems = app.feedStore.items
            if vm.source == .list {
                // 列表有增删时刷新当前数据源
                vm.switchSource(.recommend)
                vm.switchSource(.list)
            }
        }
        .onChange(of: vm.source) { _, _ in scrollID = vm.currentItemID }
        .onChange(of: vm.currentItemID) { _, newValue in
            if scrollID != newValue { scrollID = newValue }
        }
        .onChange(of: scrollID) { _, newValue in
            if newValue != vm.currentItemID { vm.didScroll(to: newValue) }
        }
    }

    private func stageWidth(_ geo: GeometryProxy) -> CGFloat {
        let maxW: CGFloat = 460
        let widthLimit = min(maxW, geo.size.width * 0.56)
        let heightLimit = (geo.size.height - 56) * 9 / 16 + 58
        return max(300, min(widthLimit, heightLimit))
    }

    // MARK: - 环境背景

    @ViewBuilder
    private var ambientBackground: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.09, green: 0.08, blue: 0.11), Color.svBackground, Color.black
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let cover = vm.currentItem?.coverURL, let url = URL(string: cover) {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill().blur(radius: 70).opacity(0.34)
                    }
                }
            }
            Color.black.opacity(0.28)
        }
        .ignoresSafeArea()
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(loc("刷刷")).font(.system(size: 22, weight: .heavy)).foregroundStyle(.white)
                Text(loc("抖音竖屏 · 上下滑动 / ↑↓ 切换")).font(.system(size: 11.5)).foregroundStyle(
                    Color.svTextSecondary
                )
            }
            Spacer()
            Picker(loc("来源"), selection: Binding(get: { vm.source }, set: { vm.switchSource($0) }))
            {
                ForEach(FeedViewModel.Source.allCases) { source in
                    Text(source == .list ? "\(source.title) (\(vm.listItems.count))" : source.title)
                        .tag(source)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 210)

            Button {
                vm.refresh()
            } label: {
                Label(loc("换一批"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(PillButtonStyle(color: .white.opacity(0.12), filled: false))
            .help(loc("换一批推荐（⌘R）"))

            HStack(spacing: 6) {
                hintKey("↑↓")
                hintKey("空格")
                hintKey("M")
                Text(loc("切换 / 暂停 / 静音")).font(.system(size: 10.5)).foregroundStyle(
                    Color.svTextSecondary
                )
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 38)
    }

    private func hintKey(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.10)))
    }

    // MARK: - 舞台

    private func stage(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black)
            if !vm.items.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(vm.items) { item in
                            FeedPage(item: item, isCurrent: item.id == vm.currentItemID)
                                .frame(width: width, height: height)
                                .id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: _scrollID.projectedValue)
                .scrollIndicators(.never)
            } else {
                placeholderState
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(
                Color.white.opacity(0.10),
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(0.65), radius: 34, x: 0, y: 16)
    }

    @ViewBuilder
    private var placeholderState: some View {
        switch vm.loadState {
        case .loading, .idle:
            VStack(spacing: 14) {
                ProgressView().controlSize(.large).tint(.white)
                Text(loc("正在加载抖音推荐…")).font(.system(size: 13.5)).foregroundStyle(
                    .white.opacity(0.8)
                )
                Text(loc("首次请求需要注册会话，稍等几秒")).font(.system(size: 11.5)).foregroundStyle(
                    Color.svTextSecondary
                )
            }
        case .failed(let message):
            VStack(spacing: 14) {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 34)).foregroundStyle(
                    Color.svAccent
                )
                Text(loc("推荐流加载失败")).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                Text(message).font(.system(size: 12.5)).foregroundStyle(Color.svTextSecondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(loc("重试")) { vm.loadRecommend() }.buttonStyle(
                        PillButtonStyle(color: .svAccent)
                    )
                    Button(loc("去「解析下载」添加视频")) { app.section = .download }.buttonStyle(
                        PillButtonStyle(color: .white.opacity(0.14), filled: false)
                    )
                }
            }
            .padding(28)
        case .loaded:
            VStack(spacing: 14) {
                Image(systemName: "tray").font(.system(size: 34)).foregroundStyle(
                    .white.opacity(0.5)
                )
                Text(loc("「我的列表」还是空的")).font(.system(size: 16, weight: .bold)).foregroundStyle(
                    .white
                )
                Text(loc("到「解析下载」粘贴抖音链接并点「加入我的列表」，就能在这里竖屏连刷自己的视频。")).font(.system(size: 12.5))
                    .foregroundStyle(Color.svTextSecondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 26)
                Button(loc("去添加视频")) { app.section = .download }.buttonStyle(
                    PillButtonStyle(color: .svAccent)
                )
            }
            .padding(28)
        }
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let message = vm.toastMessage {
            VStack {
                Text(message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.78)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                    .padding(.top, 84)
                Spacer()
            }
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.2), value: vm.toastMessage)
        }
    }

    // MARK: - 键盘

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // 带 ⌘/⌃/⌥ 的按键交给菜单快捷键
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            guard modifiers.isEmpty else { return event }
            // 输入框聚焦时不拦截
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView {
                return event
            }

            var handled = true
            let animation = Animation.easeInOut(duration: 0.28)
            switch event.keyCode {
            case 126:  // ↑
                withAnimation(animation) { vm.goToOffset(-1) }
            case 125:  // ↓
                withAnimation(animation) { vm.goToOffset(1) }
            case 49:  // 空格
                vm.togglePlayPause()
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "k": vm.togglePlayPause()
                case "j": withAnimation(animation) { vm.goToOffset(1) }
                case "m": vm.toggleMute()
                case "r": vm.refresh()
                default: handled = false
                }
            }
            return handled ? nil : event
        }
    }
}

// MARK: - 单页

private struct FeedPage: View {
    private let _app: EnvironmentObject<ToolsModel> = EnvironmentObject()
    private var app: ToolsModel { _app.wrappedValue }
    private let _vm: EnvironmentObject<FeedViewModel> = EnvironmentObject()
    private var vm: FeedViewModel { _vm.wrappedValue }
    let item: DouyinItem
    let isCurrent: Bool

    var body: some View {
        ZStack {
            Color.black
            mediaView
            overlayGradients
            bottomOverlay
            statusOverlay
            topBadges
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            if isCurrent && !item.isImagePost { vm.togglePlayPause() }
        }
        .contextMenu {
            Button(loc("复制作品链接")) { vm.copyLink(for: item) }
            if vm.source == .recommend {
                Button(loc("加入「我的列表」")) { vm.addToMyList(item) }
            } else {
                Button(loc("从「我的列表」移除"), role: .destructive) { vm.removeFromMyList(item) }
            }
            Divider()
            Button(loc("暂停 / 继续播放")) { if isCurrent { vm.togglePlayPause() } }
        }
    }

    @ViewBuilder
    private var mediaView: some View {
        if item.isImagePost {
            RemoteImage(
                url: item.imageURLs.first ?? item.coverURL,
                contentMode: .fit,
                placeholderSymbol: "photo.on.rectangle"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
        } else if isCurrent, vm.player != nil {
            PlayerSurface(player: vm.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            RemoteImage(url: item.coverURL, contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var overlayGradients: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.52), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 120)
            Spacer(minLength: 0)
            LinearGradient(
                colors: [.clear, .black.opacity(0.86)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 290)
        }
        .allowsHitTesting(false)
    }

    private var bottomOverlay: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(loc("@\(item.authorName)"))
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !item.desc.isEmpty {
                        Text(item.desc)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.white.opacity(0.94))
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    }
                    HStack(spacing: 6) {
                        Image(systemName: item.isImagePost ? "photo.on.rectangle" : "music.note")
                            .font(.system(size: 11))
                        Text(musicLine)
                            .font(.system(size: 11.5))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white.opacity(0.8))
                }
                Spacer(minLength: 2)
                actionRail
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .padding(.bottom, 14)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.22)).frame(height: 2.5)
                    Capsule().fill(Color.white.opacity(0.96))
                        .frame(
                            width: max(
                                0,
                                geo.size.width * (isCurrent && !item.isImagePost ? vm.progress : 0)
                            ),
                            height: 2.5
                        )
                }
            }
            .frame(height: 2.5)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
        .allowsHitTesting(true)
    }

    private var musicLine: String {
        if item.isImagePost { return "图文 · \(item.imageURLs.count) 张" }
        if let music = item.musicTitle, !music.isEmpty { return music }
        return "抖音原声 · \(item.durationText)"
    }

    private var actionRail: some View {
        VStack(spacing: 13) {
            RemoteImage(
                url: item.authorAvatar,
                contentMode: .fill,
                placeholderSymbol: "person.fill"
            )
            .frame(width: 44, height: 44)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.4), radius: 4, y: 2)

            actionIcon(
                "heart.fill",
                tint: Color.svAccent,
                count: compactCount(item.diggCount),
                help: "点赞数（只读）"
            )
            actionIcon(
                "bubble.right.fill",
                tint: .white,
                count: compactCount(item.commentCount),
                help: "评论数（只读）"
            )
            actionIcon(
                "bookmark.fill",
                tint: Color.svAccentWarm,
                count: compactCount(item.collectCount),
                help: "收藏数（只读）"
            )
            actionIcon(
                "arrowshape.turn.up.right.fill",
                tint: .white,
                count: compactCount(item.shareCount),
                help: "分享数（只读）"
            )

            if isCurrent && !item.isImagePost && vm.player != nil {
                Button {
                    vm.togglePlayPause()
                } label: {
                    Image(systemName: vm.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.black.opacity(0.42)))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(vm.isPlaying ? "暂停（空格）" : "播放（空格）")
            }
        }
        .padding(.bottom, 2)
    }

    private func actionIcon(_ symbol: String, tint: Color, count: String, help: String) -> some View
    {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(tint)
                .shadow(color: .black.opacity(0.55), radius: 4, y: 2)
            Text(count)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.92))
                .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
        }
        .help(help)
    }

    private var topBadges: some View {
        VStack {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "music.note.tv.fill").font(.system(size: 10, weight: .bold))
                    Text(loc("抖音 · \(item.isImagePost ? "图文" : "视频")")).font(
                        .system(size: 11, weight: .bold)
                    )
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(0.42)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))

                if !item.isImagePost && !item.durationText.isEmpty {
                    Text(item.durationText)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Capsule().fill(Color.black.opacity(0.42)))
                }
                Spacer()
            }
            .padding(.leading, 14)
            .padding(.top, 14)
            Spacer()
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var statusOverlay: some View {
        if isCurrent {
            if let error = vm.pageError {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 30))
                        .foregroundStyle(Color.svAccentWarm)
                    Text(loc("这条视频解析失败")).font(.system(size: 15, weight: .bold)).foregroundStyle(
                        .white
                    )
                    Text(error).font(.system(size: 12)).foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center).lineLimit(4).padding(.horizontal, 30)
                    Button(loc("重试")) { vm.retryCurrent() }.buttonStyle(
                        PillButtonStyle(color: .svAccent)
                    )
                }
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.72)))
            } else if vm.isBuffering {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.large).tint(.white)
                    Text(loc("正在获取无水印视频…")).font(.system(size: 12)).foregroundStyle(
                        .white.opacity(0.82)
                    )
                }
                .padding(.horizontal, 22).padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.55)))
            } else if !vm.isPlaying && vm.player != nil && !item.isImagePost {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 68))
                    .foregroundStyle(.white.opacity(0.86))
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
                    .allowsHitTesting(false)
            }
        }
    }
}
