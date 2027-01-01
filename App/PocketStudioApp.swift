import SwiftUI

@main
struct PocketStudioApp: App {
    @State private var library = Library()

    var body: some Scene {
        WindowGroup {
            ProjectsView()
                .environment(library)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}
