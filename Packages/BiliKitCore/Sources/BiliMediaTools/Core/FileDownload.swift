import Foundation

public struct DownloadProgress: Sendable, Hashable {
    public var receivedBytes: Int64
    public var totalBytes: Int64?

    public init(receivedBytes: Int64, totalBytes: Int64?) {
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
    }

    /// 0...1；总量未知时为 nil。
    public var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(receivedBytes) / Double(totalBytes)))
    }
}

public enum FileDownloadError: LocalizedError, Sendable {
    case httpStatus(Int)
    case emptyResponse
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return "下载失败：服务器返回 HTTP \(code)"
        case .emptyResponse: return "下载失败：服务器没有返回内容"
        case .cancelled: return "已取消"
        }
    }
}

/// 单文件下载任务：URLSessionDownloadTask + 进度回调，支持取消与移动落盘。
public final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onProgress: @Sendable (DownloadProgress) -> Void
    private let lock = NSLock()
    private var session: URLSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private var finished = false
    private var lastEmitted: TimeInterval = 0
    private var latestReceived: Int64 = 0
    private var latestTotal: Int64?

    /// - Parameters:
    ///   - destination: 最终文件路径；下载完成后从临时位置移动到这里。
    ///   - onProgress: 进度回调（节流到约每 0.1 秒一次）。
    public init(
        destination: URL,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) {
        self.destination = destination
        self.onProgress = onProgress
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }

    deinit { session?.invalidateAndCancel() }

    public func start(_ request: URLRequest) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<URL, Error>) in
                lock.lock()
                if finished {
                    lock.unlock()
                    continuation.resume(throwing: FileDownloadError.cancelled)
                    return
                }
                guard let session = self.session else {
                    lock.unlock()
                    continuation.resume(throwing: FileDownloadError.cancelled)
                    return
                }
                self.continuation = continuation
                lock.unlock()
                let task = session.downloadTask(with: request)
                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    public func cancel() {
        lock.lock()
        let shouldResume = !finished
        finished = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        session?.invalidateAndCancel()
        if shouldResume { cont?.resume(throwing: FileDownloadError.cancelled) }
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total: Int64? = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        let now = Date().timeIntervalSince1970
        lock.lock()
        latestReceived = totalBytesWritten
        latestTotal = total
        let shouldEmit = now - lastEmitted > 0.1 || totalBytesWritten == totalBytesExpectedToWrite
        if shouldEmit { lastEmitted = now }
        lock.unlock()
        if shouldEmit {
            onProgress(DownloadProgress(receivedBytes: totalBytesWritten, totalBytes: total))
        }
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        var response: HTTPURLResponse?
        if let taskResponse = downloadTask.response as? HTTPURLResponse { response = taskResponse }
        lock.lock()
        let cont = continuation
        finished = true
        continuation = nil
        lock.unlock()
        session.finishTasksAndInvalidate()

        guard let cont else { return }
        if let response, !(200..<300).contains(response.statusCode) {
            cont.resume(throwing: FileDownloadError.httpStatus(response.statusCode))
            return
        }
        // 下载文件大小校验（防止拿到空壳或错误页）
        let size =
            (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?
            .int64Value ?? 0
        if size <= 0 {
            cont.resume(throwing: FileDownloadError.emptyResponse)
            return
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: location, to: destination)
            lock.lock()
            let received = latestReceived
            let total = latestTotal
            lock.unlock()
            onProgress(
                DownloadProgress(receivedBytes: max(received, size), totalBytes: total ?? size)
            )
            cont.resume(returning: destination)
        } catch {
            cont.resume(throwing: error)
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.lock()
        let cont = continuation
        if !finished {
            finished = true
            continuation = nil
        }
        lock.unlock()
        guard let cont else { return }
        if let error {
            if (error as? URLError)?.code == .cancelled {
                cont.resume(throwing: FileDownloadError.cancelled)
            } else {
                cont.resume(throwing: error)
            }
        } else {
            cont.resume(throwing: FileDownloadError.emptyResponse)
        }
    }
}

public enum MediaDownload {
    /// 依次尝试主地址与备用地址下载到 destination；任一个成功即返回。
    public static func download(
        urls: [String],
        headers: [String: String],
        destination: URL,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws -> URL {
        var lastError: Error = FileDownloadError.emptyResponse
        for urlString in urls where !urlString.isEmpty {
            try Task.checkCancellation()
            guard let url = URL(string: urlString) else { continue }
            var request = URLRequest(url: url)
            for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
            let download = FileDownload(destination: destination, onProgress: onProgress)
            do {
                return try await download.start(request)
            } catch let error as FileDownloadError where error.isCancelled {
                throw CancellationError()
            } catch is CancellationError {
                download.cancel()
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
            }
        }
        if Task.isCancelled { throw CancellationError() }
        throw lastError
    }
}

extension FileDownloadError {
    var isCancelled: Bool {
        if case .cancelled = self { return true }
        return false
    }
}
