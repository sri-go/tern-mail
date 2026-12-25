import SwiftUI
@main struct Host: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                List { NavigationLink("Open") { Text("Second page").navigationTitle("Second") } }.navigationTitle("First")
            }
        }
    }
}
