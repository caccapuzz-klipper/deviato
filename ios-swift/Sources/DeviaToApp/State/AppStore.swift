#if os(iOS)
import ActivityKit
import CoreLocation
import DeviaToCore
import Foundation
@preconcurrency import MapKit
import Observation
import SwiftUI
import UserNotifications
#if canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - Silent Google Maps-Style Live Activity Manager + Transfer-Only Proximity Alert

enum GuidanceLiveActivityManager {
    static func start(option: TripOption, stepIndex: Int, snapshot: GuidanceProgressSnapshot? = nil) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let dest = option.legs.last?.toStop?.cleanName ?? option.legs.last?.toName ?? "Destinazione"
        let summary = option.transitLegs.compactMap { $0.line?.shortName }.joined(separator: " → ")
        let attributes = DeviatoGuidanceAttributes(destinationName: dest, routeSummary: summary)
        let state = buildState(option: option, stepIndex: stepIndex, snapshot: snapshot)
        Task {
            // End any previous guidance Live Activity cleanly before starting the new one.
            for existing in Activity<DeviatoGuidanceAttributes>.activities {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
            _ = try? Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
        }
    }

    static func update(option: TripOption, stepIndex: Int, snapshot: GuidanceProgressSnapshot? = nil) {
        let state = buildState(option: option, stepIndex: stepIndex, snapshot: snapshot)
        Task {
            for activity in Activity<DeviatoGuidanceAttributes>.activities {
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        }
    }

    static func end() {
        Task {
            for activity in Activity<DeviatoGuidanceAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Fires ONE local notification when physically approaching an alighting/transfer stop.
    static func notifyApproachingAlight(alert: AlightAlert) {
        let center = UNUserNotificationCenter.current()
        Task {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            let content = UNMutableNotificationContent()
            if alert.isFinalDestination {
                content.title = "Discesa imminente a \(alert.stopName)"
                content.body = "Preparati a scendere: sei vicino alla tua fermata di arrivo."
            } else {
                content.title = "Cambio imminente a \(alert.stopName)"
                let line = alert.nextLineName ?? ""
                let palina = alert.nextPalinaCode.map { " (Palina \($0))" } ?? ""
                content.body = "Scendi qui e prendi la linea \(line)\(palina)."
            }
            content.sound = .default
            content.interruptionLevel = .timeSensitive

            let req = UNNotificationRequest(identifier: "deviato_alight_\(alert.legId)", content: content, trigger: nil)
            try? await center.add(req)
        }
    }

    private static func buildState(
        option: TripOption,
        stepIndex: Int,
        snapshot: GuidanceProgressSnapshot? = nil
    ) -> DeviatoGuidanceAttributes.ContentState {
        let safeIdx = max(0, min(stepIndex, max(0, option.legs.count - 1)))
        let leg = option.legs[safeIdx]
        let total = max(1, option.legs.count)
        let progress = snapshot?.overallProgress ?? (Double(safeIdx + 1) / Double(total))
        let arrLabel = option.arrivalTime.map { TimeFormatterUtil.hhmm($0) } ?? "--:--"

        // Find transit index for consistent color.
        var transitIdx = 0
        for (i, l) in option.legs.enumerated() where l.type == .transit {
            if i == safeIdx { break }
            transitIdx += 1
        }

        let toClean = leg.toStop?.cleanName ?? leg.toName
        let fromClean = leg.fromStop?.cleanName ?? leg.fromName

        if leg.type == .walk {
            let liveMeters = snapshot?.remainingWalkMeters ?? leg.distanceMeters
            let liveMins = max(1, Int(ceil(liveMeters / (GTTConfig.walkingSpeedMetersPerSecond * 60.0))))
            return DeviatoGuidanceAttributes.ContentState(
                stepIndex: safeIdx,
                totalSteps: total,
                progress: progress,
                lineShortName: "Piedi",
                headline: "Cammina \(liveMins) min · \(toClean)",
                subtitle: "\(Int(liveMeters.rounded())) m rimasti · Tappa \(safeIdx + 1) di \(total)",
                arrivalTimeLabel: arrLabel,
                isWalk: true,
                legColorHex: "64748B"
            )
        } else {
            let lineName = leg.line?.shortName ?? "GTT"
            let palina = leg.fromStop?.code.map { " (\($0))" } ?? ""
            let dep = leg.departureTimeLabel.map { " · \($0)" } ?? ""
            let colorHex = DeviaToTheme.tripLegColor(transitIndex: transitIdx, line: leg.line, hasDeviation: leg.hasDeviation).hex

            let headline: String
            let subtitle: String
            if let remStops = snapshot?.remainingStops {
                if remStops <= 1 {
                    headline = "Scendi alla prossima: \(toClean)"
                } else {
                    headline = "\(lineName) · Mancano \(remStops) fermate"
                }
                if let nextName = snapshot?.nextStopName, nextName != toClean {
                    subtitle = "Prossima: \(nextName) → Scendi a \(toClean)"
                } else {
                    subtitle = "Scendi a \(toClean)\(dep)"
                }
            } else {
                headline = "\(lineName) → \(toClean)"
                subtitle = "Sali a \(fromClean)\(palina)\(dep)"
            }
            return DeviatoGuidanceAttributes.ContentState(
                stepIndex: safeIdx,
                totalSteps: total,
                progress: progress,
                lineShortName: lineName,
                headline: headline,
                subtitle: subtitle,
                arrivalTimeLabel: arrLabel,
                isWalk: false,
                legColorHex: colorHex
            )
        }
    }
}

// MARK: - Precomputed Map Overlays (zero allocations during 120Hz Map pan/zoom!)

struct PrecomputedMapLine: Identifiable {
    let id: String
    let coordinates: [CLLocationCoordinate2D]
    let color: Color
    let lineWidth: CGFloat
    let opacity: Double
    let isDashed: Bool
}

struct InspectedDepartureMapOverlay: Equatable {
    let line: TransitLine
    let shape: RouteShape
    let boardingStop: TransitStop
    let color: Color
    let skippedStopIds: Set<String>
}

// MARK: - Active Guidance State

struct ActiveGuidanceState: Equatable {
    var option: TripOption
    var currentStepIndex: Int = 0
    var isCollapsed: Bool = false
    var snapshot: GuidanceProgressSnapshot? = nil
    var rerouteReason: String? = nil
    var pendingRerouteOption: TripOption? = nil

    var currentLeg: TripLeg? {
        guard currentStepIndex >= 0, currentStepIndex < option.legs.count else { return nil }
        return option.legs[currentStepIndex]
    }

    var canGoBack: Bool { currentStepIndex > 0 }
    var canGoNext: Bool { currentStepIndex + 1 < option.legs.count }
}

// MARK: - Location Helper

final class LocationDelegate: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    var onUpdate: ((GuidanceLocationFix) -> Void)?
    var onAuthorizationChange: ((CLAuthorizationStatus) -> Void)?
    var onError: ((Error) -> Void)?

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let coord = GeoCoordinate(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
        if coord.isPlausibleInTurin {
            let fix = GuidanceLocationFix(
                coordinate: coord,
                horizontalAccuracy: loc.horizontalAccuracy,
                speedMetersPerSecond: loc.speed >= 0 ? loc.speed : nil,
                timestamp: loc.timestamp
            )
            onUpdate?(fix)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorizationChange?(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onError?(error)
    }
}

enum HomeSheetDetent: Equatable {
    case collapsed
    case medium
    case expanded
}

enum HomeTab: String, CaseIterable {
    case favorites = "Preferiti"
    case allLines = "Tutte le linee"
}

enum HomeLineModeFilter: String, CaseIterable, Identifiable {
    case all = "Tutte"
    case deviated = "Deviate"
    case rail = "Metro & Tram"
    case bus = "Bus"

    var id: String { rawValue }
}

// MARK: - Central App Store

enum SelectedSheetRoute: Identifiable, Equatable {
    case line(TransitLine)
    case stop(TransitStop)
    case unifiedSearch(pickingOrigin: Bool, savingFavoritePreset: String? = nil)
    case tripPlanner
    case qrScanner
    case settings

    var id: String {
        switch self {
        case .line(let l): return "line-\(l.routeId)"
        case .stop(let s): return "stop-\(s.id)"
        case .unifiedSearch(let p, let f): return "search-\(p)-\(f ?? "")"
        case .tripPlanner: return "planner"
        case .qrScanner: return "qr-scanner"
        case .settings: return "settings"
        }
    }
}

enum MapStyleChoice: String, CaseIterable, Hashable {
    case standard
    case hybrid
}

struct PlaceSelection: Equatable, Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String?
    let coordinate: GeoCoordinate
    let stop: TransitStop?
}

struct NearbyStopEntry: Equatable, Identifiable {
    let stop: TransitStop
    let routeIds: [String]
    let distanceMeters: Double

    var id: String { stop.id }
}

@MainActor
@Observable
final class AppStore {
    static let shared = AppStore()

    // Core services
    let repository = GTTDataRepository()
    let liveClient = GTTLiveClient()
    let planner: TripPlannerService

    // Loaded network data
    var lines: [TransitLine] = []
    var stopIndex = StopIndex()
    var deviationsSummary: NetworkDeviationsSummary?
    var discoveredDeviatedRouteIds: Set<String> = []
    var dataUpdatedAt: Date?
    var lastIndexFetchAt: Date?
    var isLoadingIndex = false
    var indexError: String?
    var lastRefreshFailed = false
    var nearbyStops: [NearbyStopEntry] = []

    private var stopRoutesByStopId: [String: [String]] = [:]
    private var lineShortNameByRouteId: [String: String] = [:]
    private var lastNearbyAnchor: GeoCoordinate?

    // Saved user data
    var savedLineIds: [String] = []
    var favoriteStops: [SavedFavoriteStop] = []
    var favoritePlaces: [SavedPlace] = []
    var recentPlaces: [SavedPlace] = []
    var savedJourneys: [SavedJourney] = []
    var widgetStopId: String?

    // User-customizable Settings
    var showFavoritePlacesInSearch: Bool = true {
        didSet { UserDefaults.standard.set(showFavoritePlacesInSearch, forKey: showFavPlacesKey) }
    }
    var showSearchHistory: Bool = true {
        didSet { UserDefaults.standard.set(showSearchHistory, forKey: showHistoryKey) }
    }
    var includeScheduledTrips: Bool = true {
        didSet { UserDefaults.standard.set(includeScheduledTrips, forKey: includeScheduledKey) }
    }

    // Location & Map
    var userCoordinate: GeoCoordinate = .turinCenter
    var hasLiveLocation = false
    var locationAuthStatus: CLAuthorizationStatus = .notDetermined
    var locationStatusMessage: String?
    var mapStyleChoice: MapStyleChoice = .standard {
        didSet { UserDefaults.standard.set(mapStyleChoice.rawValue, forKey: mapStyleKey) }
    }
    var selectedLineStatus: LineStatus?
    var selectedLineDirectionFilter: Int? = nil
    var showLiveVehicles = false
    var liveTrackedLineRouteId: String? = nil
    var liveVehicles: [VehicleObservation] = []
    var liveFeedOff = false
    var liveVehiclesError: String? = nil

    // Precomputed map polylines for 120Hz smooth panning
    var fullRouteBackgroundLines: [PrecomputedMapLine] = []
    var activeTripSegmentLines: [PrecomputedMapLine] = []
    var tripRouteColorsByNormalizedKey: [String: Color] = [:]

    // Trip planning
    var originPlace: PlaceSelection?
    var destinationPlace: PlaceSelection?
    var plannedDepartureDate: Date? = nil
    var queryTimeMode: QueryTimeMode = .departNow
    var preferLessWalking = false {
        didSet { UserDefaults.standard.set(preferLessWalking, forKey: preferLessWalkingKey) }
    }
    var avoidDeviations = false {
        didSet { UserDefaults.standard.set(avoidDeviations, forKey: avoidDeviationsKey) }
    }
    var isPlanningTrips = false
    var plannedOptions: [TripOption] = []

    // MIT Strikes (`scioperi.json`)
    var upcomingStrikes: [StrikeNotice] = []
    var selectedTripOption: TripOption?
    var inspectedDepartureOverlay: InspectedDepartureMapOverlay?
    var walkingPolylinesByLegId: [String: [CLLocationCoordinate2D]] = [:]

    // Active persistent guidance
    var guidance: ActiveGuidanceState?
    private var guidanceTracker: GuidanceTracker?
    private var lastLiveActivityUpdateAt: Date = .distantPast
    private var isFetchingGuidanceReroute = false

    // Single clean root modal sheet & persistent Home sheet state
    var activeModal: SelectedSheetRoute?
    var isTransitioningModal = false
    var homeSheetDetent: HomeSheetDetent = .medium
    var homeSelectedTab: HomeTab = .favorites
    var homeLineModeFilter: HomeLineModeFilter = .all
    var requestDeviatedLinesFilterTrigger = 0
    var collapseSheetTrigger = 0
    var cameraFocusRequest: (coordinates: [GeoCoordinate], id: UUID)?

    private let locationManager = CLLocationManager()
    private let locationDelegate = LocationDelegate()
    private var vehiclePollingTask: Task<Void, Never>?
    private var livePollingRouteIds: Set<String> = []
    private var modalTransitionTask: Task<Void, Never>?
    private var activePlanningRequestId = UUID()

    private let savedLinesKey = "deviato_saved_lines_v2"
    private let favoriteStopsKey = "deviato_favorite_stops_v2"
    private let favoritePlacesKey = "deviato_favorite_places_v2"
    private let recentPlacesKey = "deviato_recent_places_v2"
    private let savedJourneysKey = "deviato_saved_journeys_v1"
    private let widgetStopIdKey = "deviato_widget_stop_id_v2"
    private let showFavPlacesKey = "deviato_setting_show_fav_places"
    private let showHistoryKey = "deviato_setting_show_history"
    private let includeScheduledKey = "deviato_setting_include_scheduled"
    private let mapStyleKey = "deviato_setting_map_style"
    private let preferLessWalkingKey = "deviato_setting_less_walking"
    private let avoidDeviationsKey = "deviato_setting_avoid_deviations"

    private init() {
        self.planner = TripPlannerService(repository: repository, liveClient: liveClient)
        loadPersistedState()
        configureLocation()
    }

    // MARK: - Bootstrap & Location

    private func configureLocation() {
        locationDelegate.onUpdate = { [weak self] fix in
            Task { @MainActor in
                guard let self else { return }
                let coord = fix.coordinate
                self.userCoordinate = coord
                self.locationStatusMessage = nil
                let wasLive = self.hasLiveLocation
                self.hasLiveLocation = true
                if !wasLive || (self.lastNearbyAnchor?.distance(to: coord) ?? .greatestFiniteMagnitude) > 40.0 {
                    self.recomputeNearbyStops()
                }
                self.processGuidanceLocationFix(fix)
            }
        }
        locationDelegate.onAuthorizationChange = { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                self.locationAuthStatus = status
                switch status {
                case .authorizedWhenInUse, .authorizedAlways:
                    self.locationStatusMessage = nil
                    self.locationManager.startUpdatingLocation()
                case .denied, .restricted:
                    self.hasLiveLocation = false
                    self.locationManager.stopUpdatingLocation()
                default:
                    break
                }
            }
        }
        locationDelegate.onError = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.hasLiveLocation {
                    self.locationStatusMessage = "Impossibile rilevare la posizione GPS. Uso Torino Centro."
                }
            }
        }
        locationManager.delegate = locationDelegate
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        let status = locationManager.authorizationStatus
        locationAuthStatus = status
        // Privacy by default: only start GPS if already authorized; ask only on explicit user action.
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            locationManager.startUpdatingLocation()
        }
    }

    var isLocationDenied: Bool {
        locationAuthStatus == .denied || locationAuthStatus == .restricted
    }

    var effectiveOriginLabel: String {
        if let origin = originPlace, origin.id != "current-location" {
            return origin.name
        }
        if hasLiveLocation {
            return "La tua posizione"
        }
        if isLocationDenied {
            return "Torino Centro (GPS disattivo)"
        }
        return "Torino Centro (attiva GPS)"
    }

    func requestLocationPermissionIfNeeded() {
        let status = locationManager.authorizationStatus
        locationAuthStatus = status
        switch status {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            locationStatusMessage = nil
            locationManager.startUpdatingLocation()
            locationManager.requestLocation()
        case .denied, .restricted:
            locationStatusMessage = "Posizione disattivata nelle Impostazioni iOS."
        @unknown default:
            break
        }
    }

    private func processGuidanceLocationFix(_ fix: GuidanceLocationFix) {
        guard var state = guidance, var tracker = guidanceTracker else { return }
        let prevStep = state.currentStepIndex
        let prevRemainingStops = state.snapshot?.remainingStops

        let snap = tracker.process(fix)
        guidanceTracker = tracker

        let stepChanged = snap.stepIndex != prevStep
        state.currentStepIndex = snap.stepIndex
        state.snapshot = snap
        if snap.needsReroute, let reason = snap.rerouteReason {
            state.rerouteReason = reason
            triggerGuidanceBackgroundReroute()
        }
        guidance = state

        if let alert = snap.approachingAlightAlert {
            GuidanceLiveActivityManager.notifyApproachingAlight(alert: alert)
        }

        let stopChanged = snap.remainingStops != prevRemainingStops
        let elapsedSinceActivity = fix.timestamp.timeIntervalSince(lastLiveActivityUpdateAt)
        if stepChanged || stopChanged || elapsedSinceActivity >= 5.0 {
            lastLiveActivityUpdateAt = fix.timestamp
            GuidanceLiveActivityManager.update(option: state.option, stepIndex: state.currentStepIndex, snapshot: snap)
        }
        if stepChanged {
            focusCurrentGuidanceLeg()
        }
    }

    private func triggerGuidanceBackgroundReroute() {
        guard !isFetchingGuidanceReroute, let dest = destinationPlace, guidance != nil else { return }
        isFetchingGuidanceReroute = true
        let coord = userCoordinate
        let destCoord = dest.coordinate
        let destName = dest.name
        let preferWalk = preferLessWalking
        let avoidDev = avoidDeviations
        let includeSched = includeScheduledTrips

        Task {
            let results = await planner.planTrips(
                from: coord,
                originName: "La tua posizione",
                to: destCoord,
                destinationName: destName,
                at: Date(),
                timeMode: .departNow,
                preferLessWalking: preferWalk,
                avoidDeviations: avoidDev,
                includeScheduledTrips: includeSched,
                calendar: TimeFormatterUtil.turinCalendar
            )
            self.isFetchingGuidanceReroute = false
            guard let best = results.first, var active = self.guidance else { return }
            if best.id != active.option.id {
                active.pendingRerouteOption = best
                if active.rerouteReason == nil {
                    active.rerouteReason = "Nuova alternativa disponibile"
                }
                self.guidance = active
            }
        }
    }

    func applyPendingRerouteOrRecompute() {
        if let pending = guidance?.pendingRerouteOption {
            startGuidance(with: pending)
            return
        }
        guard let dest = destinationPlace else { return }
        originPlace = nil
        Task {
            await computeTrips()
            if let best = plannedOptions.first {
                startGuidance(with: best)
            }
        }
    }

    func dismissRerouteBanner() {
        guidance?.rerouteReason = nil
        guidance?.pendingRerouteOption = nil
    }

    func requestLocationRecenter() {
        requestLocationPermissionIfNeeded()
        if hasLiveLocation {
            focusMap(on: [userCoordinate])
        } else if !isLocationDenied && locationAuthStatus != .notDetermined {
            focusMap(on: [userCoordinate])
        }
    }

    func bootstrap() async {
        guard lines.isEmpty else { return }
        _ = await refreshIndex(force: false)
    }

    func refreshIfStale(maxAge: TimeInterval = 180) async {
        guard !isLoadingIndex else { return }
        if lines.isEmpty || indexError != nil {
            _ = await refreshIndex(force: true)
            return
        }
        if let last = lastIndexFetchAt, Date().timeIntervalSince(last) < maxAge {
            return
        }
        _ = await refreshIndex(force: true)
    }

    var isDataStale: Bool {
        guard let updated = dataUpdatedAt else { return false }
        return StaleDataEvaluator.isStale(generatedAt: updated, now: Date(), calendar: TimeFormatterUtil.turinCalendar)
    }

    var staleDataBannerText: String? {
        guard let updated = dataUpdatedAt,
              StaleDataEvaluator.isStale(generatedAt: updated, now: Date(), calendar: TimeFormatterUtil.turinCalendar) else {
            return nil
        }
        return "Avvisi deviazioni fermi \(StaleDataEvaluator.sinceLabel(generatedAt: updated, now: Date(), calendar: TimeFormatterUtil.turinCalendar)). Gli arrivi live alle paline restano aggiornati."
    }

    @discardableResult
    func refreshIndex(force: Bool) async -> Bool {
        isLoadingIndex = true
        indexError = nil
        lastRefreshFailed = false
        if force {
            await repository.clearMemoryCache()
        }
        async let devTask = repository.loadDeviationsSummary(forceRefresh: force)
        async let strikesTask = repository.loadStrikes(forceRefresh: force)

        var succeeded = false
        if let idx = try? await repository.loadLineIndex(forceRefresh: force) {
            self.lines = idx.lines
            self.lineShortNameByRouteId = Dictionary(idx.lines.map { ($0.routeId, $0.shortName) }, uniquingKeysWith: { first, _ in first })
            self.dataUpdatedAt = idx.generatedAt
            self.lastIndexFetchAt = Date()
            succeeded = true
        } else if self.lines.isEmpty {
            self.indexError = "Impossibile caricare l'elenco linee GTT. Controlla la connessione."
            self.lastRefreshFailed = true
        } else {
            self.lastRefreshFailed = true
        }
        if let dev = await devTask {
            self.deviationsSummary = dev
        }
        let fetchedStrikes = await strikesTask
        self.upcomingStrikes = fetchedStrikes.filter { $0.isUpcoming(daysAhead: 7, calendar: TimeFormatterUtil.turinCalendar) }
        // Load stop index after line index so cachedIndex orders stop passages (Metro first).
        if let stops = try? await repository.loadStopIndex(forceRefresh: force) {
            self.stopIndex = stops
            var routeMap: [String: [String]] = [:]
            routeMap.reserveCapacity(stops.stops.count)
            for item in stops.stops {
                var seen = Set<String>()
                var uniqueRoutes: [String] = []
                for p in item.passages where seen.insert(p.routeId).inserted {
                    uniqueRoutes.append(p.routeId)
                }
                routeMap[item.stop.id] = uniqueRoutes
            }
            self.stopRoutesByStopId = routeMap
            self.recomputeNearbyStops(force: true)
        }
        isLoadingIndex = false
        return succeeded
    }

    private func recomputeNearbyStops(force: Bool = false) {
        guard hasLiveLocation, !stopIndex.stops.isEmpty else {
            if !nearbyStops.isEmpty { nearbyStops = [] }
            return
        }
        if !force, let anchor = lastNearbyAnchor, anchor.distance(to: userCoordinate) <= 40.0, !nearbyStops.isEmpty {
            return
        }
        lastNearbyAnchor = userCoordinate
        let hits = stopIndex.nearbyStops(near: userCoordinate, maxDistanceMeters: 550.0, limit: 4)
        nearbyStops = hits.map { hit in
            var seen = Set<String>()
            let rids = hit.item.passages.compactMap { seen.insert($0.routeId).inserted ? $0.routeId : nil }
            return NearbyStopEntry(stop: hit.item.stop, routeIds: rids, distanceMeters: hit.distanceMeters)
        }
    }

    func stopServiceStatus(stopId: String, knownLines: [String] = []) -> StopServiceStatus {
        guard let summary = deviationsSummary else { return .regular }
        var routeIds = stopRoutesByStopId[stopId] ?? []
        if !knownLines.isEmpty {
            var seen = Set(routeIds)
            for l in knownLines where seen.insert(l).inserted {
                routeIds.append(l)
            }
        }
        guard !routeIds.isEmpty else { return .regular }
        return summary.stopServiceStatus(
            stopId: stopId,
            servingRouteIds: routeIds,
            lineDisplayName: { [lineShortNameByRouteId] rid in
                lineShortNameByRouteId[rid] ?? RouteKeyNormalizer.normalize(rid)
            }
        )
    }

    func displayShortName(forRouteId routeId: String) -> String {
        lineShortNameByRouteId[routeId] ?? RouteKeyNormalizer.normalize(routeId)
    }

    func findLine(matching rawName: String) -> TransitLine? {
        if let exact = lines.first(where: { $0.routeId.caseInsensitiveCompare(rawName) == .orderedSame || $0.shortName.caseInsensitiveCompare(rawName) == .orderedSame }) {
            return exact
        }
        return lines.first(where: { RouteKeyNormalizer.matches($0.shortName, rawName) || RouteKeyNormalizer.matches($0.routeId, rawName) })
    }

    var liveTrackedLineName: String? {
        guard let rid = liveTrackedLineRouteId else { return nil }
        return displayShortName(forRouteId: rid)
    }

    func stopAllLiveVehicles() {
        showLiveVehicles = false
        liveTrackedLineRouteId = nil
        stopVehiclePolling()
        liveVehicles = []
        liveFeedOff = false
        liveVehiclesError = nil
    }

    func hasActiveDeviation(routeId: String) -> Bool {
        if deviationsSummary?.hasDeviation(routeId: routeId) == true { return true }
        return discoveredDeviatedRouteIds.contains(routeId)
    }

    var totalDeviatedLinesCount: Int {
        var ids = discoveredDeviatedRouteIds
        if let byRoute = deviationsSummary?.byRoute {
            for (k, v) in byRoute where v.hasActiveDeviation {
                ids.insert(k)
            }
        }
        return ids.count
    }

    func clearMapSelection() {
        selectedLineStatus = nil
        selectedLineDirectionFilter = nil
        selectedTripOption = nil
        fullRouteBackgroundLines = []
        activeTripSegmentLines = []
        tripRouteColorsByNormalizedKey = [:]
        showLiveVehicles = false
        liveTrackedLineRouteId = nil
        stopVehiclePolling()
        liveVehicles = []
    }

    /// Safely presents or transitions to a modal sheet without UIKit presentation conflicts.
    func presentModal(_ route: SelectedSheetRoute) {
        modalTransitionTask?.cancel()
        modalTransitionTask = nil
        if activeModal == nil {
            isTransitioningModal = false
            activeModal = route
            return
        }
        if activeModal?.id == route.id {
            isTransitioningModal = false
            return
        }
        isTransitioningModal = true
        activeModal = nil
        modalTransitionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled, let self else { return }
            self.activeModal = route
            self.isTransitioningModal = false
        }
    }

    func dismissModal() {
        modalTransitionTask?.cancel()
        modalTransitionTask = nil
        isTransitioningModal = false
        activeModal = nil
    }

    func openDeviatedLinesFilter() {
        dismissModal()
        homeSelectedTab = .allLines
        homeLineModeFilter = .deviated
        homeSheetDetent = .expanded
        requestDeviatedLinesFilterTrigger += 1
    }

    func openQRScanner() {
        presentModal(.qrScanner)
    }

    /// Resolves a GTT stop code scanned from a QR code (or typed manually) and opens its stop sheet.
    @discardableResult
    func openStopByQRCode(_ code: String) async -> Bool {
        let clean = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }

        if stopIndex.stops.isEmpty {
            _ = await refreshIndex(force: false)
        }

        if guidance == nil {
            clearMapSelection()
        }

        if let match = stopIndex.stops.first(where: { $0.stop.code == clean }) {
            focusMap(on: [match.stop.coordinate])
            presentModal(.stop(match.stop))
            return true
        }
        if let fav = favoriteStops.first(where: { $0.code == clean }) {
            let stop = TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate)
            focusMap(on: [stop.coordinate])
            presentModal(.stop(stop))
            return true
        }
        // Fallback: open palina directly so live GTT arrivals can still be queried by palina code.
        let directStop = TransitStop(id: clean, code: clean, name: "Palina \(clean)", coordinate: .turinCenter)
        presentModal(.stop(directStop))
        return true
    }

    func handleDeepLink(_ url: URL) {
        if let qrCode = GTTStopQRParser.extractStopCode(from: url.absoluteString),
           url.scheme?.lowercased() != "deviato" {
            Task { _ = await openStopByQRCode(qrCode) }
            return
        }
        guard url.scheme == "deviato" else { return }
        switch url.host {
        case "guidance":
            expandGuidance()
        case "qr":
            presentModal(.qrScanner)
        case "widget-setup":
            presentModal(.unifiedSearch(pickingOrigin: false, savingFavoritePreset: "WIDGET"))
        case "stop":
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let code = comps?.queryItems?.first(where: { $0.name == "code" || $0.name == "palina" })?.value
            let idParam = comps?.queryItems?.first(where: { $0.name == "id" })?.value
            let nameParam = comps?.queryItems?.first(where: { $0.name == "name" })?.value?.removingPercentEncoding

            Task { @MainActor in
                if stopIndex.stops.isEmpty {
                    _ = await refreshIndex(force: false)
                }
                if guidance == nil {
                    clearMapSelection()
                }
                // Priority 1: Exact palina CODE match (prevents code "40" matching stop id "40").
                if let code, !code.isEmpty,
                   let byCode = stopIndex.stops.first(where: { $0.stop.code == code }) {
                    focusMap(on: [byCode.stop.coordinate])
                    presentModal(.stop(byCode.stop))
                    return
                }
                if let code, !code.isEmpty,
                   let fav = favoriteStops.first(where: { $0.code == code }) {
                    let s = TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate)
                    focusMap(on: [s.coordinate])
                    presentModal(.stop(s))
                    return
                }
                if let idParam, !idParam.isEmpty,
                   let byId = stopIndex.stops.first(where: { $0.stop.id == idParam }) {
                    focusMap(on: [byId.stop.coordinate])
                    presentModal(.stop(byId.stop))
                    return
                }
                if let code, !code.isEmpty {
                    let fallbackStop = TransitStop(
                        id: idParam ?? code,
                        code: code,
                        name: (nameParam?.isEmpty == false ? nameParam! : "Palina \(code)"),
                        coordinate: .turinCenter
                    )
                    presentModal(.stop(fallbackStop))
                }
            }
        default:
            dismissModal()
        }
    }

    // MARK: - Line Inspection & Multi-Line Live Vehicles

    func selectLineOnMap(_ line: TransitLine) async {
        if let status = try? await repository.loadLineStatus(line: line) {
            if status.hasActiveDeviation {
                discoveredDeviatedRouteIds.insert(line.routeId)
            }
            if guidance == nil {
                selectedTripOption = nil
                fullRouteBackgroundLines = []
                activeTripSegmentLines = []
                tripRouteColorsByNormalizedKey = [:]
            }
            selectedLineStatus = status
            selectedLineDirectionFilter = nil
            let pts = status.shapes.flatMap(\.points)
            if !pts.isEmpty {
                focusMap(on: pts)
            }
        }
    }

    func clearSelectedLine() {
        selectedLineStatus = nil
        selectedLineDirectionFilter = nil
        stopVehiclePolling()
        liveVehicles = []
        showLiveVehicles = false
        liveTrackedLineRouteId = nil
    }

    func isLiveTracking(line: TransitLine) -> Bool {
        showLiveVehicles && liveTrackedLineRouteId == line.routeId
    }

    /// Toggles live vehicle tracking for a line. Returns `true` if live tracking was turned ON.
    @discardableResult
    func toggleLiveVehicles(for line: TransitLine) -> Bool {
        if isLiveTracking(line: line) {
            showLiveVehicles = false
            liveTrackedLineRouteId = nil
            stopVehiclePolling()
            liveVehicles = []
            return false
        } else {
            showLiveVehicles = true
            liveTrackedLineRouteId = line.routeId
            startVehiclePolling(routeIds: [line.routeId])
            if selectedLineStatus?.line.routeId != line.routeId {
                Task { await selectLineOnMap(line) }
            }
            return true
        }
    }

    /// Polls ALL routes in `routeIds` simultaneously every 15 seconds (e.g. all bus/tram lines in an itinerary).
    func startVehiclePolling(routeIds: Set<String>) {
        stopVehiclePolling()
        liveVehiclesError = nil
        livePollingRouteIds = routeIds
        guard !routeIds.isEmpty else {
            liveVehicles = []
            return
        }
        vehiclePollingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let snapshot = try await self.liveClient.fetchVehicles(routeIds: routeIds)
                    self.liveVehicles = snapshot.matching
                    self.liveFeedOff = snapshot.feedIsOff
                    self.liveVehiclesError = nil
                } catch {
                    self.liveVehiclesError = "Connessione assente"
                }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func retryLiveVehiclePolling() {
        if let rid = liveTrackedLineRouteId {
            startVehiclePolling(routeIds: [rid])
        } else if let option = guidance?.option ?? selectedTripOption {
            startVehiclePolling(routeIds: liveRouteIds(for: option))
        }
    }

    func stopVehiclePolling() {
        vehiclePollingTask?.cancel()
        vehiclePollingTask = nil
        livePollingRouteIds = []
    }

    private func liveRouteIds(for option: TripOption) -> Set<String> {
        var ids = Set<String>()
        for leg in option.transitLegs {
            if let line = leg.line, !line.isMetro {
                ids.insert(line.routeId)
            }
            for alt in leg.alternativeLines where !alt.isMetro {
                ids.insert(alt.routeId)
            }
        }
        return ids
    }

    // MARK: - Search & Trip Planning

    func swapOriginAndDestination() {
        let currentOrigin = originPlace ?? PlaceSelection(
            id: "current-location",
            name: hasLiveLocation ? "La tua posizione" : "Torino Centro",
            subtitle: nil,
            coordinate: userCoordinate,
            stop: nil
        )
        let currentDest = destinationPlace
        originPlace = currentDest
        destinationPlace = currentOrigin
        Task { await computeTrips() }
    }

    func startDirections(to stop: TransitStop) {
        let place = PlaceSelection(
            id: "stop-\(stop.id)",
            name: stop.cleanName,
            subtitle: stop.code.map { "Palina \($0)" },
            coordinate: stop.coordinate,
            stop: stop
        )
        applyPlaceSelection(place, pickingOrigin: false)
    }

    func startDirections(to savedPlace: SavedPlace) {
        let place = PlaceSelection(
            id: savedPlace.id,
            name: savedPlace.label,
            subtitle: savedPlace.address,
            coordinate: savedPlace.coordinate,
            stop: savedPlace.stopId.map {
                TransitStop(id: $0, code: savedPlace.stopCode, name: savedPlace.label, coordinate: savedPlace.coordinate)
            }
        )
        applyPlaceSelection(place, pickingOrigin: false)
    }

    func openDestinationSearch() {
        presentModal(.unifiedSearch(pickingOrigin: false, savingFavoritePreset: nil))
    }

    func openSearchToAddFavorite(presetLabel: String? = nil) {
        presentModal(.unifiedSearch(pickingOrigin: false, savingFavoritePreset: presetLabel ?? "Preferito"))
    }

    func applyPlaceSelection(_ place: PlaceSelection, pickingOrigin: Bool, openPlanner: Bool = true) {
        recordRecentPlace(place)
        if pickingOrigin {
            originPlace = place
        } else {
            destinationPlace = place
        }
        if openPlanner && activeModal != .tripPlanner {
            presentModal(.tripPlanner)
        }
        if destinationPlace != nil {
            Task { await computeTrips() }
        }
    }

    func computeTrips() async {
        guard let dest = destinationPlace else { return }
        let originCoord = originPlace?.coordinate ?? userCoordinate
        let originName = originPlace?.name ?? (hasLiveLocation ? "La tua posizione" : "Torino Centro")

        let requestId = UUID()
        activePlanningRequestId = requestId
        isPlanningTrips = true
        let effectiveDate = plannedDepartureDate ?? Date()
        let effectiveMode: QueryTimeMode = plannedDepartureDate == nil ? .departNow : queryTimeMode
        let results = await planner.planTrips(
            from: originCoord,
            originName: originName,
            to: dest.coordinate,
            destinationName: dest.name,
            at: effectiveDate,
            timeMode: effectiveMode,
            preferLessWalking: preferLessWalking,
            avoidDeviations: avoidDeviations,
            includeScheduledTrips: includeScheduledTrips,
            calendar: TimeFormatterUtil.turinCalendar
        )
        guard activePlanningRequestId == requestId else { return }
        for opt in results {
            for leg in opt.transitLegs where leg.hasDeviation {
                if let rid = leg.line?.routeId {
                    discoveredDeviatedRouteIds.insert(rid)
                }
            }
        }
        plannedOptions = results
        isPlanningTrips = false

        if let first = results.first {
            selectTripOption(first)
        }
    }

    func selectTripOption(_ option: TripOption) {
        selectedTripOption = option
        rebuildPrecomputedTripLines(for: option)
        focusMap(on: option.legs.flatMap(\.points))

        // Poll ALL non-metro bus/tram lines (including corridor alternatives) so every bus you need is visible live!
        startVehiclePolling(routeIds: liveRouteIds(for: option))

        Task {
            await loadFullRouteBackgroundShapes(for: option)
            await resolveWalkingRoutes(for: option)
        }
    }

    func setInspectedDepartureOverlay(_ overlay: InspectedDepartureMapOverlay) {
        inspectedDepartureOverlay = overlay
        let coords = overlay.shape.points.isEmpty ? [overlay.boardingStop.coordinate] : overlay.shape.points
        focusMap(on: coords)

        if !overlay.line.isMetro {
            var routeIds: Set<String> = [overlay.line.routeId]
            if let option = guidance?.option ?? selectedTripOption {
                routeIds.formUnion(liveRouteIds(for: option))
            }
            if !livePollingRouteIds.isSuperset(of: routeIds) {
                startVehiclePolling(routeIds: routeIds)
            }
        }
    }

    func clearInspectedDepartureOverlay() {
        inspectedDepartureOverlay = nil
    }

    /// Precomputes active segment polylines & per-line colors once (zero work in Map `body`).
    private func rebuildPrecomputedTripLines(for option: TripOption) {
        var segs: [PrecomputedMapLine] = []
        var colorMap: [String: Color] = [:]
        var transitIdx = 0

        for leg in option.legs {
            if leg.type == .walk {
                let coords = walkingPolylinesByLegId[leg.id] ?? leg.points.map(\.clCoordinate)
                if coords.count >= 2 {
                    segs.append(
                        PrecomputedMapLine(
                            id: "seg-\(leg.id)",
                            coordinates: coords,
                            color: DeviaToTheme.walkSlate,
                            lineWidth: 4,
                            opacity: 0.9,
                            isDashed: true
                        )
                    )
                }
            } else if leg.points.count >= 2 {
                let c = DeviaToTheme.tripLegColor(transitIndex: transitIdx, line: leg.line, hasDeviation: leg.hasDeviation).color
                if let key = leg.line?.normalizedKey {
                    colorMap[key] = c
                }
                segs.append(
                    PrecomputedMapLine(
                        id: "seg-\(leg.id)",
                        coordinates: leg.points.map(\.clCoordinate),
                        color: c,
                        lineWidth: 6.5,
                        opacity: 1.0,
                        isDashed: false
                    )
                )
                transitIdx += 1
            }
        }
        activeTripSegmentLines = segs
        tripRouteColorsByNormalizedKey = colorMap
    }

    /// Loads the FULL end-to-end bus route shapes for every transit leg in `option`
    /// and stores them with subtle opacity (0.24) so the user sees where approaching buses come from.
    private func loadFullRouteBackgroundShapes(for option: TripOption) async {
        let transitLegs = option.transitLegs
        let repo = repository
        let loaded: [PrecomputedMapLine] = await withTaskGroup(of: PrecomputedMapLine?.self) { group in
            for (idx, leg) in transitLegs.enumerated() {
                guard let line = leg.line else { continue }
                let color = DeviaToTheme.tripLegColor(transitIndex: idx, line: line, hasDeviation: leg.hasDeviation).color
                let dir = leg.directionId
                group.addTask {
                    guard let shapes = try? await repo.loadShapes(routeId: line.routeId) else { return nil }
                    let chosen = shapes.first(where: { dir != nil && $0.directionId == dir })
                        ?? shapes.max(by: { $0.tripCount < $1.tripCount })
                    guard let chosen, chosen.points.count >= 2 else { return nil }
                    return PrecomputedMapLine(
                        id: "full-\(line.routeId)-\(idx)",
                        coordinates: chosen.points.map(\.clCoordinate),
                        color: color,
                        lineWidth: 3.5,
                        opacity: 0.24,
                        isDashed: false
                    )
                }
            }
            var out: [PrecomputedMapLine] = []
            for await item in group {
                if let item { out.append(item) }
            }
            return out
        }
        // Only apply if this option is still active.
        if (guidance?.option.id ?? selectedTripOption?.id) == option.id {
            fullRouteBackgroundLines = loaded
        }
    }

    /// Computes all walking legs in parallel via Apple `MKDirections(.walking)`.
    func resolveWalkingRoutes(for option: TripOption) async {
        let walkLegs = option.legs.filter { leg in
            leg.type == .walk &&
            walkingPolylinesByLegId[leg.id] == nil &&
            leg.points.count >= 2 &&
            (leg.points.first?.distance(to: leg.points.last!) ?? 0) > 25
        }
        guard !walkLegs.isEmpty else { return }

        let resolved: [(String, [CLLocationCoordinate2D])] = await withTaskGroup(of: (String, [CLLocationCoordinate2D])?.self) { group in
            for leg in walkLegs {
                guard let start = leg.points.first, let end = leg.points.last else { continue }
                let legId = leg.id
                group.addTask {
                    let req = MKDirections.Request()
                    req.source = MKMapItem(placemark: MKPlacemark(coordinate: start.clCoordinate))
                    req.destination = MKMapItem(placemark: MKPlacemark(coordinate: end.clCoordinate))
                    req.transportType = .walking
                    let directions = MKDirections(request: req)
                    guard let response = try? await directions.calculate(),
                          let route = response.routes.first else { return nil }
                    let count = route.polyline.pointCount
                    var coords = Array(repeating: kCLLocationCoordinate2DInvalid, count: count)
                    route.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
                    return (legId, coords)
                }
            }
            var out: [(String, [CLLocationCoordinate2D])] = []
            for await pair in group {
                if let pair { out.append(pair) }
            }
            return out
        }

        for (id, coords) in resolved {
            walkingPolylinesByLegId[id] = coords
        }
        if let active = guidance?.option ?? selectedTripOption, active.id == option.id {
            rebuildPrecomputedTripLines(for: active)
        }
    }

    // MARK: - Active Persistent Guidance (GPS-Driven + Background Live Activity + Multi-Line Vehicles)

    func startGuidance(with option: TripOption) {
        selectedTripOption = option
        selectedLineStatus = nil
        let tracker = GuidanceTracker(option: option)
        guidanceTracker = tracker
        lastLiveActivityUpdateAt = Date()
        isFetchingGuidanceReroute = false
        guidance = ActiveGuidanceState(option: option, currentStepIndex: 0, isCollapsed: false)
        dismissModal()
        rebuildPrecomputedTripLines(for: option)
        GuidanceLiveActivityManager.start(option: option, stepIndex: 0, snapshot: nil)
        focusCurrentGuidanceLeg()

        if locationAuthStatus == .authorizedWhenInUse || locationAuthStatus == .authorizedAlways {
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.showsBackgroundLocationIndicator = true
            locationManager.pausesLocationUpdatesAutomatically = false
            locationManager.startUpdatingLocation()
        } else {
            requestLocationPermissionIfNeeded()
        }

        startVehiclePolling(routeIds: liveRouteIds(for: option))

        Task {
            await loadStopsForGuidanceTracker(option: option)
            await loadFullRouteBackgroundShapes(for: option)
            await resolveWalkingRoutes(for: option)
        }
    }

    private func loadStopsForGuidanceTracker(option: TripOption) async {
        let transitLegs = option.transitLegs
        let repo = repository
        let resolved: [(String, [TransitStop])] = await withTaskGroup(of: (String, [TransitStop])?.self) { group in
            for leg in transitLegs {
                guard let line = leg.line,
                      let fromStop = leg.fromStop,
                      let toStop = leg.toStop else { continue }
                let legId = leg.id
                let dir = leg.directionId
                group.addTask {
                    let shapes = (try? await repo.loadShapes(routeId: line.routeId)) ?? []
                    let matched = shapes.first { shape in
                        (dir == nil || shape.directionId == dir) &&
                        shape.stops.contains(where: { $0.id == fromStop.id }) &&
                        shape.stops.contains(where: { $0.id == toStop.id })
                    } ?? shapes.first { shape in
                        shape.stops.contains(where: { $0.id == fromStop.id }) &&
                        shape.stops.contains(where: { $0.id == toStop.id })
                    }
                    guard let matched,
                          let oIdx = matched.stops.firstIndex(where: { $0.id == fromStop.id }),
                          let dIdx = matched.stops.firstIndex(where: { $0.id == toStop.id }),
                          oIdx < dIdx else {
                        return nil
                    }
                    return (legId, Array(matched.stops[oIdx...dIdx]))
                }
            }
            var out: [(String, [TransitStop])] = []
            for await item in group {
                if let item { out.append(item) }
            }
            return out
        }

        guard (guidance?.option.id) == option.id else { return }
        for (legId, stops) in resolved {
            guidanceTracker?.updateStops(stops, forLegId: legId)
        }
    }

    func nextGuidanceStep() {
        guard var state = guidance, state.canGoNext else { return }
        state.currentStepIndex += 1
        state.snapshot = nil
        guidanceTracker?.setManualStep(state.currentStepIndex)
        guidance = state
        GuidanceLiveActivityManager.update(option: state.option, stepIndex: state.currentStepIndex)
        focusCurrentGuidanceLeg()
    }

    func previousGuidanceStep() {
        guard var state = guidance, state.canGoBack else { return }
        state.currentStepIndex -= 1
        state.snapshot = nil
        guidanceTracker?.setManualStep(state.currentStepIndex)
        guidance = state
        GuidanceLiveActivityManager.update(option: state.option, stepIndex: state.currentStepIndex)
        focusCurrentGuidanceLeg()
    }

    func selectGuidanceStep(_ index: Int) {
        guard var state = guidance, index >= 0, index < state.option.legs.count else { return }
        state.currentStepIndex = index
        state.snapshot = nil
        guidanceTracker?.setManualStep(index)
        guidance = state
        GuidanceLiveActivityManager.update(option: state.option, stepIndex: index)
        focusCurrentGuidanceLeg()
    }

    func toggleGuidanceCollapse() {
        guidance?.isCollapsed.toggle()
    }

    func expandGuidance() {
        guidance?.isCollapsed = false
        dismissModal()
        focusCurrentGuidanceLeg()
    }

    func stopGuidance() {
        guidance = nil
        guidanceTracker = nil
        isFetchingGuidanceReroute = false
        selectedTripOption = nil
        fullRouteBackgroundLines = []
        activeTripSegmentLines = []
        tripRouteColorsByNormalizedKey = [:]
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false
        locationManager.pausesLocationUpdatesAutomatically = true
        GuidanceLiveActivityManager.end()
        stopVehiclePolling()
        liveVehicles = []
    }

    private func focusCurrentGuidanceLeg() {
        guard let leg = guidance?.currentLeg else { return }
        if !leg.points.isEmpty {
            focusMap(on: leg.points)
        }
    }

    // MARK: - Favorite Addresses, Single-Place History, Stops & Widget

    func saveFavoritePlace(_ place: PlaceSelection, label: String, icon: String) {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = trimmedLabel.isEmpty ? place.name : trimmedLabel
        let item = SavedPlace(
            id: "\(finalLabel.lowercased())-\(Int(place.coordinate.latitude * 10000))-\(Int(place.coordinate.longitude * 10000))",
            label: finalLabel,
            address: place.subtitle ?? place.name,
            coordinate: place.coordinate,
            icon: icon,
            stopCode: place.stop?.code,
            stopId: place.stop?.id
        )
        favoritePlaces.removeAll { $0.label.caseInsensitiveCompare(finalLabel) == .orderedSame }
        favoritePlaces.insert(item, at: 0)
        persistFavoritePlaces()
    }

    func removeFavoritePlace(_ id: String) {
        favoritePlaces.removeAll { $0.id == id }
        persistFavoritePlaces()
    }

    func recordRecentPlace(_ place: PlaceSelection) {
        guard place.id != "current-location" else { return }
        let entry = SavedPlace(
            id: "hist-\(place.name.lowercased())-\(Int(place.coordinate.latitude * 10000))",
            label: place.name,
            address: place.subtitle,
            coordinate: place.coordinate,
            icon: place.stop != nil ? "bus.fill" : "clock.arrow.circlepath",
            stopCode: place.stop?.code,
            stopId: place.stop?.id,
            savedAt: Date()
        )
        recentPlaces.removeAll { $0.label.caseInsensitiveCompare(place.name) == .orderedSame }
        recentPlaces.insert(entry, at: 0)
        if recentPlaces.count > 15 {
            recentPlaces = Array(recentPlaces.prefix(15))
        }
        persistRecentPlaces()
    }

    func removeRecentPlace(_ id: String) {
        recentPlaces.removeAll { $0.id == id }
        persistRecentPlaces()
    }

    func clearRecentPlaces() {
        recentPlaces.removeAll()
        persistRecentPlaces()
    }

    func isJourneySaved(originName: String, destinationName: String) -> Bool {
        savedJourneys.contains {
            $0.originName.caseInsensitiveCompare(originName) == .orderedSame &&
            $0.destinationName.caseInsensitiveCompare(destinationName) == .orderedSame
        }
    }

    func toggleSavedJourney(
        originName: String,
        originCoordinate: GeoCoordinate,
        destinationName: String,
        destinationCoordinate: GeoCoordinate
    ) {
        if let idx = savedJourneys.firstIndex(where: {
            $0.originName.caseInsensitiveCompare(originName) == .orderedSame &&
            $0.destinationName.caseInsensitiveCompare(destinationName) == .orderedSame
        }) {
            savedJourneys.remove(at: idx)
        } else {
            let journey = SavedJourney(
                title: "\(originName) → \(destinationName)",
                originName: originName,
                originCoordinate: originCoordinate,
                destinationName: destinationName,
                destinationCoordinate: destinationCoordinate
            )
            savedJourneys.insert(journey, at: 0)
        }
        persistSavedJourneys()
    }

    func removeSavedJourney(_ id: String) {
        savedJourneys.removeAll { $0.id == id }
        persistSavedJourneys()
    }

    func startSavedJourney(_ journey: SavedJourney) {
        originPlace = PlaceSelection(
            id: "journey-origin-\(journey.id)",
            name: journey.originName,
            subtitle: nil,
            coordinate: journey.originCoordinate,
            stop: nil
        )
        destinationPlace = PlaceSelection(
            id: "journey-dest-\(journey.id)",
            name: journey.destinationName,
            subtitle: nil,
            coordinate: journey.destinationCoordinate,
            stop: nil
        )
        presentModal(.tripPlanner)
        Task { await computeTrips() }
    }

    var savedLines: [TransitLine] {
        lines.filter { savedLineIds.contains($0.routeId) }
    }

    func isLineSaved(_ routeId: String) -> Bool {
        savedLineIds.contains(routeId)
    }

    func toggleSaveLine(_ line: TransitLine) {
        if let idx = savedLineIds.firstIndex(of: line.routeId) {
            savedLineIds.remove(at: idx)
        } else {
            savedLineIds.append(line.routeId)
        }
        UserDefaults.standard.set(savedLineIds, forKey: savedLinesKey)
    }

    func isStopFavorite(_ stopId: String) -> Bool {
        favoriteStops.contains { $0.id == stopId }
    }

    func toggleFavoriteStop(_ stop: TransitStop, lines: [String] = []) {
        if let idx = favoriteStops.firstIndex(where: { $0.id == stop.id }) {
            favoriteStops.remove(at: idx)
            if widgetStopId == stop.id {
                widgetStopId = nil
                UserDefaults.standard.removeObject(forKey: widgetStopIdKey)
            }
        } else {
            favoriteStops.append(
                SavedFavoriteStop(
                    id: stop.id,
                    name: stop.name,
                    code: stop.code,
                    coordinate: stop.coordinate,
                    lines: lines
                )
            )
        }
        persistFavoriteStops()
    }

    func setWidgetStop(_ stop: TransitStop, arrivals: StopArrivalsResponse?) {
        widgetStopId = stop.id
        UserDefaults.standard.set(stop.id, forKey: widgetStopIdKey)

        if !isStopFavorite(stop.id) {
            toggleFavoriteStop(stop, lines: arrivals?.lines.map(\.linea) ?? [])
        }

        let now = Date()
        let items: [WidgetArrivalItem] = (arrivals?.lines ?? []).prefix(6).compactMap { lineArr in
            guard let next = lineArr.nextArrival else { return nil }
            let isMetro = RouteKeyNormalizer.normalize(lineArr.linea) == "M1"
            let matchedLine = findLine(matching: lineArr.linea)
            return WidgetArrivalItem(
                line: lineArr.linea,
                direction: lineArr.direzioneBreve ?? lineArr.direzione,
                eta: next.etaLabel(from: now),
                orario: next.orario,
                isRealtime: isMetro ? false : next.isRealtime,
                colorHex: matchedLine?.colorHex,
                isTram: matchedLine?.isTram
            )
        }

        let payload = WidgetStopPayload(
            id: stop.id,
            name: stop.cleanName,
            code: stop.code,
            lines: arrivals?.lines.map(\.linea),
            updatedAt: Date().ISO8601Format(),
            arrivals: items
        )

        AppGroupStorage.saveWidgetPayload(payload)

        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    func focusMap(on coordinates: [GeoCoordinate]) {
        guard !coordinates.isEmpty else { return }
        cameraFocusRequest = (coordinates: coordinates, id: UUID())
    }

    private func loadPersistedState() {
        let d = UserDefaults.standard
        savedLineIds = d.stringArray(forKey: savedLinesKey) ?? []
        widgetStopId = d.string(forKey: widgetStopIdKey)
        if d.object(forKey: showFavPlacesKey) != nil {
            showFavoritePlacesInSearch = d.bool(forKey: showFavPlacesKey)
        }
        if d.object(forKey: showHistoryKey) != nil {
            showSearchHistory = d.bool(forKey: showHistoryKey)
        }
        if d.object(forKey: includeScheduledKey) != nil {
            includeScheduledTrips = d.bool(forKey: includeScheduledKey)
        }
        if d.object(forKey: preferLessWalkingKey) != nil {
            preferLessWalking = d.bool(forKey: preferLessWalkingKey)
        }
        if d.object(forKey: avoidDeviationsKey) != nil {
            avoidDeviations = d.bool(forKey: avoidDeviationsKey)
        }
        if let rawStyle = d.string(forKey: mapStyleKey), let parsed = MapStyleChoice(rawValue: rawStyle) {
            mapStyleChoice = parsed
        }
        if let data = d.data(forKey: favoriteStopsKey),
           let decoded = try? JSONDecoder().decode([SavedFavoriteStop].self, from: data) {
            favoriteStops = decoded
        }
        if let data = d.data(forKey: favoritePlacesKey),
           let decoded = try? JSONDecoder().decode([SavedPlace].self, from: data) {
            favoritePlaces = decoded
        }
        if let data = d.data(forKey: recentPlacesKey),
           let decoded = try? JSONDecoder().decode([SavedPlace].self, from: data) {
            recentPlaces = decoded
        }
        if let data = d.data(forKey: savedJourneysKey),
           let decoded = try? JSONDecoder().decode([SavedJourney].self, from: data) {
            savedJourneys = decoded
        }
    }

    private func persistFavoriteStops() {
        if let data = try? JSONEncoder().encode(favoriteStops) {
            UserDefaults.standard.set(data, forKey: favoriteStopsKey)
        }
    }

    private func persistFavoritePlaces() {
        if let data = try? JSONEncoder().encode(favoritePlaces) {
            UserDefaults.standard.set(data, forKey: favoritePlacesKey)
        }
    }

    private func persistRecentPlaces() {
        if let data = try? JSONEncoder().encode(recentPlaces) {
            UserDefaults.standard.set(data, forKey: recentPlacesKey)
        }
    }

    private func persistSavedJourneys() {
        if let data = try? JSONEncoder().encode(savedJourneys) {
            UserDefaults.standard.set(data, forKey: savedJourneysKey)
        }
    }
}

extension GeoCoordinate {
    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
#endif
