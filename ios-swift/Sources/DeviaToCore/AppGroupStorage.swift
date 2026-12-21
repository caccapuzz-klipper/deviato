import Foundation

/// Resolves the active App Group container dynamically — works both on standard Xcode/App Store
/// signing (`group.it.caccapuzz.deviato`) AND on Sideloadly / AltStore / SideStore free-account
/// signing where the bundle ID & App Group are mangled with the Team ID suffix
/// (e.g. `group.it.caccapuzz.deviato.97HJ9U5C7L`).
public enum AppGroupStorage {
    private static let fileName = "deviato_widget_stop_v1.json"

    public static var candidateGroupIds: [String] {
        var ids: [String] = []
        if let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty {
            let base: String
            if let dotWidget = bundleId.range(of: ".DeviatoWidget", options: [.backwards, .caseInsensitive]) {
                base = String(bundleId[..<dotWidget.lowerBound])
            } else {
                base = bundleId
            }
            let dynamicGroup = "group.\(base)"
            if !ids.contains(dynamicGroup) {
                ids.append(dynamicGroup)
            }
        }
        if !ids.contains(GTTConfig.appGroupId) {
            ids.append(GTTConfig.appGroupId)
        }
        return ids
    }

    public static var isSharedContainerAvailable: Bool {
        resolvedContainerURL() != nil
    }

    public static var resolvedGroupId: String? {
        resolvedContainerURL()?.groupId
    }

    public static func resolvedContainerURL() -> (groupId: String, url: URL)? {
        #if canImport(Darwin)
        for gid in candidateGroupIds {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: gid) {
                return (gid, url)
            }
        }
        #endif
        return nil
    }

    public static func saveWidgetPayload(_ payload: WidgetStopPayload) {
        guard let data = try? JSONEncoder().encode(payload) else { return }

        // 1. Write atomic JSON file inside the resolved shared container (zero cfprefsd lag!).
        if let (_, container) = resolvedContainerURL() {
            let fileURL = container.appendingPathComponent(fileName)
            try? data.write(to: fileURL, options: .atomic)
        }

        // 2. Also write to UserDefaults for every candidate App Group ID as a secondary path.
        for gid in candidateGroupIds {
            if let defaults = UserDefaults(suiteName: gid) {
                defaults.set(data, forKey: GTTConfig.widgetPayloadKey)
            }
        }
    }

    public static func loadWidgetPayload() -> WidgetStopPayload? {
        // 1. Prefer the atomic JSON file in the resolved shared container.
        if let (_, container) = resolvedContainerURL() {
            let fileURL = container.appendingPathComponent(fileName)
            if let data = try? Data(contentsOf: fileURL),
               let decoded = try? JSONDecoder().decode(WidgetStopPayload.self, from: data) {
                return decoded
            }
        }

        // 2. Fallback to UserDefaults across candidate group IDs.
        for gid in candidateGroupIds {
            if let defaults = UserDefaults(suiteName: gid),
               let data = defaults.data(forKey: GTTConfig.widgetPayloadKey),
               let decoded = try? JSONDecoder().decode(WidgetStopPayload.self, from: data) {
                return decoded
            }
        }
        return nil
    }
}
