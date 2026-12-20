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

                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section("Destinazioni rapide") {
                        ForEach(AppStore.quickTurinHubs) { hub in
                            Button {
                                store.applyPlaceSelection(hub, pickingOrigin: pickingOrigin)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "bolt.circle.fill")
                                        .foregroundStyle(DeviaToTheme.brandAccent)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hub.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        if let sub = hub.subtitle {
                                            Text(sub)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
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
            .deviatoSoftScrollEdge()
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
            try? await Task.sleep(for: .milliseconds(260))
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

// MARK: - Intuitive Directions Planner (Swap Da↔A, Quick Chips, Expandable Step Timeline)

struct TripPlannerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var swapCount = 0
    @State private var savedFeedbackCount = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                routeInputsCard
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                // Quick destination chips when user hasn't picked a destination yet
                if store.destinationPlace == nil {
                    quickDestinationsStrip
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
                                .font(.subheadline.weight(.medium))
                        }
                        .toggleStyle(.button)
                        .tint(DeviaToTheme.brandAccent)

                        Spacer()

                        Button {
                            store.saveCurrentJourney()
                            savedFeedbackCount += 1
                        } label: {
                            Label("Salva", systemImage: "bookmark.fill")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .sensoryFeedback(.success, trigger: savedFeedbackCount)
                    }
                    .padding(.horizontal, 16)
                }

                ScrollView {
                    if store.destinationPlace == nil {
                        emptyDestinationPrompt
                    } else if store.isPlanningTrips {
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

            // 1-tap Swap Origin <-> Destination button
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

    private var quickDestinationsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AppStore.quickTurinHubs) { hub in
                    Button {
                        store.applyPlaceSelection(hub, pickingOrigin: false)
                    } label: {
                        Label(hub.name, systemImage: "mappin.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                ForEach(store.favoriteStops.prefix(3)) { fav in
                    Button {
                        let stop = TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate)
                        store.startDirections(to: stop)
                    } label: {
                        Label(fav.name, systemImage: "star.fill")
                            .font(.caption.weight(.semibold))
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

    private var emptyDestinationPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                .font(.system(size: 40))
                .foregroundStyle(DeviaToTheme.brandAccent)
            Text("Scegli dove andare")
                .font(.headline)
            Text("Tocca «Scegli destinazione…» o seleziona una meta rapida qui sopra: calcoliamo il percorso reale GTT (fino a 2 cambi + Metro M1) verificando le coincidenze in tempo reale.")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row: times + duration
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("\(option.totalMinutes) min")
                            .font(.title3.weight(.bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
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
                        if first.isRealtime && !first.isMetroStatic {
                            LivePulseDot(color: DeviaToTheme.statusLiveGreen, size: 6)
                        } else {
                            Image(systemName: "clock")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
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
