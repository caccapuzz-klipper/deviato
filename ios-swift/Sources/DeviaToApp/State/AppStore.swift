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
    static func start(option: TripOption, stepIndex: Int) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let dest = option.legs.last?.toName ?? "Destinazione"
        let summary = option.transitLegs.compactMap { $0.line?.shortName }.joined(separator: " → ")
        let attributes = DeviatoGuidanceAttributes(destinationName: dest, routeSummary: summary)
        let state = buildState(option: option, stepIndex: stepIndex)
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

    static func update(option: TripOption, stepIndex: Int) {
        let state = buildState(option: option, stepIndex: stepIndex)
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

    /// Fires ONE local notification ONLY when the user physically approaches a transfer stop (< 120 m).
    static func notifyApproachingTransfer(stopName: String, nextLineName: String, palinaCode: String?) {
        let center = UNUserNotificationCenter.current()
        Task {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            let content = UNMutableNotificationContent()
            content.title = "Cambio imminente a \(stopName)"
            let palina = palinaCode.map { " (Palina \($0))" } ?? ""
            content.body = "Scendi qui e prendi la linea \(nextLineName)\(palina)."
            content.sound = .default
            content.interruptionLevel = .timeSensitive

            let req = UNNotificationRequest(identifier: "deviato_transfer_\(stopName)", content: content, trigger: nil)
            try? await center.add(req)
        }
    }

    private static func buildState(option: TripOption, stepIndex: Int) -> DeviatoGuidanceAttributes.ContentState {
        let safeIdx = max(0, min(stepIndex, max(0, option.legs.count - 1)))
        let leg = option.legs[safeIdx]
        let total = max(1, option.legs.count)
        let progress = Double(safeIdx + 1) / Double(total)
        let arrLabel = option.arrivalTime.map { TimeFormatterUtil.hhmm($0) } ?? "--:--"

        // Find transit index for consistent color.
        var transitIdx = 0
        for (i, l) in option.legs.enumerated() where l.type == .transit {
            if i == safeIdx { break }
            transitIdx += 1
        }

        if leg.type == .walk {
            return DeviatoGuidanceAttributes.ContentState(
                stepIndex: safeIdx,
                totalSteps: total,
                progress: progress,
                lineShortName: "Piedi",
                headline: "Cammina \(leg.durationMinutes) min · \(leg.toName)",
                subtitle: "\(Int(leg.distanceMeters.rounded())) m · Tappa \(safeIdx + 1) di \(total)",
                arrivalTimeLabel: arrLabel,
                isWalk: true,
                legColorHex: "64748B"
            )
        } else {
            let lineName = leg.line?.shortName ?? "GTT"
            let palina = leg.fromStop?.code.map { " (\($0))" } ?? ""
            let dep = leg.departureTimeLabel.map { " · \($0)" } ?? ""
            let colorHex = DeviaToTheme.tripLegColor(transitIndex: transitIdx, line: leg.line, hasDeviation: leg.hasDeviation).hex
            return DeviatoGuidanceAttributes.ContentState(
                stepIndex: safeIdx,
                totalSteps: total,
                progress: progress,
                lineShortName: lineName,
                headline: "\(lineName) → \(leg.toName)",
                subtitle: "Sali a \(leg.fromName)\(palina)\(dep)",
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

// MARK: - Active Guidance State

struct ActiveGuidanceState: Equatable {
    var option: TripOption
    var currentStepIndex: Int = 0
    var isCollapsed: Bool = false

    var currentLeg: TripLeg? {
        guard currentStepIndex >= 0, currentStepIndex < option.legs.count else { return nil }
        return option.legs[currentStepIndex]
    }

    var canGoBack: Bool { currentStepIndex > 0 }
    var canGoNext: Bool { currentStepIndex + 1 < option.legs.count }
}

// MARK: - Location Helper

final class LocationDelegate: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    var onUpdate: ((GeoCoordinate) -> Void)?

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let coord = GeoCoordinate(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
        if coord.isPlausibleInTurin {
            onUpdate?(coord)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Silent fallback to Turin center.
    }
}

// MARK: - Central App Store

enum SelectedSheetRoute: Identifiable, Equatable {
    case line(TransitLine)
    case stop(TransitStop)
    case unifiedSearch(pickingOrigin: Bool, savingFavoritePreset: String? = nil)
    case tripPlanner
    case settings

    var id: String {
        switch self {
        case .line(let l): return "line-\(l.routeId)"
        case .stop(let s): return "stop-\(s.id)"
        case .unifiedSearch(let p, let f): return "search-\(p)-\(f ?? "")"
        case .tripPlanner: return "planner"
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
    var isLoadingIndex = false
    var indexError: String?

    // Saved user data
    var savedLineIds: [String] = []
    var favoriteStops: [SavedFavoriteStop] = []
    var favoritePlaces: [SavedPlace] = []
    var recentPlaces: [SavedPlace] = []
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
    var mapStyleChoice: MapStyleChoice = .standard {
        didSet { UserDefaults.standard.set(mapStyleChoice.rawValue, forKey: mapStyleKey) }
    }
    var selectedLineStatus: LineStatus?
    var selectedLineDirectionFilter: Int? = nil
    var showLiveVehicles = false
    var liveTrackedLineRouteId: String? = nil
    var liveVehicles: [VehicleObservation] = []
    var liveFeedOff = false

    // Precomputed map polylines for 120Hz smooth panning
    var fullRouteBackgroundLines: [PrecomputedMapLine] = []
    var activeTripSegmentLines: [PrecomputedMapLine] = []
    var tripRouteColorsByNormalizedKey: [String: Color] = [:]

    // Trip planning
    var originPlace: PlaceSelection?
    var destinationPlace: PlaceSelection?
    var preferLessWalking = false {
        didSet { UserDefaults.standard.set(preferLessWalking, forKey: preferLessWalkingKey) }
    }
    var isPlanningTrips = false
    var plannedOptions: [TripOption] = []
    var selectedTripOption: TripOption?
    var walkingPolylinesByLegId: [String: [CLLocationCoordinate2D]] = [:]

    // Active persistent guidance
    var guidance: ActiveGuidanceState?
    private var notifiedTransferStopIds: Set<String> = []

    // Single clean root modal sheet
    var activeModal: SelectedSheetRoute?
    var requestDeviatedLinesFilterTrigger = 0
    var collapseSheetTrigger = 0
    var cameraFocusRequest: (coordinates: [GeoCoordinate], id: UUID)?

    private let locationManager = CLLocationManager()
    private let locationDelegate = LocationDelegate()
    private var vehiclePollingTask: Task<Void, Never>?
    private var activePlanningRequestId = UUID()

    private let savedLinesKey = "deviato_saved_lines_v2"
    private let favoriteStopsKey = "deviato_favorite_stops_v2"
    private let favoritePlacesKey = "deviato_favorite_places_v2"
    private let recentPlacesKey = "deviato_recent_places_v2"
    private let widgetStopIdKey = "deviato_widget_stop_id_v2"
    private let showFavPlacesKey = "deviato_setting_show_fav_places"
    private let showHistoryKey = "deviato_setting_show_history"
    private let includeScheduledKey = "deviato_setting_include_scheduled"
    private let mapStyleKey = "deviato_setting_map_style"
    private let preferLessWalkingKey = "deviato_setting_less_walking"

    private init() {
        self.planner = TripPlannerService(repository: repository, liveClient: liveClient)
        loadPersistedState()
        configureLocation()
    }

    // MARK: - Bootstrap & Location

    private func configureLocation() {
        locationDelegate.onUpdate = { [weak self] coord in
            Task { @MainActor in
                guard let self else { return }
                self.userCoordinate = coord
                self.hasLiveLocation = true
                self.checkTransferProximity(userCoord: coord)
            }
        }
        locationManager.delegate = locationDelegate
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
    }

    private func checkTransferProximity(userCoord: GeoCoordinate) {
        guard let g = guidance,
              let curLeg = g.currentLeg,
              curLeg.type == .transit,
              let alightStop = curLeg.toStop else { return }

        // Check if there is a subsequent transit leg (a transfer!).
        let remaining = g.option.legs.dropFirst(g.currentStepIndex + 1)
        guard let nextTransit = remaining.first(where: { $0.type == .transit }),
              let nextLineName = nextTransit.line?.shortName else { return }

        if userCoord.distance(to: alightStop.coordinate) <= 120.0 && !notifiedTransferStopIds.contains(alightStop.id) {
            notifiedTransferStopIds.insert(alightStop.id)
            GuidanceLiveActivityManager.notifyApproachingTransfer(
                stopName: alightStop.name,
                nextLineName: nextLineName,
                palinaCode: nextTransit.fromStop?.code
            )
        }
    }

    func requestLocationRecenter() {
        locationManager.requestLocation()
        focusMap(on: [userCoordinate])
    }

    func bootstrap() async {
        guard lines.isEmpty else { return }
        await refreshIndex(force: false)
    }

    func refreshIndex(force: Bool) async {
        isLoadingIndex = true
        indexError = nil
        async let idxTask = try? repository.loadLineIndex(forceRefresh: force)
        async let devTask = repository.loadDeviationsSummary(forceRefresh: force)
        async let stopsTask = try? repository.loadStopIndex(forceRefresh: force)

        if let idx = await idxTask {
            self.lines = idx.lines
            self.dataUpdatedAt = idx.generatedAt
        } else if self.lines.isEmpty {
            self.indexError = "Impossibile caricare l'elenco linee GTT."
        }
        if let dev = await devTask {
            self.deviationsSummary = dev
        }
        if let stops = await stopsTask {
            self.stopIndex = stops
        }
        isLoadingIndex = false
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

    func handleDeepLink(_ url: URL) {
        guard url.scheme == "deviato" else { return }
        switch url.host {
        case "guidance":
            expandGuidance()
        case "stop":
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let code = comps?.queryItems?.first(where: { $0.name == "code" })?.value
            let idParam = comps?.queryItems?.first(where: { $0.name == "id" })?.value
            let nameParam = comps?.queryItems?.first(where: { $0.name == "name" })?.value?.removingPercentEncoding

            // Clear stale route overlays when jumping to a specific stop from Widget.
            if guidance == nil {
                clearMapSelection()
            }

            // Priority 1: Exact palina CODE match (prevents code "40" matching stop id "40" = Pianezza!).
            if let code, !code.isEmpty,
               let byCode = stopIndex.stops.first(where: { $0.stop.code == code }) {
                focusMap(on: [byCode.stop.coordinate])
                activeModal = .stop(byCode.stop)
                return
            }
            if let code, !code.isEmpty,
               let fav = favoriteStops.first(where: { $0.code == code }) {
                let s = TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate)
                focusMap(on: [s.coordinate])
                activeModal = .stop(s)
                return
            }
            if let idParam, !idParam.isEmpty,
               let byId = stopIndex.stops.first(where: { $0.stop.id == idParam }) {
                focusMap(on: [byId.stop.coordinate])
                activeModal = .stop(byId.stop)
                return
            }
            if let code, !code.isEmpty {
                // Cold-start fallback before fermate.json finishes loading
                let fallbackStop = TransitStop(
                    id: idParam ?? code,
                    code: code,
                    name: (nameParam?.isEmpty == false ? nameParam! : "Palina \(code)"),
                    coordinate: .turinCenter
                )
                activeModal = .stop(fallbackStop)
            }
        default:
            activeModal = nil
        }
    }

    // MARK: - Line Inspection & Multi-Line Live Vehicles

    func selectLineOnMap(_ line: TransitLine) async {
        if let status = try? await repository.loadLineStatus(line: line) {
            if status.hasActiveDeviation {
                discoveredDeviatedRouteIds.insert(line.routeId)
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
            Task { await selectLineOnMap(line) }
            return true
        }
    }

    /// Polls ALL routes in `routeIds` simultaneously every 15 seconds (e.g. all bus/tram lines in an itinerary).
    func startVehiclePolling(routeIds: Set<String>) {
        stopVehiclePolling()
        guard !routeIds.isEmpty else {
            liveVehicles = []
            return
        }
        vehiclePollingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                if let snapshot = try? await self.liveClient.fetchVehicles(routeIds: routeIds) {
                    self.liveVehicles = snapshot.matching
                    self.liveFeedOff = snapshot.feedIsOff
                }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func stopVehiclePolling() {
        vehiclePollingTask?.cancel()
        vehiclePollingTask = nil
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
            name: stop.name,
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
        activeModal = .unifiedSearch(pickingOrigin: false, savingFavoritePreset: nil)
    }

    func openSearchToAddFavorite(presetLabel: String? = nil) {
        activeModal = .unifiedSearch(pickingOrigin: false, savingFavoritePreset: presetLabel ?? "Preferito")
    }

    func applyPlaceSelection(_ place: PlaceSelection, pickingOrigin: Bool, openPlanner: Bool = true) {
        recordRecentPlace(place)
        if pickingOrigin {
            originPlace = place
        } else {
            destinationPlace = place
        }
        if openPlanner && activeModal != .tripPlanner {
            activeModal = .tripPlanner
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
        let results = await planner.planTrips(
            from: originCoord,
            originName: originName,
            to: dest.coordinate,
            destinationName: dest.name,
            at: Date(),
            preferLessWalking: preferLessWalking,
            includeScheduledTrips: includeScheduledTrips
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

        // Poll ALL non-metro bus/tram lines in this trip so every bus you need is visible live!
        let liveRouteIds = Set(option.transitLegs.compactMap { leg -> String? in
            guard let line = leg.line, !line.isMetro else { return nil }
            return line.routeId
        })
        startVehiclePolling(routeIds: liveRouteIds)

        Task {
            await loadFullRouteBackgroundShapes(for: option)
            await resolveWalkingRoutes(for: option)
        }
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

    // MARK: - Active Persistent Guidance (Silent Live Activity + Multi-Line Live Vehicles)

    func startGuidance(with option: TripOption) {
        notifiedTransferStopIds.removeAll()
        selectedTripOption = option
        selectedLineStatus = nil
        guidance = ActiveGuidanceState(option: option, currentStepIndex: 0, isCollapsed: false)
        activeModal = nil
        rebuildPrecomputedTripLines(for: option)
        GuidanceLiveActivityManager.start(option: option, stepIndex: 0)
        focusCurrentGuidanceLeg()

        let liveRouteIds = Set(option.transitLegs.compactMap { leg -> String? in
            guard let line = leg.line, !line.isMetro else { return nil }
            return line.routeId
        })
        startVehiclePolling(routeIds: liveRouteIds)

        Task {
            await loadFullRouteBackgroundShapes(for: option)
            await resolveWalkingRoutes(for: option)
        }
    }

    func nextGuidanceStep() {
        guard var state = guidance, state.canGoNext else { return }
        state.currentStepIndex += 1
        guidance = state
        GuidanceLiveActivityManager.update(option: state.option, stepIndex: state.currentStepIndex)
        focusCurrentGuidanceLeg()
    }

    func previousGuidanceStep() {
        guard var state = guidance, state.canGoBack else { return }
        state.currentStepIndex -= 1
        guidance = state
        GuidanceLiveActivityManager.update(option: state.option, stepIndex: state.currentStepIndex)
        focusCurrentGuidanceLeg()
    }

    func selectGuidanceStep(_ index: Int) {
        guard var state = guidance, index >= 0, index < state.option.legs.count else { return }
        state.currentStepIndex = index
        guidance = state
        GuidanceLiveActivityManager.update(option: state.option, stepIndex: index)
        focusCurrentGuidanceLeg()
    }

    func toggleGuidanceCollapse() {
        guidance?.isCollapsed.toggle()
    }

    func expandGuidance() {
        guidance?.isCollapsed = false
        activeModal = nil
        focusCurrentGuidanceLeg()
    }

    func stopGuidance() {
        guidance = nil
        selectedTripOption = nil
        fullRouteBackgroundLines = []
        activeTripSegmentLines = []
        tripRouteColorsByNormalizedKey = [:]
        notifiedTransferStopIds.removeAll()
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
            return WidgetArrivalItem(
                line: lineArr.linea,
                direction: lineArr.direzioneBreve ?? lineArr.direzione,
                eta: next.etaLabel(from: now),
                orario: next.orario,
                isRealtime: isMetro ? false : next.isRealtime
            )
        }

        let payload = WidgetStopPayload(
            id: stop.id,
            name: stop.name,
            code: stop.code,
            lines: arrivals?.lines.map(\.linea),
            updatedAt: Date().ISO8601Format(),
            arrivals: items
        )

        if let defaults = UserDefaults(suiteName: GTTConfig.appGroupId),
           let data = try? JSONEncoder().encode(payload) {
            defaults.set(data, forKey: GTTConfig.widgetPayloadKey)
        }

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
}

extension GeoCoordinate {
    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
#endif
