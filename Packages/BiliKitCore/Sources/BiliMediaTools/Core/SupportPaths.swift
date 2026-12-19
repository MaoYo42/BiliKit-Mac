import Foundation

/// 扩展工具的数据目录（`~/Library/Application Support/SwipeTools`）、默认输出目录（`~/Downloads/SwipeTools`）与文件名清洗。
///
/// 只服务 BiliToolsFeature 的三个工具页：Cookie 文件、我的列表与下载临时目录都在这里；
/// 改动目录名等于丢掉旧的登录态与列表。
public enum SupportPaths {
    public static let appDirectoryName = "SwipeTools"

    public static func appSupportDirectory() -> URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
                "Library/Application Support"
            )
        let dir = base.appendingPathComponent(appDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func biliCookiesFile() -> URL {
        appSupportDirectory().appendingPathComponent("bili_cookies.json")
    }
    public static func feedListFile() -> URL {
        appSupportDirectory().appendingPathComponent("feed_list.json")
    }
    public static func tempDirectory() -> URL {
        let dir = appSupportDirectory().appendingPathComponent("tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func defaultOutputDirectory() -> URL {
        let downloads =
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        return downloads.appendingPathComponent(appDirectoryName, isDirectory: true)
    }

    /// 当前生效的输出目录（设置页可改，存在 UserDefaults）。
    public static var outputDirectory: URL {
        if let path = UserDefaults.standard.string(forKey: "outputDirectory"), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return defaultOutputDirectory()
    }

    /// 去掉路径分隔符、控制字符与过长尾巴，保证是合法且可辨识的文件名。
    public static func sanitizeFilename(_ name: String, maxLength: Int = 80) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        var cleaned = name.components(separatedBy: illegal).joined(separator: " ")
        cleaned = cleaned.components(separatedBy: .controlCharacters).joined()
        cleaned = cleaned.replacingOccurrences(of: "  ", with: " ")
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty { cleaned = "未命名" }
        if cleaned.count > maxLength {
            cleaned = String(cleaned.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
        }
        return cleaned.isEmpty ? "未命名" : cleaned
    }

    /// 若目标已存在，追加 " (2)" 之类序号，不覆盖已有文件。
    public static func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var index = 2
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            index += 1
        }
        return candidate
    }
}
