import Foundation

/// 扩展工具页的文案入口：返回中文源文（经主 bundle 的字符串目录本地化，未收录时就是源文本身）。
///
/// 包 target 里直接写 `Text("…")` 会查 App 的 `Bundle.main`，所以工具页统一经这里取字符串再交给 SwiftUI。
func loc(_ value: String.LocalizationValue) -> String {
    String(localized: value)
}
