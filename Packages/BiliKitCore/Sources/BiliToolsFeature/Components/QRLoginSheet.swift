import AppKit
import BiliMediaTools
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// 哔哩哔哩网页扫码登录面板：展示二维码并轮询扫码状态。
struct QRLoginSheet: View {
    private let _app: EnvironmentObject<ToolsModel> = EnvironmentObject()
    private var app: ToolsModel { _app.wrappedValue }
    private let _dismiss = Environment(\.dismiss)
    private var dismiss: DismissAction { _dismiss.wrappedValue }
    var onConfirmed: (String?) -> Void

    private let _qr = State<BiliQRCode?>(initialValue: nil)
    private let _qrImage = State<NSImage?>(initialValue: nil)
    private let _state = State<BiliQRState>(initialValue: .waiting)
    private let _errorText = State<String?>(initialValue: nil)
    private final class TaskBox { var task: Task<Void, Never>? }
    private let pollBox = TaskBox()

    private var qr: BiliQRCode? {
        get { _qr.wrappedValue }
        nonmutating set { _qr.wrappedValue = newValue }
    }
    private var qrImage: NSImage? {
        get { _qrImage.wrappedValue }
        nonmutating set { _qrImage.wrappedValue = newValue }
    }
    private var state: BiliQRState {
        get { _state.wrappedValue }
        nonmutating set { _state.wrappedValue = newValue }
    }
    private var errorText: String? {
        get { _errorText.wrappedValue }
        nonmutating set { _errorText.wrappedValue = newValue }
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(loc("扫码登录哔哩哔哩")).font(.system(size: 17, weight: .bold))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }.buttonStyle(IconCircleButtonStyle(size: 28))
            }

            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(Color.white)
                    .frame(width: 248, height: 248)
                if let qrImage {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 220, height: 220)
                        .opacity(state == .expired ? 0.2 : (state == .scanned ? 0.55 : 1))
                } else if errorText == nil {
                    ProgressView().controlSize(.large)
                }
                if state == .expired {
                    VStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 30))
                            .foregroundStyle(.black.opacity(0.7))
                        Button(loc("二维码已过期，点击刷新")) { Task { await loadQRCode() } }
                            .buttonStyle(PillButtonStyle(color: .svAccent))
                    }
                }
            }

            Group {
                if let errorText {
                    Text(errorText).font(.system(size: 13)).foregroundStyle(Color.svAccent)
                        .multilineTextAlignment(.center)
                } else {
                    switch state {
                    case .waiting:
                        Text(loc("请用哔哩哔哩手机客户端扫一扫")).font(.system(size: 13.5)).foregroundStyle(
                            Color.svTextSecondary
                        )
                    case .scanned:
                        Text(loc("已扫码，请在手机上确认登录")).font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.svGreen)
                    case .expired:
                        Text(loc("二维码已过期")).font(.system(size: 13.5)).foregroundStyle(
                            Color.svAccent
                        )
                    case .confirmed:
                        Text(loc("登录成功")).font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.svGreen)
                    }
                }
            }

            Text(loc("登录信息只保存在本机（~/Library/Application Support/SwipeVid），用于读取完整评论区与更高清晰度视频。"))
                .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(width: 340)
        .background(Color.svPanel)
        .onAppear { Task { await loadQRCode() } }
        .onDisappear { pollBox.task?.cancel() }
    }

    private func loadQRCode() async {
        pollBox.task?.cancel()
        errorText = nil
        state = .waiting
        do {
            let code = try await app.bili.requestQRCode()
            qr = code
            qrImage = Self.makeQRImage(from: code.url)
            startPolling(key: code.key)
        } catch {
            errorText = "获取二维码失败：\(error.localizedDescription)"
        }
    }

    private func startPolling(key: String) {
        pollBox.task = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                do {
                    let next = try await app.bili.pollQRCode(key: key)
                    await MainActor.run { state = next }
                    switch next {
                    case .confirmed:
                        let name = await app.bili.account?.name
                        await MainActor.run {
                            onConfirmed(name)
                            dismiss()
                        }
                        return
                    case .expired:
                        return
                    case .waiting, .scanned:
                        continue
                    }
                } catch {
                    if error is CancellationError || Task.isCancelled { return }
                    // 网络抖动时继续重试
                }
            }
        }
    }

    static func makeQRImage(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(
            cgImage: cg,
            size: NSSize(width: scaled.extent.width, height: scaled.extent.height)
        )
    }
}
