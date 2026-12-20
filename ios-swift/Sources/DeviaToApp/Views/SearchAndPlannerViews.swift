#if os(iOS)
import DeviaToCore
@preconcurrency import MapKit
import SwiftUI

// MARK: - Unified Search (MKLocalSearch + GTT Stops)

struct UnifiedSearchSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let pickingOrigin: Bool

    @State private var query = ""
    @State private var placeResults: [MKMapItem] = []
    @State private var isSearchingPlaces = false
    @State private var searchTask: Task<Void, Never>?

    private var matchingStops: [SearchableStop] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            return Array(store.stopIndex.stops.prefix(6))
        }
        return store.stopIndex.search(query: query, limit: 8)
    }

    var body: some View {
        NavigationStack {
            List {
                if pickingOrigin {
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

                if !placeResults.isEmpty {
                    Section("Luoghi e indirizzi") {
                        ForEach(placeResults, id: \.self) { item in
                            let coord = item.placemark.coordinate
                            Button {
                                let selection = PlaceSelection(
                                    id: "\(coord.latitude),\(coord.longitude)-\(item.name ?? "")",
                                    name: item.name ?? item.placemark.title ?? "Luogo",
                                    subtitle: item.placemark.title,
                                    coordinate: GeoCoordinate(latitude: coord.latitude, longitude: coord.longitude),
                                    stop: nil
                                )
                                store.applyPlaceSelection(selection, pickingOrigin: pickingOrigin)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "mappin.and.ellipse")
                                        .foregroundStyle(DeviaToTheme.brandAccent)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name ?? "Indirizzo")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        if let sub = item.placemark.title {
                                            Text(sub)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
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

                Section("Fermate GTT") {
                    if matchingStops.isEmpty {
                        Text("Nessuna fermata trovata")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(matchingStops) { item in
                            Button {
                                let selection = PlaceSelection(
                                    id: "stop-\(item.stop.id)",
                                    name: item.stop.name,
                                    subtitle: item.stop.code.map { "Palina \($0)" },
                                    coordinate: item.stop.coordinate,
                                    stop: item.stop
                                )
                                store.applyPlaceSelection(selection, pickingOrigin: pickingOrigin)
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
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(pickingOrigin ? "Da dove parti?" : "Dove vuoi andare?")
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
            try? await Task.sleep(for: .milliseconds(280))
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

// MARK: - Trip Planner Sheet (Max 2 Transfers + Live Transfer Check)

struct TripPlannerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                routeInputsCard
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                HStack(spacing: 10) {
                    Toggle(isOn: Binding(
                        get: { store.preferLessWalking },
                        set: { newVal in
                            store.preferLessWalking = newVal
                            Task { await store.computeTrips() }
                        }
                    )) {
                        Label("Meno a piedi", systemImage: "figure.walk")
                            .font(.subheadline.weight(.medium))
                    }
                    .toggleStyle(.button)
                    .tint(DeviaToTheme.brandAccent)

                    Spacer()

                    Button {
                        store.saveCurrentJourney()
                    } label: {
                        Label("Salva", systemImage: "bookmark")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.destinationPlace == nil)
                }
                .padding(.horizontal, 16)

                ScrollView {
                    if store.isPlanningTrips {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Calcolo percorsi reali e verifica coincidenze live…")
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
                            Text("Prova a cambiare origine, destinazione o disattivare «Meno a piedi».")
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
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Percorsi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { dismiss() }
                }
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

    private var routeInputsCard: some View {
        VStack(spacing: 0) {
            Button {
                store.openOriginSearch()
            } label: {
                HStack(spacing: 10) {
                    Text("Da")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .leading)
                    Text(store.originPlace?.name ?? "La tua posizione")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
            }
            .buttonStyle(.plain)

            Divider().padding(.leading, 46)

            Button {
                store.openDestinationSearch()
            } label: {
                HStack(spacing: 10) {
                    Text("A")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(DeviaToTheme.brandAccent)
                        .frame(width: 24, alignment: .leading)
                    Text(store.destinationPlace?.name ?? "Scegli destinazione")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
            }
            .buttonStyle(.plain)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct TripOptionCardView: View {
    let option: TripOption
    let isSelected: Bool
    let onSelect: () -> Void
    let onStart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row: times + duration
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("\(option.totalMinutes) min")
                            .font(.title3.weight(.bold))
                            .monospacedDigit()
                        if option.transfers == 0 {
                            StatusPillView(label: "Diretto", color: DeviaToTheme.statusLiveGreen)
                        } else {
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

            // First boarding status or no upcoming warning
            if let first = option.transitLegs.first {
                if first.noUpcomingDeparture {
                    Label("Nessun passaggio imminente per \(first.line?.shortName ?? "") a \(first.fromName)", systemImage: "exclamationmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(DeviaToTheme.statusAlertRed)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: first.isMetroStatic ? "clock" : (first.isRealtime ? "dot.radiowaves.left.and.right" : "clock"))
                            .font(.caption2)
                            .foregroundStyle(first.isRealtime ? DeviaToTheme.statusLiveGreen : .secondary)
                        Text(first.isMetroStatic
                             ? "Metro \(first.line?.shortName ?? "M1") · Programmato \(first.departureTimeLabel ?? "")"
                             : "Partenza \(first.departureTimeLabel ?? "") da \(first.fromName)\(first.fromStop?.code.map { " (\($0))" } ?? "")\(first.isRealtime ? " · Live" : "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Two-phase transfer connection verification rows
            ForEach(Array(option.transitLegs.compactMap(\.transferCheck).enumerated()), id: \.offset) { _, check in
                transferCheckRow(check)
            }

            HStack {
                Spacer()
                Button(action: onStart) {
                    HStack(spacing: 6) {
                        Image(systemName: "location.north.fill")
                            .font(.caption.weight(.bold))
                        Text("Avvia guida")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(DeviaToTheme.brandInk)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(DeviaToTheme.brandAccent, in: Capsule())
                }
                .buttonStyle(.plain)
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
            (DeviaToTheme.statusAlertRed, check.departureLabel != nil ? "Ricalcolata alle \(check.departureLabel!)" : "Nessun passaggio trovato", "arrow.triangle.2.circlepath")
        case .scheduledOnly:
            (.secondary, "Orario statico GTFS (Metro)", "tram.fill.tunnel")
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
