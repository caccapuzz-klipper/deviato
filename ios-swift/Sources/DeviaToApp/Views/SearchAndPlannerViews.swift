#if os(iOS)
import DeviaToCore
@preconcurrency import MapKit
import SwiftUI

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
    let onPicked: (PlaceSelection) -> Void

    @State private var query = ""
    @State private var placeResults: [MKMapItem] = []
    @State private var isSearchingPlaces = false
    @State private var searchTask: Task<Void, Never>?
    @State private var savedToastText: String?
    @FocusState private var isSearchFocused: Bool

    private var isWidgetMode: Bool { savingFavoritePreset == "WIDGET" }

    private var isQueryEmpty: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var matchingStops: [SearchableStop] {
        guard !isQueryEmpty else { return [] }
        return store.stopIndex.search(query: query, near: store.userCoordinate, limit: 10)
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
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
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
                                        .foregroundStyle(DeviaToTheme.brandAccent)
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
                    Section {
                        Text(isWidgetMode
                             ? "Cerca una fermata GTT (per nome o numero palina) e toccala per mostrarla nel Widget Home."
                             : "Cerca l'indirizzo (es. Corso Regina Margherita 191) e toccalo per salvarlo come «\(savingFavoritePreset ?? "Preferito")».")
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
                                            .foregroundStyle(DeviaToTheme.brandAccent)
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
                                                let previewLines = Array(Set(item.passages.map(\.routeId))).prefix(4)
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
            if !isWidgetMode {
                scheduleLocalSearch(query: newValue)
            }
        }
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
                .foregroundStyle(DeviaToTheme.brandAccent)
                .padding(.leading, 4)
        }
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
}

