import SwiftUI

struct ContentView: View {
    @State private var state = AppState()

    var body: some View {
        HSplitView {
            FileBrowserView(state: state)
                .frame(minWidth: 220, maxWidth: 320)

            WriteStatusView(state: state)
                .frame(minWidth: 380)
        }
        .frame(minHeight: 480)
    }
}
