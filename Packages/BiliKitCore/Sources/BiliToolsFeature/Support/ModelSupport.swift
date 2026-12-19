import Combine
import SwiftUI

// 说明：只靠命令行工具链（CommandLineTools）也能编译本 target，而它不含 SwiftUI 宏插件（SwiftUIMacros）。
// 因此这里手写 @State / @StateObject / @EnvironmentObject / @Published 的等价格式：属性包装器本身是普通
// 结构体，SwiftUI 通过 DynamicProperty 反射机制使用它们，不需要宏展开。

extension ObservableObject {
    /// 等价于宏生成的 `$属性` 投影：为 @MainActor 模型的可写属性生成 Binding。
    ///
    /// 闭包继承调用方的 MainActor 隔离，才能安全捕获模型与 keyPath。
    @MainActor
    func bind<T>(_ keyPath: ReferenceWritableKeyPath<Self, T>) -> Binding<T> {
        Binding(get: { self[keyPath: keyPath] }, set: { self[keyPath: keyPath] = $0 })
    }
}