struct TripPlannerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var navPath: [PlannerNavRoute] = []
    @State private var swapCount = 0

    private var isOutOfTurinArea: Bool {
        if let o = store.originPlace, !o.coordinate.isInTurinSearchArea { return true }
        if let d = store.destinationPlace, !d.coordinate.isInTurinSearchArea { return true }
        return false
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            VStack(spacing: 12) {
                routeInputsCard
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                if store.destinationPlace == nil {
                    userPlacesStrip
                } else {
                    HStack(spacing: 10) {
                        Toggle(isOn: Binding(
                            get: { store.preferLessWalking },
                            set: { newVal in
                                store.preferLessWalking = newVal
                                Task { await store.computeTrips() }
                            }
                        )) {
                            Label("Meno a piedi", systemImage: "figure.walk")
                                .font(.caption.weight(.semibold))
                        }
                        .toggleStyle(.button)
                        .tint(DeviaToTheme.brandAccent)

                        Toggle(isOn: Binding(
                            get: { store.includeScheduledTrips },
                            set: { newVal in
                                store.includeScheduledTrips = newVal
                                Task { await store.computeTrips() }
                            }
                        )) {
                            Label("Programmati", systemImage: "clock")
                                .font(.caption.weight(.semibold))
                        }
                        .toggleStyle(.button)
                        .tint(DeviaToTheme.brandAccent)

                        Spacer()
                    }
                    .padding(.horizontal, 16)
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
                    }
                }
            }
            .navigationDestination(for: PlannerNavRoute.self) { route in
                switch route {
                case .pickOrigin:
                    PlaceSearchListView(pickingOrigin: true) { place in
                        store.applyPlaceSelection(place, pickingOrigin: true, openPlanner: false)
                        navPath.removeAll()
                    }
                case .pickDestination:
                    PlaceSearchListView(pickingOrigin: false) { place in
                        store.applyPlaceSelection(place, pickingOrigin: false, openPlanner: false)
                        navPath.removeAll()
                    }
                case .tripDetail(let optionId):
                    if let option = store.plannedOptions.first(where: { $0.id == optionId }) {
                        TripDetailGoogleMapsView(option: option) {
                            store.startGuidance(with: option)
                        }
                    } else {
                        Text("Percorso non più disponibile")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .presentationDetents([.fraction(0.62), .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.62)))
        .presentationDragIndicator(.visible)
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
                Button {
                    navPath.append(.pickOrigin)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: store.originPlace == nil || store.originPlace?.id == "current-location" ? "location.fill" : "circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(DeviaToTheme.routeOutboundBlue)
                        Text(store.originPlace?.name ?? "La tua posizione")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(12)
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 32)

                Button {
                    navPath.append(.pickDestination)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "mappin.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(DeviaToTheme.brandAccent)
                        Text(store.destinationPlace?.name ?? "Scegli destinazione…")
                            .font(.subheadline.weight(store.destinationPlace == nil ? .regular : .semibold))
                            .foregroundStyle(store.destinationPlace == nil ? .secondary : .primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(12)
                }
                .buttonStyle(.plain)
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button {
                swapCount += 1
                withAnimation(.snappy(duration: 0.22)) {
                    store.swapOriginAndDestination()
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                    .deviatoRotateEffect(value: swapCount)
                    .frame(width: 42, height: 76)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(DeviaToTheme.brandAccent.opacity(0.18), in: Capsule())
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
                .font(.system(size: 40))
                .foregroundStyle(DeviaToTheme.brandAccent)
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
    let option: TripOption
    let onStartGuidance: () -> Void
    @State private var startFeedback = 0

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
                                HStack(spacing: 4) {
                                    Image(systemName: leg.line?.isMetro == true ? "tram.fill.tunnel" : (leg.line?.isTram == true ? "lightrail.fill" : "bus.fill"))
                                        .font(.caption2.weight(.bold))
                                    Text(leg.line?.shortName ?? "?")
                                        .font(.caption.weight(.heavy))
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
                        .font(.system(size: 10, weight: .bold))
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
                        Text("Live")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DeviaToTheme.statusLiveGreen)
                    } else {
                        Text(leg.isMetroStatic ? "Orario programmato (Metro)" : "Orario programmato")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("· \(leg.stopCount) \(leg.stopCount == 1 ? "fermata" : "fermate") (\(leg.durationMinutes) min)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                    let c: Color = switch check.status {
                    case .comfortable: DeviaToTheme.statusLiveGreen
                    case .tight: DeviaToTheme.statusTightAmber
                    case .missed: DeviaToTheme.statusAlertRed
                    case .scheduledOnly: DeviaToTheme.routeOutboundBlue
                    }
                    Label(
                        check.marginMinutes.map { "Coincidenza: +\($0) min\(check.isRealtime ? " · Live" : "")" } ?? "Coincidenza programmata",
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
}

private struct TripOptionCardView: View {
    let option: TripOption
    let isSelected: Bool
    let onSelect: () -> Void
    let onDetails: () -> Void
    let onStart: () -> Void

    @State private var startFeedback = 0

    private var isLiveOption: Bool {
        option.transitLegs.contains { $0.isRealtime && !$0.isMetroStatic }
    }

    private func countdownText(for leg: TripLeg) -> String {
        guard let dep = leg.scheduledDeparture else { return "" }
        let mins = Int(ceil(dep.timeIntervalSinceNow / 60.0))
        if mins <= 0 { return " (adesso)" }
        if mins == 1 { return " (tra 1 min)" }
        if mins <= 45 { return " (tra \(mins) min)" }
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top row: Duration + Live/Programmato pill (never wraps!)
            HStack(alignment: .center, spacing: 6) {
                Text("\(option.totalMinutes) min")
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                if isLiveOption {
                    StatusPillView(label: "Live", color: DeviaToTheme.statusLiveGreen, pulse: true)
                } else {
                    StatusPillView(label: "Programmato", color: DeviaToTheme.routeOutboundBlue, icon: "clock")
                }
                Spacer(minLength: 4)
                if option.hasAnyDeviation {
                    StatusPillView(label: "Deviata", color: DeviaToTheme.statusAlertRed, icon: "exclamationmark.triangle.fill")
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
                    ForEach(Array(option.transitLegs.enumerated()), id: \.element.id) { idx, leg in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.tertiary)
                        }
                        let legColor = DeviaToTheme.tripLegColor(transitIndex: idx, line: leg.line, hasDeviation: leg.hasDeviation).color
                        HStack(spacing: 4) {
                            Image(systemName: leg.line?.isMetro == true ? "tram.fill.tunnel" : (leg.line?.isTram == true ? "lightrail.fill" : "bus.fill"))
                                .font(.caption2.weight(.bold))
                            Text(leg.line?.shortName ?? "?")
                                .font(.system(size: 13, weight: .heavy, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(legColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
            }

            HStack {
                Button(action: onDetails) {
                    HStack(spacing: 3) {
                        Text("Dettagli")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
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
                    .padding(.vertical, 9)
                    .background(DeviaToTheme.brandAccent, in: Capsule())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.impact(flexibility: .solid), trigger: startFeedback)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isSelected ? DeviaToTheme.brandAccent : Color.clear, lineWidth: 2)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}
#endif
