#if os(iOS)
import DeviaToCore
@preconcurrency import MapKit
import SwiftUI
import UIKit

// MARK: - Unified Search Sheet (standalone or pushed inside TripPlannerSheet)

struct UnifiedSearchSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let pickingOrigin: Bool
    var savingFavoritePreset: String? = nil

    var body: some View {
        NavigationStack {
            PlaceSearchListView(
                pickingOrigin: pickingOrigin,
                savingFavoritePreset: savingFavoritePreset,
                onPicked: { selection in
                    if let preset = savingFavoritePreset {
                        if preset == "WIDGET" {
                            if let stop = selection.stop {
                                store.setWidgetStop(stop, arrivals: nil)
                            }
                            dismiss()
                        } else {
                            let icon = preset == "Casa" ? "house.fill" : (preset == "Lavoro" ? "briefcase.fill" : "star.fill")
                            let label = preset == "Preferito" ? selection.name : preset
                            store.saveFavoritePlace(selection, label: label, icon: icon)
                            dismiss()
                        }
                    } else {
                        store.applyPlaceSelection(selection, pickingOrigin: pickingOrigin, openPlanner: true)
                    }
                }
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { dismiss() }
                }
            }
        }
    }
}

/// Zero-friction search view with a FIXED custom TextField (never gets stuck like `.searchable`),
/// auto-focus on open, strict Turin bounding-box filtering, POI support, and urban-first GTT stops.
struct PlaceSearchListView: View {
    @Environment(AppStore.self) private var store
    let pickingOrigin: Bool
    var savingFavoritePreset: String? = nil
    var showQRButton: Bool = true
    let onPicked: (PlaceSelection) -> Void

    @State private var query = ""
    @State private var placeResults: [MKMapItem] = []
    @State private var matchingStops: [SearchableStop] = []
    @State private var isSearchingPlaces = false
    @State private var searchTask: Task<Void, Never>?
    @State private var stopSearchTask: Task<Void, Never>?
    @State private var savedToastText: String?
    @FocusState private var isSearchFocused: Bool

    private var isWidgetMode: Bool { savingFavoritePreset == "WIDGET" }

