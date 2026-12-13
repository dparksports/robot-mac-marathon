import Combine
import SwiftUI

/// View-local mutable state without `@State`.
///
/// `@State` became a macro in current SDKs and its plugin
/// (`libSwiftUIMacros.dylib`) ships only with full Xcode — Command Line
/// Tools can't expand it, which is exactly how this repo's CLI tools and
/// `ci.sh` are set up. Wrapping view state in an `ObservableObject` keeps
/// the app buildable everywhere (Xcode builds it identically).
final class LocalState<T>: ObservableObject {
    @Published var value: T

    init(_ value: T) {
        self.value = value
    }

    /// Binding for List selection, sheets, and text fields.
    var binding: Binding<T> {
        Binding(get: { self.value }, set: { self.value = $0 })
    }
}

/// Convenience alias so view call sites read naturally.
typealias ViewLocal<T> = LocalState<T>
