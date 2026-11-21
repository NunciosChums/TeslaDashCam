// 뷰 안에서만 쓰는 작은 상태.
//
// SDK 27 부터 SwiftUI 의 `@State` 는 매크로가 되었는데, 그 매크로 플러그인은 Xcode 에만 들어
// 있고 Command Line Tools 에는 없다. 이 앱은 Xcode 없이 빌드되어야 하므로 매크로를 하나도
// 쓰지 않는다. `@Local` 은 고전적인 property wrapper 로만 만든 `@State` 대체품이다.

import Combine
import SwiftUI

final class Box<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

@propertyWrapper
struct Local<Value>: DynamicProperty {
    @StateObject private var box: Box<Value>

    init(wrappedValue: Value) {
        _box = StateObject(wrappedValue: Box(wrappedValue))
    }

    var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.value = newValue }
    }

    var projectedValue: Binding<Value> {
        Binding(get: { box.value }, set: { box.value = $0 })
    }
}