    private var isQueryEmpty: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            // Always-visible custom search bar (never hidden in scroll, never gets stuck!)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(
                    isWidgetMode ? "Cerca fermata o n° palina (es. 40, Porta Nuova)" : "Indirizzo, piazza, luogo o fermata",
                    text: $query
                )
                .focused($isSearchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                if !query.isEmpty {
                    Button {
                        query = ""
                        placeResults = []
                        matchingStops = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancella testo ricerca")
                } else if showQRButton && savingFavoritePreset == nil {
                    Button {
                        isSearchFocused = false
                        store.openQRScanner()
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DeviaToTheme.interactiveTint)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Scansiona QR code della palina GTT")
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(.systemGroupedBackground))

            List {
                if let toast = savedToastText {
                    Section {
                        Label(toast, systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DeviaToTheme.statusLiveGreen)
                    }
                }

                // Immediate "Posizione attuale" chip when picking origin
                if pickingOrigin && savingFavoritePreset == nil {
                    Section {
                        Button {
                            store.requestLocationPermissionIfNeeded()
                            pickAndDismissKeyboard(
                                PlaceSelection(
                                    id: "current-location",
                                    name: "La tua posizione",
                                    subtitle: "GPS attuale",
                                    coordinate: store.userCoordinate,
                                    stop: nil
                                )
                            )
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "location.fill")
                                    .foregroundStyle(DeviaToTheme.routeOutboundBlue)
                                Text("Posizione attuale")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if store.originPlace == nil || store.originPlace?.id == "current-location" {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(DeviaToTheme.routeOutboundBlue)
                                }
                            }
                        }
                    }
                }

                if isQueryEmpty && savingFavoritePreset == nil && store.showFavoritePlacesInSearch && !store.favoritePlaces.isEmpty {
                    Section("Indirizzi preferiti") {
                        ForEach(store.favoritePlaces) { place in
                            Button {
                                let sel = PlaceSelection(
                                    id: place.id,
                                    name: place.label,
                                    subtitle: place.address,
                                    coordinate: place.coordinate,
                                    stop: place.stopId.map {
                                        TransitStop(id: $0, code: place.stopCode, name: place.label, coordinate: place.coordinate)
                                    }
                                )
                                pickAndDismissKeyboard(sel)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: place.icon)
                                        .foregroundStyle(DeviaToTheme.interactiveTint)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(place.label)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        if let addr = place.address, addr != place.label {
                                            Text(addr)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    store.removeFavoritePlace(place.id)
                                } label: {
                                    Label("Elimina", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                if isQueryEmpty && savingFavoritePreset == nil && store.showSearchHistory && !store.recentPlaces.isEmpty {
                    Section("Cronologia ricerche") {
                        ForEach(store.recentPlaces) { place in
                            Button {
                                let sel = PlaceSelection(
                                    id: place.id,
                                    name: place.label,
                                    subtitle: place.address,
                                    coordinate: place.coordinate,
                                    stop: place.stopId.map {
                                        TransitStop(id: $0, code: place.stopCode, name: place.label, coordinate: place.coordinate)
                                    }
                                )
                                pickAndDismissKeyboard(sel)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: place.icon)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(place.label)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        if let addr = place.address, addr != place.label {
                                            Text(addr)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    store.removeRecentPlace(place.id)
                                } label: {
                                    Label("Rimuovi", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                if isQueryEmpty && savingFavoritePreset != nil {
                    let presetName = savingFavoritePreset ?? "Preferito"
                    let promptText = isWidgetMode
                        ? "Cerca una fermata GTT (per nome o numero palina) e toccala per mostrarla nel Widget Home."
                        : "Cerca l'indirizzo (es. Via Po 14 o Piazza Castello) e toccalo per salvarlo come «\(presetName)»."
                    Section {
                        Text(promptText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                // Places & addresses (strictly filtered inside Turin metro area!)
                if !isWidgetMode && !placeResults.isEmpty {
                    Section("Luoghi e indirizzi a Torino") {
                        ForEach(placeResults, id: \.self) { item in
                            let coord = item.placemark.coordinate
                            let selection = PlaceSelection(
                                id: "\(coord.latitude),\(coord.longitude)-\(item.name ?? "")",
                                name: item.name ?? item.placemark.title ?? "Indirizzo",
                                subtitle: item.placemark.title,
                                coordinate: GeoCoordinate(latitude: coord.latitude, longitude: coord.longitude),
                                stop: nil
                            )
                            HStack(spacing: 10) {
                                Button {
                                    pickAndDismissKeyboard(selection)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "mappin.and.ellipse")
                                            .foregroundStyle(DeviaToTheme.interactiveTint)
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(selection.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            if let sub = selection.subtitle {
                                                Text(sub)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if savingFavoritePreset == nil {
                                    saveAsFavoriteMenu(for: selection)
                                }
                            }
                        }
                    }
                } else if !isWidgetMode && isSearchingPlaces {
                    Section("Luoghi e indirizzi a Torino") {
                        HStack {
                            ProgressView()
                            Text("Ricerca a Torino…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // GTT Stops (urban-first & cleanName!)
                if !matchingStops.isEmpty {
                    Section("Fermate GTT") {
                        ForEach(matchingStops) { item in
                            let clean = item.stop.cleanName
                            let selection = PlaceSelection(
                                id: "stop-\(item.stop.id)",
                                name: clean,
                                subtitle: item.stop.code.map { "Palina \($0)" },
                                coordinate: item.stop.coordinate,
                                stop: item.stop
                            )
                            HStack(spacing: 10) {
                                Button {
                                    pickAndDismissKeyboard(selection)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "bus.fill")
                                            .foregroundStyle(.secondary)
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(clean)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            HStack(spacing: 6) {
                                                if let code = item.stop.code {
                                                    Text("Palina \(code)")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }
                                                let previewLines = previewLineNames(for: item.stop, passages: item.passages)
                                                if !previewLines.isEmpty {
                                                    Text("· \(previewLines.joined(separator: ", "))")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                            }
                                        }
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if savingFavoritePreset == nil {
                                    saveAsFavoriteMenu(for: selection)
                                }
                            }
                        }
                    }
                }
                if !isQueryEmpty && !isSearchingPlaces && placeResults.isEmpty && matchingStops.isEmpty {
                    Section {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text("Nessun risultato a Torino per «\(query.trimmingCharacters(in: .whitespacesAndNewlines))»")
                                .font(.subheadline.weight(.semibold))
                                .multilineTextAlignment(.center)
                            Text(isWidgetMode
                                 ? "Prova con il numero di palina (es. 40) o il nome della fermata."
                                 : "Prova con un altro indirizzo torinese, una piazza o un numero di palina GTT.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                isSearchFocused = true
            }
        }
        .onChange(of: query) { _, newValue in
            scheduleStopSearch(query: newValue)
            if !isWidgetMode {
                scheduleLocalSearch(query: newValue)
            }
        }
    }

    private func scheduleStopSearch(query: String) {
        stopSearchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            matchingStops = []
            return
        }
        let effectiveQuery = GTTStopQRParser.extractStopCode(from: trimmed) ?? trimmed
        let index = store.stopIndex
        let coord = store.userCoordinate
        stopSearchTask = Task {
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            let results = await Task.detached(priority: .userInitiated) {
                index.search(query: effectiveQuery, near: coord, limit: 10)
            }.value
            guard !Task.isCancelled else { return }
            matchingStops = results
        }
    }

    private func previewLineNames(for stop: TransitStop, passages: [RoutePassage]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for p in passages {
            let display = store.displayShortName(forRouteId: p.routeId)
            if seen.insert(display).inserted {
                result.append(display)
                if result.count >= 4 { break }
            }
        }
        return result
    }

    private func pickAndDismissKeyboard(_ selection: PlaceSelection) {
        isSearchFocused = false
        onPicked(selection)
    }

    private var navigationTitleText: String {
        if isWidgetMode { return "Fermata Widget Home" }
        if let preset = savingFavoritePreset { return "Salva \(preset)" }
        return pickingOrigin ? "Da dove parti?" : "Dove vuoi andare?"
    }

    private func saveAsFavoriteMenu(for selection: PlaceSelection) -> some View {
        Menu {
            Button {
                store.saveFavoritePlace(selection, label: "Casa", icon: "house.fill")
                savedToastText = "Salvato come Casa"
            } label: {
                Label("Salva come Casa", systemImage: "house.fill")
            }
            Button {
                store.saveFavoritePlace(selection, label: "Lavoro", icon: "briefcase.fill")
                savedToastText = "Salvato come Lavoro"
            } label: {
                Label("Salva come Lavoro", systemImage: "briefcase.fill")
            }
            Button {
                store.saveFavoritePlace(selection, label: selection.name, icon: "star.fill")
                savedToastText = "Aggiunto agli indirizzi preferiti"
            } label: {
                Label("Salva nei preferiti", systemImage: "star.fill")
            }
        } label: {
            Image(systemName: "star.circle")
                .font(.title3)
                .foregroundStyle(DeviaToTheme.interactiveTint)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Salva \(selection.name) nei preferiti")
    }

    /// Searches Apple MapKit strictly filtering to Turin & first-belt metro area (never Poli RM!).
    private func scheduleLocalSearch(query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            placeResults = []
            isSearchingPlaces = false
            return
        }
        isSearchingPlaces = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }

            let turinRegion = MKCoordinateRegion(
                center: GeoCoordinate.turinCenter.clCoordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.22, longitudeDelta: 0.22)
            )

            func runSearch(_ q: String) async -> [MKMapItem] {
                let req = MKLocalSearch.Request()
                req.naturalLanguageQuery = q
                req.region = turinRegion
                req.resultTypes = [.address, .pointOfInterest]
                guard let response = try? await MKLocalSearch(request: req).start() else { return [] }
                return response.mapItems.filter { item in
                    let c = item.placemark.coordinate
                    return GeoCoordinate(latitude: c.latitude, longitude: c.longitude).isInTurinSearchArea
                }
            }

            var items = await runSearch(trimmed)
            if items.isEmpty && !trimmed.lowercased().contains("torino") {
                items = await runSearch("\(trimmed) Torino")
            }
            guard !Task.isCancelled else { return }
            placeResults = Array(items.prefix(6))
            isSearchingPlaces = false
        }
    }
}

// MARK: - Single-NavigationStack Directions Sheet (62% detent showing live map above!)

private enum PlannerNavRoute: Hashable {
    case pickOrigin
    case pickDestination
    case tripDetail(String)
    case legDepartures(optionId: String, legId: String, transitIndex: Int)
    case departureRun(runId: String, transitIndex: Int, isMetroStatic: Bool)
}

struct TripPlannerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var navPath: [PlannerNavRoute] = []
    @State private var activeDeparturesBoard: LegDeparturesBoard?
    @State private var selectedDetent: PresentationDetent = .fraction(0.62)
    @State private var swapCount = 0
    @State private var showDeparturePicker = false
    @State private var draftDepartureDate = Date()
    @State private var draftDepartureDayOffset = 0
    @State private var draftTimeMode: QueryTimeMode = .departAt

    private var isOutOfTurinArea: Bool {
        if let o = store.originPlace, !o.coordinate.isInTurinSearchArea { return true }
        if let d = store.destinationPlace, !d.coordinate.isInTurinSearchArea { return true }
        return false
    }

    private var departureChipLabel: String {
        guard let custom = store.plannedDepartureDate else { return "Parti ora" }
        let cal = Calendar.current
        let hhmm = TimeFormatterUtil.hhmm(custom)
        let prefix = store.queryTimeMode == .arriveBy ? "Arriva entro" : "Parti"
        if cal.isDateInTomorrow(custom) {
            return "\(prefix) dom \(hhmm)"
        }
        return "\(prefix) \(hhmm)"
    }

    private var isPlanningFarFuture: Bool {
        guard let custom = store.plannedDepartureDate else { return false }
        return custom.timeIntervalSinceNow > 25 * 60
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            VStack(spacing: 12) {
                routeInputsCard
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                if store.isLocationDenied && (store.originPlace == nil || store.originPlace?.id == "current-location") {
                    HStack(spacing: 10) {
                        Image(systemName: "location.slash.fill")
                            .foregroundStyle(DeviaToTheme.statusTightAmber)
                        Text("GPS disattivato: partenza impostata su Torino Centro.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Impostazioni") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DeviaToTheme.interactiveTint)
                        .frame(minHeight: 44)
                    }
                    .padding(.horizontal, 12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16)
                }

                if store.destinationPlace == nil {
                    userPlacesStrip
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            HStack(spacing: 2) {
                                plannerFilterChip(
                                    title: departureChipLabel,
                                    icon: "calendar.badge.clock",
                                    isSelected: store.plannedDepartureDate != nil
                                ) {
                                    let base = store.plannedDepartureDate ?? Date()
                                    draftDepartureDate = base
                                    draftDepartureDayOffset = Calendar.current.isDateInTomorrow(base) ? 1 : 0
                                    draftTimeMode = store.queryTimeMode == .arriveBy ? .arriveBy : .departAt
                                    showDeparturePicker = true
                                }
                                if store.plannedDepartureDate != nil {
                                    Button {
                                        store.plannedDepartureDate = nil
                                        store.queryTimeMode = .departNow
                                        Task { await store.computeTrips() }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Ripristina partenza immediata")
                                }
                            }

                            plannerFilterChip(
                                title: "Meno a piedi",
                                icon: "figure.walk",
                                isSelected: store.preferLessWalking
                            ) {
                                store.preferLessWalking.toggle()
                                Task { await store.computeTrips() }
                            }

                            plannerFilterChip(
                                title: "Evita deviazioni",
                                icon: "exclamationmark.triangle",
                                isSelected: store.avoidDeviations
                            ) {
                                store.avoidDeviations.toggle()
                                Task { await store.computeTrips() }
                            }

                            plannerFilterChip(
                                title: "Programmati",
                                icon: "clock",
                                isSelected: store.includeScheduledTrips
                            ) {
                                store.includeScheduledTrips.toggle()
                                Task { await store.computeTrips() }
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    if isPlanningFarFuture {
                        HStack(spacing: 6) {
                            Image(systemName: "clock.badge.checkmark")
                                .font(.caption2)
                                .foregroundStyle(DeviaToTheme.interactiveTint)
                            Text("Orari programmati per \(departureChipLabel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 18)
                    }
                }

                ScrollView {
                    if store.destinationPlace == nil {
                        emptyDestinationPrompt
                    } else if store.isPlanningTrips {
                        VStack(spacing: 12) {
                            SkeletonRouteCardView()
                            SkeletonRouteCardView()
                            SkeletonRouteCardView()
                        }
                        .padding(.horizontal, 16)
                    } else if store.plannedOptions.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: isOutOfTurinArea ? "location.slash" : "map")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text(isOutOfTurinArea ? "Località fuori dalla rete GTT" : "Nessun percorso trovato")
                                .font(.headline)
                            Text(emptyResultsSubtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(32)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(store.plannedOptions) { option in
                                TripOptionCardView(
                                    option: option,
                                    isSelected: store.selectedTripOption?.id == option.id,
                                    onSelect: { store.selectTripOption(option) },
                                    onDetails: {
                                        store.selectTripOption(option)
                                        navPath.append(.tripDetail(option.id))
                                    },
                                    onStart: { store.startGuidance(with: option) }
                                )
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                    }
                }
                .deviatoSoftScrollEdge()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Direzioni")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { dismiss() }
                }
                if store.destinationPlace != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task { await store.computeTrips() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("Ricalcola percorsi")
                    }
                }
            }
            .navigationDestination(for: PlannerNavRoute.self) { route in
                switch route {
                case .pickOrigin:
                    PlaceSearchListView(pickingOrigin: true, showQRButton: false) { place in
                        store.applyPlaceSelection(place, pickingOrigin: true, openPlanner: false)
                        navPath.removeAll()
                    }
                case .pickDestination:
                    PlaceSearchListView(pickingOrigin: false, showQRButton: false) { place in
                        store.applyPlaceSelection(place, pickingOrigin: false, openPlanner: false)
                        navPath.removeAll()
                    }
                case .tripDetail(let optionId):
                    if let option = store.plannedOptions.first(where: { $0.id == optionId }) {
                        TripDetailGoogleMapsView(
                            option: option,
                            onStartGuidance: {
                                store.startGuidance(with: option)
                            },
                            onOpenDepartures: { leg, tIdx in
                                navPath.append(.legDepartures(optionId: option.id, legId: leg.id, transitIndex: tIdx))
                            }
                        )
                    } else {
                        Text("Percorso non più disponibile")
                            .foregroundStyle(.secondary)
                    }
                case .legDepartures(let optionId, let legId, let transitIndex):
                    if let option = store.plannedOptions.first(where: { $0.id == optionId }),
                       let leg = option.legs.first(where: { $0.id == legId }) {
                        let legRefDate: Date = transitIndex > 0
                            ? (leg.transferCheck?.estimatedArrivalAtTransfer ?? leg.scheduledDeparture ?? (store.plannedDepartureDate ?? Date()))
                            : (store.plannedDepartureDate ?? Date())
                        LegDeparturesListView(
                            leg: leg,
                            transitIndex: transitIndex,
                            referenceDate: legRefDate,
                            onSelectRun: { board, run in
                                activeDeparturesBoard = board
                                navPath.append(.departureRun(runId: run.id, transitIndex: transitIndex, isMetroStatic: leg.isMetroStatic))
                            }
                        )
                    } else {
                        Text("Partenze non disponibili")
                            .foregroundStyle(.secondary)
                    }
                case .departureRun(let runId, let transitIndex, let isMetroStatic):
                    if let board = activeDeparturesBoard {
                        DepartureTripScheduleView(
                            board: board,
                            initialRunId: runId,
                            legColor: DeviaToTheme.tripLegColor(transitIndex: transitIndex, line: board.line, hasDeviation: !board.reports.isEmpty).color,
                            isMetroStatic: isMetroStatic
                        )
                    } else {
                        Text("Corsa non più disponibile")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .presentationDetents([.fraction(0.26), .fraction(0.62), .large], selection: $selectedDetent)
        .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.62)))
        .presentationDragIndicator(.visible)
        .onChange(of: navPath) { _, newPath in
            if !newPath.isEmpty && selectedDetent != .large {
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.24)) {
                    selectedDetent = .large
                }
            }
            let isInspectingDepartures = newPath.contains { route in
                switch route {
                case .legDepartures, .departureRun: return true
                default: return false
                }
            }
            if !isInspectingDepartures {
                store.clearInspectedDepartureOverlay()
            }
        }
        .onDisappear {
            store.clearInspectedDepartureOverlay()
        }
        .sheet(isPresented: $showDeparturePicker) {
            NavigationStack {
                VStack(spacing: 16) {
                    Picker("Modalità orario", selection: $draftTimeMode) {
                        Text("Parti alle").tag(QueryTimeMode.departAt)
                        Text("Arriva entro").tag(QueryTimeMode.arriveBy)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)

                    Picker("Giorno di partenza", selection: $draftDepartureDayOffset) {
                        Text("Oggi").tag(0)
                        Text("Domani").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)

                    DatePicker(
                        draftTimeMode == .arriveBy ? "Orario di arrivo" : "Orario di partenza",
                        selection: $draftDepartureDate,
                        displayedComponents: [.hourAndMinute]
                    )
                    .datePickerStyle(.wheel)
                    .labelsHidden()

                    HStack(spacing: 10) {
                        Button("Parti adesso") {
                            store.plannedDepartureDate = nil
                            store.queryTimeMode = .departNow
                            showDeparturePicker = false
                            Task { await store.computeTrips() }
                        }
                        .buttonStyle(DeviaToSecondaryButtonStyle(fullWidth: true))

                        Button("Applica orario") {
                            let cal = Calendar.current
                            let hm = cal.dateComponents([.hour, .minute], from: draftDepartureDate)
                            let targetDay = cal.date(byAdding: .day, value: draftDepartureDayOffset, to: Date()) ?? Date()
                            var comps = cal.dateComponents([.year, .month, .day], from: targetDay)
                            comps.hour = hm.hour
                            comps.minute = hm.minute
                            store.plannedDepartureDate = cal.date(from: comps) ?? draftDepartureDate
                            store.queryTimeMode = draftTimeMode
                            showDeparturePicker = false
                            Task { await store.computeTrips() }
                        }
                        .buttonStyle(DeviaToPrimaryButtonStyle(fullWidth: true))
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.vertical, 12)
                .navigationTitle(draftTimeMode == .arriveBy ? "Arriva entro" : "Orario partenza")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Annulla") { showDeparturePicker = false }
                    }
                }
            }
            .presentationDetents([.height(420)])
            .presentationDragIndicator(.visible)
        }
    }

    private func plannerFilterChip(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isSelected ? DeviaToTheme.brandInk : .primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    isSelected ? DeviaToTheme.brandAccent : Color(.secondarySystemGroupedBackground),
                    in: Capsule()
                )
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var emptyResultsSubtitle: String {
        if isOutOfTurinArea {
            return "Seleziona un indirizzo o una fermata nell'area di Torino e provincia."
        }
        if !store.includeScheduledTrips {
            return "Nessun passaggio live imminente: attiva «Programmati» per vedere anche gli orari da tabella."
        }
        return "Prova a cambiare origine, destinazione o disattivare «Meno a piedi»."
    }

    private var routeInputsCard: some View {
        HStack(spacing: 8) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Button {
                        navPath.append(.pickOrigin)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: store.originPlace == nil || store.originPlace?.id == "current-location" ? (store.isLocationDenied ? "location.slash.fill" : "location.fill") : "circle.fill")
                                .font(.caption2)
                                .foregroundStyle(store.isLocationDenied && store.originPlace == nil ? DeviaToTheme.statusTightAmber : DeviaToTheme.routeOutboundBlue)
                            Text(store.effectiveOriginLabel)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 8)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if !store.hasLiveLocation && !store.isLocationDenied && (store.originPlace == nil || store.originPlace?.id == "current-location") {
                        Button {
                            store.requestLocationPermissionIfNeeded()
                        } label: {
                            Image(systemName: "location.circle.fill")
                                .font(.title3)
                                .foregroundStyle(DeviaToTheme.interactiveTint)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Attiva GPS per usare la tua posizione")
                    }
                }

                Divider().padding(.leading, 32)

                Button {
                    navPath.append(.pickDestination)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "mappin.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(DeviaToTheme.statusAlertRed)
                        Text(store.destinationPlace?.name ?? "Scegli destinazione…")
                            .font(.subheadline.weight(store.destinationPlace == nil ? .regular : .semibold))
                            .foregroundStyle(store.destinationPlace == nil ? .secondary : .primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button {
                swapCount += 1
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.22)) {
                    store.swapOriginAndDestination()
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                    .deviatoRotateEffect(value: swapCount)
                    .frame(width: 44, height: 76)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(store.destinationPlace == nil)
            .opacity(store.destinationPlace == nil ? 0.4 : 1)
            .sensoryFeedback(.selection, trigger: swapCount)
            .accessibilityLabel("Inverti partenza e destinazione")
        }
    }

    @ViewBuilder
    private var userPlacesStrip: some View {
        let favs = store.showFavoritePlacesInSearch ? store.favoritePlaces : []
        let recents = store.showSearchHistory ? Array(store.recentPlaces.prefix(5)) : []
        if !favs.isEmpty || !recents.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(favs) { place in
                        Button {
                            store.startDirections(to: place)
                        } label: {
                            Label(place.label, systemImage: place.icon)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DeviaToTheme.interactiveTint)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(DeviaToTheme.interactiveTint.opacity(0.12), in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(recents) { place in
                        Button {
                            store.startDirections(to: place)
                        } label: {
                            Label(place.label, systemImage: "clock.arrow.circlepath")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var emptyDestinationPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                .font(.largeTitle)
                .foregroundStyle(DeviaToTheme.interactiveTint)
            Text("Scegli dove andare")
                .font(.headline)
            Text("Tocca «Scegli destinazione…» per cercare un indirizzo, un luogo o una fermata GTT a Torino.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
    }
}

// MARK: - Google Maps-Style Vertical Step-by-Step Detail View

struct TripDetailGoogleMapsView: View {
    @Environment(AppStore.self) private var store
    let option: TripOption
    let onStartGuidance: () -> Void
    let onOpenDepartures: (TripLeg, Int) -> Void
    @State private var startFeedback = 0
    @State private var bookmarkFeedback = 0
    @State private var expandedStopLegIds: Set<String> = []
    @State private var intermediateStopsByLegId: [String: [TransitStop]] = [:]

    private var originLabel: String {
        store.originPlace?.name ?? option.legs.first?.fromStop?.cleanName ?? option.legs.first?.fromName ?? "Partenza"
    }

    private var destinationLabel: String {
        store.destinationPlace?.name ?? option.legs.last?.toStop?.cleanName ?? option.legs.last?.toName ?? "Destinazione"
    }

    private var originCoord: GeoCoordinate {
        store.originPlace?.coordinate ?? option.legs.first?.points.first ?? store.userCoordinate
    }

    private var destinationCoord: GeoCoordinate {
        store.destinationPlace?.coordinate ?? option.legs.last?.points.last ?? store.userCoordinate
    }

    private var isSavedJourney: Bool {
        store.isJourneySaved(originName: originLabel, destinationName: destinationLabel)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(option.totalMinutes) min")
                                .font(.title.weight(.bold))
                                .monospacedDigit()
                            Spacer()
                            if let arr = option.arrivalTime {
                                Text("Arrivo \(TimeFormatterUtil.hhmm(arr))")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        HStack(spacing: 6) {
                            ForEach(Array(option.transitLegs.enumerated()), id: \.element.id) { idx, leg in
                                if idx > 0 {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.tertiary)
                                }
                                let legColor = DeviaToTheme.tripLegColor(transitIndex: idx, line: leg.line, hasDeviation: leg.hasDeviation).color
                                let badgeLabel = leg.alternativeLines.count > 1
                                    ? leg.alternativeLines.prefix(3).map(\.shortName).joined(separator: " / ")
                                    : (leg.line?.shortName ?? "?")
                                HStack(spacing: 4) {
                                    Image(systemName: leg.line?.isMetro == true ? "tram.fill.tunnel" : (leg.line?.isTram == true ? "lightrail.fill" : "bus.fill"))
                                        .font(.caption2.weight(.bold))
                                    Text(badgeLabel)
                                        .font(.caption.weight(.heavy))
                                        .monospacedDigit()
                                    if leg.hasDeviation {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(DeviaToTheme.brandAccent)
                                    }
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(legColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                    }
                    .padding(18)

                    Divider()

                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(option.legs.enumerated()), id: \.element.id) { idx, leg in
                            if leg.type == .walk {
                                walkRow(leg)
                            } else {
                                transitRow(leg, transitIndex: transitIndex(forLegIndex: idx))
                            }
                        }

                        if let last = option.legs.last {
                            HStack(spacing: 14) {
                                Image(systemName: "mappin.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(DeviaToTheme.statusAlertRed)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(last.toStop?.cleanName ?? last.toName)
                                        .font(.headline)
                                    Text("Destinazione")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let arr = option.arrivalTime {
                                    Text(TimeFormatterUtil.hhmm(arr))
                                        .font(.subheadline.weight(.bold))
                                        .monospacedDigit()
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                        }
                    }
                }
            }
            .deviatoSoftScrollEdge()

            Divider()

            Button {
                startFeedback += 1
                onStartGuidance()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "location.north.fill")
                        .font(.subheadline.weight(.bold))
                    Text("Avvia guida live")
                        .font(.headline.weight(.bold))
                }
                .foregroundStyle(DeviaToTheme.brandInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(DeviaToTheme.brandAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(flexibility: .solid), trigger: startFeedback)
            .padding(16)
            .background(Color(.systemBackground))
        }
        .background(Color(.systemBackground))
        .navigationTitle("Dettagli percorso")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.toggleSavedJourney(
                        originName: originLabel,
                        originCoordinate: originCoord,
                        destinationName: destinationLabel,
                        destinationCoordinate: destinationCoord
                    )
                    bookmarkFeedback += 1
                } label: {
                    Image(systemName: isSavedJourney ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(isSavedJourney ? DeviaToTheme.brandAccent : DeviaToTheme.interactiveTint)
                        .symbolEffect(.bounce, value: bookmarkFeedback)
                }
                .sensoryFeedback(.selection, trigger: bookmarkFeedback)
                .accessibilityLabel(isSavedJourney ? "Rimuovi dai percorsi salvati" : "Salva percorso nei preferiti")
            }
        }
    }

    private func transitIndex(forLegIndex legIndex: Int) -> Int {
        var count = 0
        for (i, l) in option.legs.enumerated() where l.type == .transit {
            if i == legIndex { return count }
            count += 1
        }
        return count
    }

    private func walkRow(_ leg: TripLeg) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(spacing: 4) {
                Circle().fill(Color.secondary.opacity(0.45)).frame(width: 5, height: 5)
                Image(systemName: "figure.walk")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Circle().fill(Color.secondary.opacity(0.45)).frame(width: 5, height: 5)
            }
            .frame(width: 28)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Cammina \(leg.durationMinutes) min (\(Int(leg.distanceMeters.rounded())) m)")
                    .font(.subheadline.weight(.medium))
                Text("verso \(leg.toStop?.cleanName ?? leg.toName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func transitRow(_ leg: TripLeg, transitIndex: Int) -> some View {
        let color = DeviaToTheme.tripLegColor(transitIndex: transitIndex, line: leg.line, hasDeviation: leg.hasDeviation).color
        let fromClean = leg.fromStop?.cleanName ?? leg.fromName
        let toClean = leg.toStop?.cleanName ?? leg.toName
        return HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(Color(.systemBackground))
                        .frame(width: 24, height: 24)
                        .overlay(Circle().stroke(color, lineWidth: 2.5))
                    Image(systemName: leg.line?.isMetro == true ? "tram.fill.tunnel" : (leg.line?.isTram == true ? "lightrail.fill" : "bus.fill"))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(color)
                }
                Rectangle()
                    .fill(color)
                    .frame(width: 6)
                    .frame(minHeight: 92)
                Circle()
                    .fill(Color(.systemBackground))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().stroke(color, lineWidth: 3.5))
            }
            .frame(width: 28)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fromClean)
                            .font(.headline)
                        if let code = leg.fromStop?.code {
                            Text("Palina \(code)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let dep = leg.departureTimeLabel {
                        Text(dep)
                            .font(.headline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(leg.isRealtime ? DeviaToTheme.statusLiveGreen : .primary)
                    }
                }

                HStack(spacing: 8) {
                    Text(leg.line?.shortName ?? "?")
                        .font(.subheadline.weight(.heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text(leg.headsign ?? (leg.line?.longName ?? ""))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                }

                HStack(spacing: 6) {
                    if leg.isRealtime && !leg.isMetroStatic {
                        LivePulseDot(color: DeviaToTheme.statusLiveGreen, size: 5)
                        Text(legDepartureStatusText(leg))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DeviaToTheme.statusLiveGreen)
                    } else {
                        Text(legDepartureStatusText(leg))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    onOpenDepartures(leg, transitIndex)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                        Text(alsoDeparturesLabel(for: leg))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    toggleIntermediateStops(for: leg)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expandedStopLegIds.contains(leg.id) ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                        Text("\(leg.stopCount) \(leg.stopCount == 1 ? "fermata" : "fermate") (\(leg.rideMinutes) min)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 28, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if expandedStopLegIds.contains(leg.id),
                   let midStops = intermediateStopsByLegId[leg.id],
                   !midStops.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(midStops) { stop in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(color.opacity(0.6))
                                    .frame(width: 5, height: 5)
                                Text(stop.cleanName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.leading, 4)
                    .padding(.vertical, 2)
                }

                if leg.hasDeviation {
                    Label(leg.deviationSummary ?? "Deviazione attiva sulla linea", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(DeviaToTheme.statusAlertRed)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DeviaToTheme.statusAlertRed.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if let check = leg.transferCheck {
                    let isRescheduledMissed = (check.status == .missed && check.matchedDeparture != nil)
                    let c: Color = switch check.status {
                    case .comfortable: DeviaToTheme.statusLiveGreen
                    case .tight: DeviaToTheme.statusTightAmber
                    case .missed: isRescheduledMissed ? DeviaToTheme.statusTightAmber : DeviaToTheme.statusAlertRed
                    case .scheduledOnly: DeviaToTheme.routeOutboundBlue
                    }
                    let labelText: String = {
                        if let margin = check.marginMinutes {
                            let prefix = isRescheduledMissed ? "Coincidenza aggiornata" : "Coincidenza"
                            return "\(prefix): +\(margin) min\(check.isRealtime ? " · Live" : "")"
                        }
                        return "Coincidenza programmata"
                    }()
                    Label(
                        labelText,
                        systemImage: check.status == .comfortable ? "checkmark.circle.fill" : "clock"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(c)
                }

                HStack(alignment: .firstTextBaseline) {
                    Text(toClean)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if let arr = leg.scheduledArrival {
                        Text(TimeFormatterUtil.hhmm(arr))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private func legDepartureStatusText(_ leg: TripLeg) -> String {
        if leg.noUpcomingDeparture && !leg.isMetroStatic && leg.upcomingDepartures.isEmpty {
            return "Nessun passaggio rilevato"
        }
        let prefix = (leg.isRealtime && !leg.isMetroStatic)
            ? "In orario"
            : (leg.isMetroStatic ? "Programmato (Metro)" : "Programmato")
        guard let dep = leg.scheduledDeparture else { return prefix }
        let mins = Int(floor(dep.timeIntervalSinceNow / 60.0))
        if mins <= 0 { return "\(prefix) · adesso" }
        if mins < 60 { return "\(prefix) · tra \(mins) min" }
        return prefix
    }

    private func alsoDeparturesLabel(for leg: TripLeg) -> String {
        let extras = leg.upcomingDepartures.filter { !$0.isSelected }
        guard !extras.isEmpty else {
            return "Vedi tutte le partenze"
        }
        let firstTwo = Array(extras.prefix(2))
        let allUnderHour = firstTwo.allSatisfy { item in
            guard let d = item.departureDate else { return false }
            let m = Int(floor(d.timeIntervalSinceNow / 60.0))
            return m >= 0 && m < 60
        }
        if allUnderHour {
            let minsList = firstTwo.compactMap { item -> String? in
                guard let d = item.departureDate else { return nil }
                return "\(max(0, Int(floor(d.timeIntervalSinceNow / 60.0)))) min"
            }
            if minsList.count == 2 {
                return "Anche tra \(minsList[0]) e \(minsList[1])"
            } else if let one = minsList.first {
                return "Anche tra \(one)"
            }
        }
        let times = firstTwo.map(\.timeLabel)
        if times.count == 2 {
            return "Anche alle \(times[0]) e \(times[1])"
        }
        return "Anche alle \(times[0])"
    }

    private func toggleIntermediateStops(for leg: TripLeg) {
        if expandedStopLegIds.contains(leg.id) {
            expandedStopLegIds.remove(leg.id)
            return
        }
        expandedStopLegIds.insert(leg.id)
        if intermediateStopsByLegId[leg.id] != nil { return }
        guard let line = leg.line,
              let fromStop = leg.fromStop,
              let toStop = leg.toStop else { return }

        Task {
            let shapes = (try? await store.repository.loadShapes(routeId: line.routeId)) ?? []
            let matched = shapes.first { shape in
                (leg.directionId == nil || shape.directionId == leg.directionId) &&
                shape.stops.contains(where: { $0.id == fromStop.id }) &&
                shape.stops.contains(where: { $0.id == toStop.id })
            } ?? shapes.first { shape in
                shape.stops.contains(where: { $0.id == fromStop.id }) &&
                shape.stops.contains(where: { $0.id == toStop.id })
            }
            guard let matched,
                  let oIdx = matched.stops.firstIndex(where: { $0.id == fromStop.id }),
                  let dIdx = matched.stops.firstIndex(where: { $0.id == toStop.id }),
                  oIdx + 1 < dIdx else {
                return
            }
            intermediateStopsByLegId[leg.id] = Array(matched.stops[(oIdx + 1)..<dIdx])
        }
    }
}

private struct TripOptionCardView: View {
    let option: TripOption
    let isSelected: Bool
    let onSelect: () -> Void
    let onDetails: () -> Void
    let onStart: () -> Void

    @State private var startFeedback = 0

    private var isLiveOption: Bool {
        option.transitLegs.first.map { $0.isRealtime && !$0.isMetroStatic } ?? false
    }

    private var isFirstLegMetroStatic: Bool {
        option.transitLegs.first?.isMetroStatic == true
    }

    private func countdownText(for leg: TripLeg) -> String {
        guard let dep = leg.scheduledDeparture else { return "" }
        let mins = Int(floor(dep.timeIntervalSinceNow / 60.0))
        if mins <= 0 { return " (adesso)" }
        if mins == 1 { return " (tra 1 min)" }
        if mins <= 45 { return " (tra \(mins) min)" }
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top row: Duration + Live/Programmato pill + compact map/deviation status (never overflows 375pt)
            HStack(alignment: .center, spacing: 6) {
                Text("\(option.totalMinutes) min")
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                if option.transitLegs.isEmpty {
                    StatusPillView(label: "A piedi", color: DeviaToTheme.statusLiveGreen, icon: "figure.walk")
                } else if isLiveOption {
                    StatusPillView(label: "Live", color: DeviaToTheme.statusLiveGreen, pulse: true)
                } else if isFirstLegMetroStatic {
                    StatusPillView(label: "Metro M1", color: DeviaToTheme.metroRed, icon: "tram.fill.tunnel")
                } else {
                    StatusPillView(label: "Programmato", color: DeviaToTheme.routeOutboundBlue, icon: "clock")
                }
                Spacer(minLength: 4)
                if option.hasAnyDeviation {
                    StatusPillView(label: "Deviata", color: DeviaToTheme.statusAlertRed, icon: "exclamationmark.triangle.fill")
                }
                if isSelected {
                    Image(systemName: "map.circle.fill")
                        .font(.title3)
                        .foregroundStyle(DeviaToTheme.interactiveTint)
                        .accessibilityLabel("Percorso mostrato sulla mappa")
                }
            }

            if let dep = option.departureTime, let arr = option.arrivalTime {
                let transfersText = option.transfers == 0 ? "Diretto" : "\(option.transfers) \(option.transfers == 1 ? "cambio" : "cambi")"
                Text("\(TimeFormatterUtil.hhmm(dep)) → \(TimeFormatterUtil.hhmm(arr)) · \(transfersText) · \(Int(option.totalWalkMeters.rounded())) m a piedi")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            // Route leg sequence badges colored to match the map
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if option.transitLegs.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "figure.walk")
                                .font(.caption2.weight(.bold))
                            Text("A piedi")
                                .font(.footnote.weight(.heavy))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(DeviaToTheme.statusLiveGreen, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    } else {
                        ForEach(Array(option.transitLegs.enumerated()), id: \.element.id) { idx, leg in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.tertiary)
                            }
                            let legColor = DeviaToTheme.tripLegColor(transitIndex: idx, line: leg.line, hasDeviation: leg.hasDeviation).color
                            let badgeLabel = leg.alternativeLines.count > 1
                                ? leg.alternativeLines.prefix(3).map(\.shortName).joined(separator: " / ")
                                : (leg.line?.shortName ?? "?")
                            HStack(spacing: 4) {
                                Image(systemName: leg.line?.isMetro == true ? "tram.fill.tunnel" : (leg.line?.isTram == true ? "lightrail.fill" : "bus.fill"))
                                    .font(.caption2.weight(.bold))
                                Text(badgeLabel)
                                    .font(.footnote.weight(.heavy))
                                    .monospacedDigit()
                                if leg.hasDeviation {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(DeviaToTheme.brandAccent)
                                }
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(legColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                }
            }

            // Clean stop name + countdown (no redundant "Fermata 1732 - SACCARELLI (1732)")
            if let first = option.transitLegs.first {
                let fromClean = first.fromStop?.cleanName ?? first.fromName
                let codePart = first.fromStop?.code.map { " (\($0))" } ?? ""
                let depPart = first.departureTimeLabel.map { " · \($0)\(countdownText(for: first))" } ?? ""
                HStack(spacing: 6) {
                    if first.isRealtime && !first.isMetroStatic {
                        LivePulseDot(color: DeviaToTheme.statusLiveGreen, size: 6)
                    } else {
                        Image(systemName: "clock")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text("Da \(fromClean)\(codePart)\(depPart)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                let extraDepartures = first.upcomingDepartures.filter { !$0.isSelected }
                if !extraDepartures.isEmpty {
                    UpcomingDeparturesRowView(
                        departures: extraDepartures,
                        isMetroStatic: first.isMetroStatic,
                        style: .compact
                    )
                }
            }

            HStack {
                Button(action: onDetails) {
                    HStack(spacing: 4) {
                        Text("Dettagli")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DeviaToTheme.interactiveTint)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    startFeedback += 1
                    onStart()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "location.north.fill")
                            .font(.caption.weight(.bold))
                        Text("Avvia guida")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(DeviaToTheme.brandInk)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(DeviaToTheme.brandAccent, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.impact(flexibility: .solid), trigger: startFeedback)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isSelected ? DeviaToTheme.interactiveTint : Color.clear, lineWidth: 2)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .contain)
        .accessibilityHint("Tocca per mostrare questo percorso sulla mappa")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct UpcomingDeparturesRowView: View {
    enum Style {
        case compact
        case detailed
    }

    let departures: [UpcomingDeparture]
    let isMetroStatic: Bool
    let style: Style

    private func countdownLabel(for dep: UpcomingDeparture) -> String? {
        guard let date = dep.departureDate else { return nil }
        let mins = Int(floor(date.timeIntervalSinceNow / 60.0))
        if mins <= 0 { return "adesso" }
        if mins == 1 { return "1 min" }
        if mins <= 45 { return "\(mins) min" }
        return nil
    }

    var body: some View {
        switch style {
        case .compact:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("Prossimi:")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    ForEach(Array(departures.prefix(4))) { dep in
                        let isLive = dep.isRealtime && !isMetroStatic
                        HStack(spacing: 3) {
                            Image(systemName: isLive ? "dot.radiowaves.right" : "clock")
                                .font(.system(size: 9, weight: .bold))
                            Text(dep.timeLabel)
                                .font(.caption2.weight(isLive ? .bold : .medium))
                                .monospacedDigit()
                        }
                        .foregroundStyle(isLive ? DeviaToTheme.statusLiveGreen : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            (isLive ? DeviaToTheme.statusLiveGreen.opacity(0.12) : Color(.tertiarySystemGroupedBackground)),
                            in: Capsule()
                        )
                    }
                }
            }
        case .detailed:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Prossime partenze")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !isMetroStatic && departures.contains(where: \.isRealtime) {
                        HStack(spacing: 3) {
                            Image(systemName: "dot.radiowaves.right")
                                .font(.system(size: 9, weight: .bold))
                            Text("Live")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(DeviaToTheme.statusLiveGreen)
                    }
                    if isMetroStatic || departures.contains(where: { !$0.isRealtime }) {
                        HStack(spacing: 3) {
                            Image(systemName: "clock")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Programmato")
                                .font(.caption2)
                        }
                        .foregroundStyle(.secondary)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(departures.prefix(5))) { dep in
                            let isLive = dep.isRealtime && !isMetroStatic
                            let eta = countdownLabel(for: dep)
                            HStack(spacing: 4) {
                                Image(systemName: isLive ? "dot.radiowaves.right" : "clock")
                                    .font(.caption2.weight(.bold))
                                Text(dep.timeLabel)
                                    .font(.caption.weight(.bold))
                                    .monospacedDigit()
                                if let eta {
                                    Text("· \(eta)")
                                        .font(.caption2)
                                }
                            }
                            .foregroundStyle(isLive ? DeviaToTheme.statusLiveGreen : (dep.isSelected ? .primary : .secondary))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                (isLive ? DeviaToTheme.statusLiveGreen.opacity(0.12) : Color(.secondarySystemGroupedBackground)),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        dep.isSelected ? (isLive ? DeviaToTheme.statusLiveGreen : DeviaToTheme.interactiveTint) : Color.clear,
                                        lineWidth: 1.5
                                    )
                            )
                        }
                    }
                }
            }
            .padding(.top, 2)
        }
    }
}
#endif
