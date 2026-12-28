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
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run {
            AppStore.shared.expandGuidance()
        }
    }
}

@main
struct DeviaToApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = AppStore.shared

    init() {
        UNUserNotificationCenter.current().delegate = GuidanceNotificationDelegate.shared
    }

    var body: some Scene {
        WindowGroup {
            HomeMapView()
                .environment(store)
                .tint(DeviaToTheme.interactiveTint)
                .task {
                    await store.bootstrap()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task { await store.refreshIfStale() }
                    }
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
