import SwiftUI

/// Object IDs are shown as unavailable with the reason, never as working actions
/// (#826, `T5pjdV`/`mDOwh`).
struct DebugObjectIDMenuItems: View {
    let limitation: String
    let variablesReference: UInt64

    var body: some View {
        if !limitation.isEmpty && variablesReference != 0 {
            Divider()
            Button("Make Object ID") {}
                .disabled(true)
            Button("Delete Object ID") {}
                .disabled(true)
            Text(limitation)
        }
    }
}
