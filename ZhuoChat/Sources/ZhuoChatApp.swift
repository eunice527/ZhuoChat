import SwiftUI

@main
struct ZhuoChatApp: App {
    @UIApplicationDelegateAdaptor(ZhuoAppDelegate.self) private var appDelegate
    @StateObject private var store = ChatStore()
    @StateObject private var appearance = ChatAppearance()
    @StateObject private var pushNotifications = PushNotificationCoordinator.shared

    var body: some Scene {
        WindowGroup {
            ChatScreen()
                .environmentObject(store)
                .environmentObject(appearance)
                .environmentObject(pushNotifications)
                .tint(appearance.systemColor)
        }
    }
}
