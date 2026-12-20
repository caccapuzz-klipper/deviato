#if os(iOS)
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

// MARK: - Interactive iOS Notification Bridge

enum GuidanceNotificationManager {
    static let categoryId = "DEVIATO_GUIDANCE"
    static let actionNext = "GUIDANCE_NEXT"
    static let actionStop = "GUIDANCE_STOP"
    static let notificationId = "deviato_active_guidance"

    static func registerCategories() {
        let next = UNNotificationAction(
            identifier: actionNext,
            title: "Tappa successiva ›",
            options: []
        )
        let stop = UNNotificationAction(
            identifier: actionStop,
            title: "Termina guida",
            options: [.destructive]
        )
        let category = UNNotificationCategory(
            identifier: categoryId,
            actions: [next, stop],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    static func update(option: TripOption, stepIndex: Int) {
        guard stepIndex >= 0, stepIndex < option.legs.count else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            let leg = option.legs[stepIndex]
            let content = UNMutableNotificationContent()
            if leg.type == .walk {
                content.title = "🚶 Cammina verso \(leg.toName)"
                content.body = "\(Int(leg.distanceMeters.rounded())) m · ~\(leg.durationMinutes) min (tappa \(stepIndex + 1)/\(option.legs.count))"
            } else {
                let lineName = leg.line?.shortName ?? "Linea"
                let palina = leg.fromStop?.code.map { " (palina \($0))" } ?? ""
                let dir = leg.headsign.map { " verso \($0)" } ?? ""
                content.title = "\(lineName)\(dir)"
                var detail = "Sali a \(leg.fromName)\(palina) · Scendi a \(leg.toName)"
                if let dep = leg.departureTimeLabel {
                    detail += " · \(dep)"
                }
                if let check = leg.transferCheck, let margin = check.marginMinutes {
                    detail += " · cambio \(margin >= 0 ? "+\(margin) min" : "perso")"
                }
                content.body = detail
            }
            content.categoryIdentifier = categoryId
            content.interruptionLevel = .timeSensitive

            let req = UNNotificationRequest(identifier: notificationId, content: content, trigger: nil)
            center.removeDeliveredNotifications(withIdentifiers: [notificationId])
            try? await center.add(req)
        }
    }

    static func clear() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationId])
        center.removeDeliveredNotifications(withIdentifiers: [notificationId])
    }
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

struct PlaceSelection: Equatable, Identifiable {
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
    var dataUpdatedAt: Date?
    var isLoadingIndex = false
    var indexError: String?

    // Saved user data
    var savedLineIds: [String] = []
    var favoriteStops: [SavedFavoriteStop] = []
    var favoritePlaces: [SavedPlace] = []
    var recentPlaces: [SavedPlace] = []
    var widgetStopId: String?
    var savedJourneys: [SavedJourney] = []

    // User-customizable Settings (with Marco's requested defaults)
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
    var liveVehicles: [VehicleObservation] = []
    var liveFeedOff = false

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

    // Active modal sheet on top of HomeMapView
    var activeModal: SelectedSheetRoute?

    // Pending home filter action (e.g. from Settings -> "Linee deviate di oggi")
    var requestDeviatedLinesFilterTrigger = 0

    // Camera trigger
    var cameraFocusRequest: (coordinates: [GeoCoordinate], id: UUID)?

    private let locationManager = CLLocationManager()
    private let locationDelegate = LocationDelegate()
    private var vehiclePollingTask: Task<Void, Never>?
    private var activePlanningRequestId = UUID()

