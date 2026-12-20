#if os(iOS)
import DeviaToCore
@preconcurrency import MapKit
import SwiftUI

// MARK: - Unified Search (Favorite Addresses + Single-Place History + MKLocalSearch + GTT Stops)

struct UnifiedSearchSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let pickingOrigin: Bool
    var savingFavoritePreset: String? = nil

    @State private var query = ""
    @State private var placeResults: [MKMapItem] = []
    @State private var isSearchingPlaces = false
    @State private var searchTask: Task<Void, Never>?
    @State private var savedToastText: String?

    private var isQueryEmpty: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var matchingStops: [SearchableStop] {
        guard !isQueryEmpty else { return [] }
        return store.stopIndex.search(query: query, limit: 8)
    }

    var body: some View {
        NavigationStack {
            List {
                if let toast = savedToastText {
                    Section {
                        Label(toast, systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DeviaToTheme.statusLiveGreen)
                    }
                }

                if pickingOrigin && savingFavoritePreset == nil {
                    Button {
                        let current = PlaceSelection(
                            id: "current-location",
                            name: "La tua posizione",
                            subtitle: nil,
                            coordinate: store.userCoordinate,
                            stop: nil
                        )
                        store.applyPlaceSelection(current, pickingOrigin: true)
                    } label: {
                        Label("Usa la posizione attuale", systemImage: "location.fill")
                            .foregroundStyle(.primary)
                    }
                }

                // Favorite addresses (Casa, Lavoro, custom) — customizable in Settings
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
                                store.applyPlaceSelection(sel, pickingOrigin: pickingOrigin)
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

                // Single-place search history — customizable in Settings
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
                                store.applyPlaceSelection(sel, pickingOrigin: pickingOrigin)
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
                        Text("Cerca l'indirizzo (es. Corso Regina Margherita 191) e toccalo per salvarlo come «\(savingFavoritePreset ?? "Preferito")».")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if !placeResults.isEmpty {
                    Section("Luoghi e indirizzi") {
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
                                    handleSelection(selection)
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
                } else if isSearchingPlaces {
                    Section("Luoghi e indirizzi") {
                        HStack {
                            ProgressView()
                            Text("Ricerca indirizzi a Torino…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !matchingStops.isEmpty {
                    Section("Fermate GTT") {
                        ForEach(matchingStops) { item in
                            let selection = PlaceSelection(
                                id: "stop-\(item.stop.id)",
                                name: item.stop.name,
                                subtitle: item.stop.code.map { "Palina \($0)" },
                                coordinate: item.stop.coordinate,
                                stop: item.stop
                            )
                            HStack(spacing: 10) {
                                Button {
                                    handleSelection(selection)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "bus.fill")
                                            .foregroundStyle(.secondary)
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.stop.name)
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
            .deviatoSoftScrollEdge()
            .navigationTitle(navigationTitleText)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Indirizzo, piazza, luogo o fermata")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { dismiss() }
                }
            }
            .onChange(of: query) { _, newValue in
                scheduleLocalSearch(query: newValue)
            }
        }
    }

    private var navigationTitleText: String {
        if let preset = savingFavoritePreset {
            return "Salva \(preset)"
        }
        return pickingOrigin ? "Da dove parti?" : "Dove vuoi andare?"
    }

    private func handleSelection(_ selection: PlaceSelection) {
        if let preset = savingFavoritePreset {
            let icon = preset == "Casa" ? "house.fill" : (preset == "Lavoro" ? "briefcase.fill" : "star.fill")
            let label = preset == "Preferito" ? selection.name : preset
            store.saveFavoritePlace(selection, label: label, icon: icon)
            dismiss()
        } else {
            store.applyPlaceSelection(selection, pickingOrigin: pickingOrigin)
        }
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
        .accessibilityLabel("Salva come indirizzo preferito")
    }

    private func scheduleLocalSearch(query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else {
            placeResults = []
            isSearchingPlaces = false
            return
        }
        isSearchingPlaces = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }

            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = trimmed
            request.region = MKCoordinateRegion(
                center: GeoCoordinate.turinCenter.clCoordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.28, longitudeDelta: 0.28)
            )
            let search = MKLocalSearch(request: request)
            if let response = try? await search.start(), !Task.isCancelled {
                placeResults = Array(response.mapItems.prefix(6))
            }
            isSearchingPlaces = false
        }
    }
}

// MARK: - Intuitive Directions Planner (Live + Scheduled Trips, Swap Da↔A, Expandable Timeline)

struct TripPlannerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var swapCount = 0

    var body: some View {
        NavigationStack {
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
                            ProgressView()
                            Text("Calcolo percorsi reali (live e programmati)…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else if store.plannedOptions.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "map")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("Nessun percorso trovato")
                                .font(.headline)
                            Text("Prova ad attivare «Programmati» o cambiare origine e destinazione.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(36)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(store.plannedOptions) { option in
                                TripOptionCardView(
                                    option: option,
                                    isSelected: store.selectedTripOption?.id == option.id,
                                    onSelect: { store.selectTripOption(option) },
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
        }
    }

    private var routeInputsCard: some View {
        HStack(spacing: 8) {
            VStack(spacing: 0) {
                Button {
                    store.openOriginSearch()
                } label: {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(DeviaToTheme.routeOutboundBlue)
                            .frame(width: 9, height: 9)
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
                    store.openDestinationSearch()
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
                withAnimation(.snappy(duration: 0.25)) {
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

    /// Shows ONLY the user's own favorite addresses and single-place search history (no hardcoded hubs).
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
            Text("Tocca «Scegli destinazione…» per cercare un indirizzo, un luogo o una fermata GTT. Vedrai sia i percorsi live sia quelli programmati.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
    }
}

private struct TripOptionCardView: View {
    let option: TripOption
    let isSelected: Bool
    let onSelect: () -> Void
    let onStart: () -> Void

    @State private var showTimeline = false
    @State private var startFeedback = 0

    private var isLiveOption: Bool {
        option.transitLegs.contains { $0.isRealtime && !$0.isMetroStatic }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("\(option.totalMinutes) min")
                            .font(.title3.weight(.bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        if isLiveOption {
                            StatusPillView(label: "Live", color: DeviaToTheme.statusLiveGreen, pulse: true)
                        } else {
                            StatusPillView(label: "Programmato", color: DeviaToTheme.routeOutboundBlue, icon: "clock")
                        }
                        if option.transfers > 0 {
                            Text("· \(option.transfers) \(option.transfers == 1 ? "cambio" : "cambi")")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let dep = option.departureTime, let arr = option.arrivalTime {
                        Text("\(TimeFormatterUtil.hhmm(dep)) → \(TimeFormatterUtil.hhmm(arr)) · \(Int(option.totalWalkMeters.rounded())) m a piedi")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if option.hasAnyDeviation {
                    StatusPillView(label: "Deviata", color: DeviaToTheme.statusAlertRed, icon: "exclamationmark.triangle.fill")
                }
            }

            // Route leg sequence badges
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(option.transitLegs.enumerated()), id: \.element.id) { idx, leg in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.tertiary)
                        }
                        LineBadgeView(
                            text: leg.line?.shortName ?? "?",
                            colorHex: leg.line?.colorHex,
                            isMetro: leg.line?.isMetro ?? false,
                            isTram: leg.line?.isTram ?? false,
                            hasDeviation: leg.hasDeviation
                        )
                    }
                }
            }

            // First boarding info (clearly distinguishes Live vs Programmato)
            if let first = option.transitLegs.first {
                HStack(spacing: 6) {
                    if first.isRealtime && !first.isMetroStatic {
                        LivePulseDot(color: DeviaToTheme.statusLiveGreen, size: 6)
                    } else {
                        Image(systemName: "clock")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if first.isMetroStatic {
                        Text("Metro \(first.line?.shortName ?? "M1") · Programmato \(first.departureTimeLabel ?? "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if first.noUpcomingDeparture {
                        Text("Orario programmato da \(first.fromName)\(first.fromStop?.code.map { " (\($0))" } ?? "") · nessun dato GPS live")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Partenza \(first.departureTimeLabel ?? "") da \(first.fromName)\(first.fromStop?.code.map { " (\($0))" } ?? "")\(first.isRealtime ? " · Live" : " · Programmato")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Two-phase transfer connection verification rows
            ForEach(Array(option.transitLegs.compactMap(\.transferCheck).enumerated()), id: \.offset) { _, check in
                transferCheckRow(check)
            }

            // Expandable vertical step-by-step timeline
            if showTimeline {
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    ForEach(Array(option.legs.enumerated()), id: \.element.id) { idx, leg in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: leg.type == .walk ? "figure.walk" : (leg.line?.isMetro == true ? "tram.fill.tunnel" : "bus.fill"))
                                .font(.caption.weight(.bold))
                                .foregroundStyle(leg.type == .walk ? .secondary : DeviaToTheme.brandAccent)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                if leg.type == .walk {
                                    Text("Cammina \(Int(leg.distanceMeters.rounded())) m (\(leg.durationMinutes) min) verso \(leg.toName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("\(leg.line?.modeLabel ?? "Linea") \(leg.line?.shortName ?? "")\(leg.headsign.map { " → \($0)" } ?? "")")
                                        .font(.caption.weight(.semibold))
                                    Text("Sali: \(leg.fromName)\(leg.fromStop?.code.map { " (Palina \($0))" } ?? "") · Scendi: \(leg.toName)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let dep = leg.departureTimeLabel, leg.type == .transit {
                                Text(dep)
                                    .font(.caption2.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(leg.isRealtime ? DeviaToTheme.statusLiveGreen : .secondary)
                            }
                        }
                        if idx < option.legs.count - 1 {
                            Rectangle()
                                .fill(Color.secondary.opacity(0.25))
                                .frame(width: 2, height: 10)
                                .padding(.leading, 9)
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack {
                Button {
                    withAnimation(.snappy(duration: 0.28)) {
                        showTimeline.toggle()
                    }
                } label: {
                    Label(showTimeline ? "Nascondi tappe" : "Dettagli tappe", systemImage: showTimeline ? "chevron.up" : "list.bullet")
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

    private func transferCheckRow(_ check: TransferConnectionCheck) -> some View {
        let (color, label, icon): (Color, String, String) = switch check.status {
        case .comfortable:
            (DeviaToTheme.statusLiveGreen, "Coincidenza comoda (+\(check.marginMinutes ?? 0) min)", "checkmark.circle.fill")
        case .tight:
            (DeviaToTheme.statusTightAmber, "Coincidenza stretta (+\(check.marginMinutes ?? 0) min)", "exclamationmark.triangle.fill")
        case .missed:
            (DeviaToTheme.statusAlertRed, check.departureLabel != nil ? "Ricalcolata alle \(check.departureLabel!)" : "Nessun passaggio live", "arrow.triangle.2.circlepath")
        case .scheduledOnly:
            (DeviaToTheme.routeOutboundBlue, "Orario programmato", "clock")
        }

        return HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 1) {
                Text("Cambio a \(check.transferStop.name) → \(check.lineName)\(check.departureLabel.map { " alle \($0)" } ?? "")")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                Text("\(label)\(check.isRealtime ? " · Live" : "")")
                    .font(.caption2)
                    .foregroundStyle(color)
            }
            Spacer()
        }
        .padding(8)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
#endif
