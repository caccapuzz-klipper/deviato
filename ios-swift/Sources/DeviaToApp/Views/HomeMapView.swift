#if os(iOS)
import DeviaToCore
import MapKit
import SwiftUI

struct HomeMapView: View {
    @Environment(AppStore.self) private var store
    @State private var cameraPosition: MapCameraPosition = .region(
        MKCoordinateRegion(
            center: GeoCoordinate.turinCenter.clCoordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.06, longitudeDelta: 0.06)
        )
    )
    @State private var sheetDetent: PresentationDetent = .medium
    @State private var isSheetPresented = true

    var body: some View {
        ZStack(alignment: .top) {
            mapLayer
                .ignoresSafeArea()

            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    if let guidance = store.guidance {
                        ActiveGuidanceOverlay(guidance: guidance)
                    } else {
                        brandPill
                        Spacer()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)

                if store.guidance == nil {
                    HStack {
                        Spacer()
                        floatingMapControls
                    }
                    .padding(.horizontal, 14)
                }
            }
        }
        .onChange(of: store.cameraFocusRequest?.id) { _, _ in
            guard let coords = store.cameraFocusRequest?.coordinates, !coords.isEmpty else { return }
            withAnimation(.easeInOut(duration: 0.45)) {
                cameraPosition = regionFitting(coords)
            }
        }
        .sheet(isPresented: $isSheetPresented) {
            HomeBottomSheetContent(sheetDetent: $sheetDetent)
                .presentationDetents([.height(116), .medium, .large], selection: $sheetDetent)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationCornerRadius(24)
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled()
                .sheet(item: Binding(
                    get: { store.activeModal },
                    set: { store.activeModal = $0 }
                )) { route in
                    modalContent(for: route)
                }
        }
    }

    // MARK: - Apple MapKit Layer

    private var mapLayer: some View {
        Map(position: $cameraPosition) {
            UserAnnotation()

            // Active trip or guidance polylines (real GTFS road shapes + MKDirections walk paths).
            if let trip = store.guidance?.option ?? store.selectedTripOption {
                ForEach(trip.legs) { leg in
                    if leg.type == .walk {
                        let walkCoords = store.walkingPolylinesByLegId[leg.id] ?? leg.points.map(\.clCoordinate)
                        if walkCoords.count >= 2 {
                            MapPolyline(coordinates: walkCoords)
                                .stroke(
                                    Color.secondary.opacity(0.85),
                                    style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [6, 7])
                                )
                        }
                    } else if leg.points.count >= 2 {
                        let palette = DeviaToTheme.lineColors(
                            hex: leg.line?.colorHex,
                            isMetro: leg.line?.isMetro ?? false,
                            isTram: leg.line?.isTram ?? false
                        )
                        let strokeColor = leg.hasDeviation ? DeviaToTheme.statusAlertRed : palette.background
                        MapPolyline(coordinates: leg.points.map(\.clCoordinate))
                            .stroke(strokeColor, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                    }
                }

                // Boarding & transfer stop markers (ordered under callout badges).
                ForEach(Array(trip.legs.enumerated()), id: \.element.id) { idx, leg in
                    if leg.type == .transit, let from = leg.fromStop {
                        Annotation(from.name, coordinate: from.coordinate.clCoordinate, anchor: .center) {
                            Circle()
                                .fill(Color(.systemBackground))
                                .frame(width: 12, height: 12)
                                .overlay(Circle().stroke(Color.primary, lineWidth: 2.5))
                        }
                        .annotationTitles(.hidden)

                        Annotation("", coordinate: from.coordinate.clCoordinate, anchor: .bottom) {
                            LineBadgeView(
                                text: leg.line?.shortName ?? "",
                                colorHex: leg.line?.colorHex,
                                isMetro: leg.line?.isMetro ?? false,
                                isTram: leg.line?.isTram ?? false,
                                hasDeviation: leg.hasDeviation,
                                compact: true
                            )
                            .offset(y: -14)
                            .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
                        }
                        .annotationTitles(.hidden)
                    }
                    if idx == trip.legs.count - 1, let dest = leg.points.last {
                        Annotation("Destinazione", coordinate: dest.clCoordinate, anchor: .bottom) {
                            Image(systemName: "mappin.circle.fill")
                                .font(.title2)
                                .foregroundStyle(DeviaToTheme.statusAlertRed, .white)
                                .shadow(radius: 3)
                        }
                        .annotationTitles(.hidden)
                    }
                }
            } else if let lineStatus = store.selectedLineStatus {
                // Selected line full route shapes.
                ForEach(filteredShapes(lineStatus)) { shape in
                    if shape.points.count >= 2 {
                        let color = shape.directionId == 0
                            ? DeviaToTheme.routeOutboundBlue
                            : DeviaToTheme.routeInboundGreen
                        MapPolyline(coordinates: shape.points.map(\.clCoordinate))
                            .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    }
                }

                // Deviation overlays in red.
                ForEach(lineStatus.reports) { report in
                    if let geom = report.deviatedGeometry, geom.count >= 2 {
                        MapPolyline(coordinates: geom.map(\.clCoordinate))
                            .stroke(DeviaToTheme.statusAlertRed, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                    }
                }

                // Stop markers for active direction.
                if let primaryShape = filteredShapes(lineStatus).first {
                    let skipped = lineStatus.allSkippedStopIds
                    ForEach(primaryShape.stops) { stop in
                        let isSkipped = skipped.contains(stop.id)
                        Annotation(stop.name, coordinate: stop.coordinate.clCoordinate) {
                            Button {
                                store.activeModal = .stop(stop)
                            } label: {
                                Circle()
                                    .fill(isSkipped ? DeviaToTheme.statusAlertRed : Color(.systemBackground))
                                    .frame(width: isSkipped ? 10 : 8, height: isSkipped ? 10 : 8)
                                    .overlay(
                                        Circle().stroke(
                                            isSkipped ? .white : (primaryShape.directionId == 0 ? DeviaToTheme.routeOutboundBlue : DeviaToTheme.routeInboundGreen),
                                            lineWidth: 2
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        .annotationTitles(.hidden)
                    }
                }
            }

            // Live vehicles overlay (Bus / Tram).
            ForEach(store.liveVehicles) { vehicle in
                Annotation(vehicle.vehicleId, coordinate: vehicle.coordinate.clCoordinate) {
                    ZStack {
                        Circle()
                            .fill(DeviaToTheme.brandAccent)
                            .frame(width: 24, height: 24)
                            .overlay(Circle().stroke(Color.white, lineWidth: 2))
                            .shadow(color: .black.opacity(0.25), radius: 3)
                        Image(systemName: "bus.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(DeviaToTheme.brandInk)
                    }
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls {
            MapCompass()
        }
    }

    private func filteredShapes(_ status: LineStatus) -> [RouteShape] {
        if let dir = store.selectedLineDirectionFilter {
            return status.shapes.filter { $0.directionId == dir }
        }
        var out: [RouteShape] = []
        if let d0 = status.mainShape(directionId: 0) { out.append(d0) }
        if let d1 = status.mainShape(directionId: 1) { out.append(d1) }
        return out.isEmpty ? Array(status.shapes.prefix(2)) : out
    }

    private var brandPill: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(DeviaToTheme.brandAccent)
                    .frame(width: 28, height: 28)
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(DeviaToTheme.brandInk)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("DeviaTo")
                    .font(.subheadline.weight(.bold))
                Text(store.lines.isEmpty ? "Caricamento rete…" : "Torino · GTT")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if store.selectedLineStatus != nil {
                Button {
                    store.clearSelectedLine()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 4)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }

    private var floatingMapControls: some View {
        VStack(spacing: 8) {
            Button {
                store.requestLocationRecenter()
            } label: {
                Image(systemName: store.hasLiveLocation ? "location.fill" : "location")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(.regularMaterial, in: Circle())
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            }
            .buttonStyle(.plain)

            Button {
                Task { await store.refreshIndex(force: true) }
            } label: {
                Group {
                    if store.isLoadingIndex {
                        ProgressView()
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
                .frame(width: 40, height: 40)
                .background(.regularMaterial, in: Circle())
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func modalContent(for route: SelectedSheetRoute) -> some View {
        switch route {
        case .line(let line):
            LineDetailSheet(line: line)
                .environment(store)
        case .stop(let stop):
            StopDetailSheet(stop: stop)
                .environment(store)
        case .unifiedSearch(let pickingOrigin):
            UnifiedSearchSheet(pickingOrigin: pickingOrigin)
                .environment(store)
        case .tripPlanner:
            TripPlannerSheet()
                .environment(store)
        }
    }

    private func regionFitting(_ coords: [GeoCoordinate]) -> MapCameraPosition {
        if coords.count == 1 {
            return .region(
                MKCoordinateRegion(
                    center: coords[0].clCoordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
                )
            )
        }
        var minLat = coords[0].latitude
        var maxLat = coords[0].latitude
        var minLon = coords[0].longitude
        var maxLon = coords[0].longitude
        for c in coords {
            minLat = min(minLat, c.latitude)
            maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude)
            maxLon = max(maxLon, c.longitude)
        }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2.0, longitude: (minLon + maxLon) / 2.0)
        let latDelta = max(0.012, (maxLat - minLat) * 1.45)
        let lonDelta = max(0.012, (maxLon - minLon) * 1.45)
        return .region(MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)))
    }
}

// MARK: - Persistent Native Bottom Sheet

private enum HomeTab: String, CaseIterable {
    case favorites = "Preferiti"
    case allLines = "Tutte le linee"
}

private struct HomeBottomSheetContent: View {
    @Environment(AppStore.self) private var store
    @Binding var sheetDetent: PresentationDetent
    @State private var selectedTab: HomeTab = .favorites
    @State private var lineFilter = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                // Single unified search bar
                Button {
                    store.openDestinationSearch()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        Text("Dove vuoi andare? (indirizzo, luogo o fermata)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                            .foregroundStyle(DeviaToTheme.brandAccent)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 14)

                Picker("Sezione", selection: $selectedTab) {
                    ForEach(HomeTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                ScrollView {
                    if selectedTab == .favorites {
                        favoritesSection
                    } else {
                        allLinesSection
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
        }
    }

    private var favoritesSection: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            if store.favoriteStops.isEmpty && store.savedLines.isEmpty && store.savedJourneys.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "star.circle.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(DeviaToTheme.brandAccent)
                    Text("Salva le tue linee e fermate")
                        .font(.headline)
                    Text("Apri «Tutte le linee» per seguire deviazioni in tempo reale o cercare una fermata per il Widget Home.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        selectedTab = .allLines
                    } label: {
                        Text("Esplora linee GTT")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(DeviaToTheme.brandInk)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(DeviaToTheme.brandAccent, in: Capsule())
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .padding(.horizontal, 24)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 16)
            }

            if !store.favoriteStops.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Fermate preferite")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .padding(.horizontal, 20)

                    ForEach(store.favoriteStops) { fav in
                        Button {
                            let stop = TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate)
                            store.activeModal = .stop(stop)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: store.widgetStopId == fav.id ? "rectangle.inset.filled" : "mappin.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(store.widgetStopId == fav.id ? DeviaToTheme.brandAccent : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(fav.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 6) {
                                        if let code = fav.code {
                                            Text("Palina \(code)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        if store.widgetStopId == fav.id {
                                            StatusPillView(label: "Widget", color: DeviaToTheme.brandAccent, icon: "square.grid.2x2.fill")
                                        }
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(14)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                    }
                }
            }

            if !store.savedLines.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Linee salvate")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        Spacer()
                        Button("+ Aggiungi") {
                            selectedTab = .allLines
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 20)

                    ForEach(store.savedLines) { line in
                        lineRow(line)
                    }
                }
            }

            if !store.savedJourneys.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Percorsi salvati")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .padding(.horizontal, 20)

                    ForEach(store.savedJourneys) { journey in
                        Button {
                            store.openSavedJourney(journey)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                                    .foregroundStyle(DeviaToTheme.brandAccent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(journey.destinationName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("Da \(journey.originName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(14)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                    }
                }
            }
        }
        .padding(.vertical, 10)
    }

    private var allLinesSection: some View {
        LazyVStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(.secondary)
                TextField("Filtra linea (es. M1, 4, 15, 72…)", text: $lineFilter)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                if !lineFilter.isEmpty {
                    Button {
                        lineFilter = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 4)

            if let error = store.indexError {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(DeviaToTheme.statusAlertRed)
                    .padding()
            } else if filteredLines.isEmpty && store.isLoadingIndex {
                ProgressView("Caricamento linee GTT…")
                    .padding(32)
            } else {
                ForEach(filteredLines) { line in
                    lineRow(line)
                }
            }
        }
        .padding(.bottom, 20)
    }

    private var filteredLines: [TransitLine] {
        let q = lineFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.lines }
        return store.lines.filter {
            $0.shortName.lowercased().contains(q) ||
            ($0.longName?.lowercased().contains(q) ?? false)
        }
    }

    private func lineRow(_ line: TransitLine) -> some View {
        let hasDev = store.deviationsSummary?.hasDeviation(routeId: line.routeId) ?? false
        return Button {
            store.activeModal = .line(line)
            Task { await store.selectLineOnMap(line) }
        } label: {
            HStack(spacing: 12) {
                LineBadgeView(
                    text: line.shortName,
                    colorHex: line.colorHex,
                    isMetro: line.isMetro,
                    isTram: line.isTram,
                    hasDeviation: hasDev
                )
                .frame(minWidth: 54, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(line.longName ?? "\(line.modeLabel) \(line.shortName)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(line.isMetro ? "Orario statico programmato" : line.modeLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if hasDev {
                    StatusPillView(label: "Deviata", color: DeviaToTheme.statusAlertRed, icon: "exclamationmark.triangle.fill")
                } else {
                    StatusPillView(label: "Regolare", color: DeviaToTheme.statusLiveGreen)
                }

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }
}
#endif