    private let savedLinesKey = "deviato_saved_lines_v2"
    private let favoriteStopsKey = "deviato_favorite_stops_v2"
    private let favoritePlacesKey = "deviato_favorite_places_v2"
    private let recentPlacesKey = "deviato_recent_places_v2"
    private let savedJourneysKey = "deviato_saved_journeys_v2"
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
                self?.userCoordinate = coord
                self?.hasLiveLocation = true
            }
        }
        locationManager.delegate = locationDelegate
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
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
        do {
            let idx = try await repository.loadLineIndex(forceRefresh: force)
            self.lines = idx.lines
            self.dataUpdatedAt = idx.generatedAt
        } catch {
            self.indexError = "Impossibile caricare l'elenco linee GTT."
        }
        if let dev = await repository.loadDeviationsSummary(forceRefresh: force) {
            self.deviationsSummary = dev
        }
        if let stops = try? await repository.loadStopIndex(forceRefresh: force) {
            self.stopIndex = stops
        }
        isLoadingIndex = false
    }

    func handleDeepLink(_ url: URL) {
        guard url.scheme == "deviato" else { return }
        switch url.host {
        case "guidance":
            expandGuidance()
        case "stop":
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if let code = comps?.queryItems?.first(where: { $0.name == "code" || $0.name == "id" })?.value {
                if let match = stopIndex.stops.first(where: { $0.stop.code == code || $0.stop.id == code }) {
                    activeModal = .stop(match.stop)
                } else if let fav = favoriteStops.first(where: { $0.code == code || $0.id == code }) {
                    activeModal = .stop(TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate))
                }
            }
        default:
            activeModal = nil
        }
    }

    // MARK: - Line Inspection & Live Vehicles

    func selectLineOnMap(_ line: TransitLine) async {
        if let status = try? await repository.loadLineStatus(line: line) {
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
    }

    func toggleLiveVehicles(for line: TransitLine) {
        showLiveVehicles.toggle()
        if showLiveVehicles {
            startVehiclePolling(routeId: line.routeId)
        } else {
            stopVehiclePolling()
            liveVehicles = []
        }
    }

    func startVehiclePolling(routeId: String) {
        stopVehiclePolling()
        vehiclePollingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                if let snapshot = try? await self.liveClient.fetchVehicles(routeId: routeId) {
                    self.liveVehicles = snapshot.matching
                    self.liveFeedOff = snapshot.feedIsOff
                }
                try? await Task.sleep(for: .seconds(20))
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

    func openOriginSearch() {
        activeModal = .unifiedSearch(pickingOrigin: true, savingFavoritePreset: nil)
    }

    func openSearchToAddFavorite(presetLabel: String? = nil) {
        activeModal = .unifiedSearch(pickingOrigin: false, savingFavoritePreset: presetLabel ?? "Preferito")
    }

    func applyPlaceSelection(_ place: PlaceSelection, pickingOrigin: Bool) {
        recordRecentPlace(place)
        if pickingOrigin {
            originPlace = place
            activeModal = .tripPlanner
            Task { await computeTrips() }
        } else {
            destinationPlace = place
            activeModal = .tripPlanner
            Task { await computeTrips() }
        }
    }

    // MARK: - Favorite Addresses & Single-Place Search History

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
        // Replace existing entry with same label (e.g. updating "Casa" or "Lavoro").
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

    func openSavedJourney(_ journey: SavedJourney) {
        originPlace = PlaceSelection(
            id: "orig-\(journey.id)",
            name: journey.originName,
            subtitle: nil,
            coordinate: journey.originCoordinate,
            stop: nil
        )
        destinationPlace = PlaceSelection(
            id: "dest-\(journey.id)",
            name: journey.destinationName,
            subtitle: nil,
            coordinate: journey.destinationCoordinate,
            stop: nil
        )
        activeModal = .tripPlanner
        Task { await computeTrips() }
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
        // Discard stale results if a newer trip request was launched while awaiting.
        guard activePlanningRequestId == requestId else { return }
        plannedOptions = results
        selectedTripOption = results.first
        isPlanningTrips = false

        if let first = results.first {
            focusMap(on: first.legs.flatMap(\.points))
            await resolveWalkingRoutes(for: first)
        }
    }

    func selectTripOption(_ option: TripOption) {
        selectedTripOption = option
        focusMap(on: option.legs.flatMap(\.points))
        Task { await resolveWalkingRoutes(for: option) }
    }

    /// Uses Apple `MKDirections(.walking)` so walk legs follow real sidewalks and streets.
    func resolveWalkingRoutes(for option: TripOption) async {
        for leg in option.legs where leg.type == .walk {
            guard walkingPolylinesByLegId[leg.id] == nil,
                  let start = leg.points.first,
                  let end = leg.points.last,
                  start.distance(to: end) > 25 else {
                continue
            }

            let req = MKDirections.Request()
            req.source = MKMapItem(placemark: MKPlacemark(coordinate: start.clCoordinate))
            req.destination = MKMapItem(placemark: MKPlacemark(coordinate: end.clCoordinate))
            req.transportType = .walking

            let directions = MKDirections(request: req)
            if let response = try? await directions.calculate(),
               let route = response.routes.first {
                let count = route.polyline.pointCount
                var coords = Array(repeating: kCLLocationCoordinate2DInvalid, count: count)
                route.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
                walkingPolylinesByLegId[leg.id] = coords
            }
        }
    }

    // MARK: - Active Persistent Guidance

    func startGuidance(with option: TripOption) {
        selectedTripOption = option
        selectedLineStatus = nil
        guidance = ActiveGuidanceState(option: option, currentStepIndex: 0, isCollapsed: false)
        activeModal = nil
        GuidanceNotificationManager.update(option: option, stepIndex: 0)
        focusCurrentGuidanceLeg()
        Task { await resolveWalkingRoutes(for: option) }
    }

    func nextGuidanceStep() {
        guard var state = guidance, state.canGoNext else { return }
        state.currentStepIndex += 1
        guidance = state
        GuidanceNotificationManager.update(option: state.option, stepIndex: state.currentStepIndex)
        focusCurrentGuidanceLeg()
    }

    func previousGuidanceStep() {
        guard var state = guidance, state.canGoBack else { return }
        state.currentStepIndex -= 1
        guidance = state
        GuidanceNotificationManager.update(option: state.option, stepIndex: state.currentStepIndex)
        focusCurrentGuidanceLeg()
    }

    func selectGuidanceStep(_ index: Int) {
        guard var state = guidance, index >= 0, index < state.option.legs.count else { return }
        state.currentStepIndex = index
        guidance = state
        GuidanceNotificationManager.update(option: state.option, stepIndex: index)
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
        GuidanceNotificationManager.clear()
        stopVehiclePolling()
        liveVehicles = []
    }

    private func focusCurrentGuidanceLeg() {
        guard let leg = guidance?.currentLeg else { return }
        if !leg.points.isEmpty {
            focusMap(on: leg.points)
        }
        if leg.type == .transit, let line = leg.line, !line.isMetro {
            startVehiclePolling(routeId: line.routeId)
        }
    }

    // MARK: - Favorites, Journeys & WidgetKit App Group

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

    func saveCurrentJourney() {
        guard let dest = destinationPlace else { return }
        let originName = originPlace?.name ?? "La tua posizione"
        let originCoord = originPlace?.coordinate ?? userCoordinate
        let journey = SavedJourney(
            title: "\(originName) → \(dest.name)",
            originName: originName,
            originCoordinate: originCoord,
            destinationName: dest.name,
            destinationCoordinate: dest.coordinate
        )
        savedJourneys.removeAll { $0.title == journey.title }
        savedJourneys.insert(journey, at: 0)
        if let data = try? JSONEncoder().encode(savedJourneys) {
            UserDefaults.standard.set(data, forKey: savedJourneysKey)
        }
    }

    func removeSavedJourney(_ id: String) {
        savedJourneys.removeAll { $0.id == id }
        if let data = try? JSONEncoder().encode(savedJourneys) {
            UserDefaults.standard.set(data, forKey: savedJourneysKey)
        }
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
}

extension GeoCoordinate {
    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
#endif
