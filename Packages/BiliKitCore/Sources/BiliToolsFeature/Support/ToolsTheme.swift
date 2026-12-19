import AppKit
import BiliMediaTools
import SwiftUI

extension Color {
    static let svBackground = Color(red: 0.067, green: 0.070, blue: 0.082)
    static let svPanel = Color(red: 0.102, green: 0.106, blue: 0.122)
    static let svPanelLight = Color(red: 0.145, green: 0.152, blue: 0.176)
    static let svAccent = Color(red: 0.988, green: 0.286, blue: 0.376)
    static let svAccentWarm = Color(red: 1.0, green: 0.616, blue: 0.247)
    static let svGreen = Color(red: 0.30, green: 0.82, blue: 0.55)
    static let svBlue = Color(red: 0.259, green: 0.635, blue: 0.961)
    static let svTextSecondary = Color.white.opacity(0.62)
}

/// 把计数渲染成带「万/亿」的紧凑文本，例如 5736034 变成 573.6万。
func compactCount(_ value: Int) -> String {
    let n = Double(value)
    if n >= 100_000_000 { return String(format: "%.1f亿", n / 100_000_000) }
    if n >= 10_000 { return String(format: "%.1f万", n / 10_000) }
    return "\(value)"
}

func byteText(_ bytes: Int64?) -> String {
    guard let bytes, bytes > 0 else { return "" }
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useMB, .useGB, .useKB]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
}

func durationText(_ seconds: Int) -> String {
    let s = max(0, seconds)
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// 圆形截断的远程图片（点击/加载失败时显示占位图）。
struct RemoteImage: View {
    let url: String?
    var contentMode: ContentMode = .fill
    var placeholderSymbol: String = "photo"
    var placeholderTint: Color = .white.opacity(0.18)

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Rectangle().fill(Color.white.opacity(0.06))
                if let url, let parsed = URL(string: url) {
                    AsyncImage(url: parsed) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: contentMode)
                        case .failure:
                            Image(systemName: placeholderSymbol).font(
                                .system(size: min(geo.size.width, geo.size.height) * 0.32)
                            ).foregroundStyle(placeholderTint)
                        case .empty:
                            ProgressView().controlSize(.small).tint(.white.opacity(0.5))
                        @unknown default:
                            EmptyView()
                        }
                    }
                } else {
                    Image(systemName: placeholderSymbol).font(
                        .system(size: min(geo.size.width, geo.size.height) * 0.32)
                    ).foregroundStyle(placeholderTint)
                }
            }
            .clipped()
        }
    }
}

struct PlatformBadge: View {
    let platform: DownloadPlatform

    var body: some View {
        Text(platform == .bilibili ? "哔哩哔哩" : "抖音")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(
                    platform == .bilibili ? Color.svBlue.opacity(0.85) : Color.svAccent.opacity(0.9)
                )
            )
    }
}

struct PillButtonStyle: ButtonStyle {
    var color: Color = .svAccent
    var filled: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(filled ? Color.white : Color.white.opacity(0.9))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        filled
                            ? color.opacity(configuration.isPressed ? 0.72 : 1)
                            : Color.white.opacity(configuration.isPressed ? 0.14 : 0.08)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(filled ? Color.clear : Color.white.opacity(0.16), lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.9 : 1)
    }
}

struct IconCircleButtonStyle: ButtonStyle {
    var size: CGFloat = 34
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .frame(width: size, height: size)
            .background(Circle().fill(Color.white.opacity(configuration.isPressed ? 0.18 : 0.09)))
            .contentShape(Circle())
    }
}

struct BannerView: View {
    enum Kind {
        case info, error, success
        var color: Color {
            switch self {
            case .info: return .svBlue
            case .error: return .svAccent
            case .success: return .svGreen
            }
        }
        var icon: String {
            switch self {
            case .info: return "info.circle.fill"
            case .error: return "exclamationmark.triangle.fill"
            case .success: return "checkmark.circle.fill"
            }
        }
    }
    let kind: Kind
    let text: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: kind.icon).foregroundStyle(kind.color).font(.system(size: 13))
            Text(text).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.86)).fixedSize(
                horizontal: false,
                vertical: true
            )
            Spacer(minLength: 8)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.plain).font(
                    .system(size: 12.5, weight: .semibold)
                ).foregroundStyle(kind.color)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(kind.color.opacity(0.12)))
        .overlay(
            RoundedRectangle(cornerRadius: 10).strokeBorder(kind.color.opacity(0.30), lineWidth: 1)
        )
    }
}

/// 顶部的「登录状态 + 扫码登录」控件，供解析下载页与评论图片页共用。
struct AccountStatusControl: View {
    private let _app: EnvironmentObject<ToolsModel> = EnvironmentObject()
    private var app: ToolsModel { _app.wrappedValue }
    let loggedInBinding: Binding<Bool>
    let accountNameBinding: Binding<String?>
    private let _showSheet = State<Bool>(initialValue: false)

    private var loggedIn: Bool {
        get { loggedInBinding.wrappedValue }
        nonmutating set { loggedInBinding.wrappedValue = newValue }
    }
    private var accountName: String? {
        get { accountNameBinding.wrappedValue }
        nonmutating set { accountNameBinding.wrappedValue = newValue }
    }
    private var showSheet: Bool {
        get { _showSheet.wrappedValue }
        nonmutating set { _showSheet.wrappedValue = newValue }
    }

    init(loggedIn: Binding<Bool>, accountName: Binding<String?>) {
        self.loggedInBinding = loggedIn
        self.accountNameBinding = accountName
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(
                systemName: loggedIn
                    ? "person.crop.circle.fill.badge.checkmark"
                    : "person.crop.circle.badge.questionmark"
            )
            .foregroundStyle(loggedIn ? Color.svGreen : Color.svTextSecondary)
            if loggedIn {
                Text(accountName.map { "已登录：\($0)" } ?? "已登录哔哩哔哩").font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.86))
                Button(loc("退出")) {
                    Task {
                        await app.bili.logout()
                        loggedIn = false
                        accountName = nil
                    }
                }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.svTextSecondary)
            } else {
                Text(loc("未登录（仅能看 3 条评论 / 低清晰度）")).font(.system(size: 12.5)).foregroundStyle(
                    Color.svTextSecondary
                )
                Button(loc("扫码登录")) { showSheet = true }.buttonStyle(
                    PillButtonStyle(color: .svBlue)
                )
            }
        }
        .sheet(isPresented: _showSheet.projectedValue) {
            QRLoginSheet { name in
                loggedIn = true
                accountName = name
            }
            .environmentObject(app)
        }
    }
}
