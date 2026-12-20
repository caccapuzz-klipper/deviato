#if os(iOS)
import DeviaToCore
import SwiftUI
import UserNotifications

final class GuidanceNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = GuidanceNotificationDelegate()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionId = response.actionIdentifier
        await MainActor.run {
            switch actionId {
            case GuidanceNotificationManager.actionNext:
                AppStore.shared.nextGuidanceStep()
            case GuidanceNotificationManager.actionStop:
                AppStore.shared.stopGuidance()
            default:
                AppStore.shared.expandGuidance()
            }
        }
    }
}

@main
struct DeviaToApp: App {
    @State private var store = AppStore.shared

    init() {
        UNUserNotificationCenter.current().delegate = GuidanceNotificationDelegate.shared
        GuidanceNotificationManager.registerCategories()
    }

    var body: some Scene {
        WindowGroup {
            HomeMapView()
                .environment(store)
                .tint(DeviaToTheme.brandAccent)
                .task {
                    await store.bootstrap()
                }
                .onOpenURL { url in
                    store.handleDeepLink(url)
                }
        }
    }
}
#else
public enum DeviaToLinuxPlaceholder {}
#endif
