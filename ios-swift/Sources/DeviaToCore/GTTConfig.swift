import Foundation

public enum GTTConfig {
    /// Primary published dataset (user's fork GitHub Pages).
    public static let primaryDataURL = URL(string: "https://caccapuzz-klipper.github.io/deviato/v1/")!

    /// Verified fallback dataset (upstream GitHub Pages, used automatically when primary returns 404/error).
    public static let fallbackDataURL = URL(string: "https://tcdesign-dev.github.io/deviato/v1/")!

    /// GTT live stop arrivals endpoint (JSON).
    public static let transitiPalinaBaseURL = "https://www.gtt.to.it/cms/index.php?option=com_gtt&task=palina.getTransitiOld"

    /// GTT GTFS-RT vehicle positions endpoint (Protobuf).
    public static let vehiclesURL = URL(string: "https://percorsieorari.gtt.to.it/das_gtfsrt/vehicle_position.aspx")!

    /// GTT GTFS-RT trip updates endpoint (Protobuf — delays/cancellations).
    public static let tripUpdatesURL = URL(string: "https://percorsieorari.gtt.to.it/das_gtfsrt/trip_update.aspx")!

    /// HTTP User-Agent sent to GTT and public endpoints.
    public static let userAgent = "DeviaTo/2.0 (+https://github.com/caccapuzz-klipper/deviato)"

    // MARK: - Routing constants

    public static let maxTransfers = 2
    public static let metroWalkRadiusMeters = 1200.0
    public static let defaultWalkRadiusMeters = 650.0
    public static let transferWalkRadiusMeters = 450.0
    public static let walkingSpeedMetersPerSecond = 1.25 // ~4.5 km/h
    public static let walkDetourFactor = 1.25
    public static let metroAccessPenaltySeconds = 90
    public static let deviationBasePenaltyMinutes = 3.5
    public static let avoidDeviationsPenaltyMinutes = 12.0
    public static let minTransferMinutes = 2
    public static let noUpcomingDeparturePenaltyMinutes = 40.0

    // MARK: - Turin geographic bounds (filters Null Island / bad GPS)

    public static let bboxMinLat = 44.5
    public static let bboxMaxLat = 45.6
    public static let bboxMinLon = 7.0
    public static let bboxMaxLon = 8.3
    public static let refLatitude = 45.0703
    public static let refLongitude = 7.6869

    // MARK: - Shared App Group (WidgetKit)

    public static let appGroupId = "group.it.caccapuzz.deviato"
    public static let widgetPayloadKey = "deviato_favorite_stop_v1"
}
