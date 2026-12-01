import SwiftUI

@main
struct ZhuoChatApp: App {
    @StateObject private var store = ChatStore()
    @StateObject private var appearance = ChatAppearance()

    var body: some Scene {
        WindowGroup {
            ChatScreen()
                .environmentObject(store)
                .environmentObject(appearance)
                .tint(appearance.systemColor)
        }
    }
}
