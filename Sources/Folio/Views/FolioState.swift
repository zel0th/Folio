import SwiftUI

// Keep the established DynamicProperty implementation when building with the
// command-line SDK, which does not ship the new SwiftUIMacros compiler plugin.
typealias FolioState<Value> = SwiftUI.State<Value>
