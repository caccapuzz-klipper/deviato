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
    @State private var refreshSpinCount = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            mapLayer
                .ignoresSafeArea()

            // Top floating controls & Active Guidance (always directly interactive)
            VStack(spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    if let guidance = store.guidance {
                        ActiveGuidanceOverlay(guidance: guidance)
                    } else {
                        topBarControls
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
                Spacer()
            }
            .zIndex(2)

            // During active guidance: clean bottom trip summary bar + accessible GPS recenter button!
            // Outside guidance: isolated 120Hz draggable bottom sheet.
            if let guidance = store.guidance {
                VStack(spacing: 10) {
                    HStack {
                        Spacer()
                        Button {
                            store.requestLocationRecenter()
                        } label: {
                            Image(systemName: store.hasLiveLocation ? "location.fill" : "location")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 44, height: 44)
                                .deviatoGlassCircle(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Ricentra sulla mia posizione")
                    }
                    .padding(.horizontal, 14)

                    guidanceBottomSummaryBar(guidance)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                }
                .zIndex(3)
            } else {
                HomeDraggableSheetView()
                    .zIndex(3)
            }
        }
        .onChange(of: store.cameraFocusRequest?.id) { _, _ in
            guard let coords = store.cameraFocusRequest?.coordinates, !coords.isEmpty else { return }
            withAnimation(.easeInOut(duration: 0.28)) {
                cameraPosition = regionFitting(coords, forGuidance: store.guidance != nil)
            }
        }
        .sheet(item: Binding(
            get: { store.activeModal },
            set: { store.activeModal = $0 }
        )) { route in
            modalContent(for: route)
        }
    }

    // MARK: - Top Bar & Floating Controls (Liquid Glass grouped)

    @ViewBuilder
    private var topBarControls: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 12) {
                topBarRow
            }
        } else {
            topBarRow
        }
    }

    private var topBarRow: some View {
        HStack(spacing: 10) {
            Button {
                store.activeModal = .settings
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 44, height: 44)
                    .deviatoGlassCircle(interactive: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Apri menu e impostazioni")

            brandPill
        }
    }

    private func guidanceBottomSummaryBar(_ guidance: ActiveGuidanceState) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let arr = guidance.option.arrivalTime {
                        Text("Arrivo \(TimeFormatterUtil.hhmm(arr))")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                    }
                    Text("· \(guidance.option.totalMinutes) min")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text(guidance.option.legs.last?.toStop?.cleanName ?? guidance.option.legs.last?.toName ?? "Destinazione")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                store.activeModal = .tripPlanner
            } label: {
                Text("Alternative")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.secondary.opacity(0.18), in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.smooth(duration: 0.22)) {
                    store.stopGuidance()
                }
            } label: {
                Text("Termina")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(DeviaToTheme.statusAlertRed, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .deviatoGlassCapsule(interactive: true)
    }

    private var brandPill: some View {
        let devCount = store.totalDeviatedLinesCount
        let hasMapOverlay = store.selectedLineStatus != nil || store.selectedTripOption != nil
        return HStack(spacing: 8) {
            DeviaToLogoView(size: 30)
            Button {
                if devCount > 0 {
                    store.requestDeviatedLinesFilterTrigger += 1
                } else {
                    store.requestLocationRecenter()
                }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text("DeviaTo")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 4) {
                        Circle()
                            .fill(devCount > 0 ? DeviaToTheme.statusAlertRed : DeviaToTheme.statusLiveGreen)
                            .frame(width: 6, height: 6)
                        Text(devCount > 0 ? "\(devCount) deviazioni" : "Rete regolare")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(devCount > 0 ? DeviaToTheme.statusAlertRed : .secondary)
                    }
                }
            }
            .buttonStyle(.plain)

            if hasMapOverlay {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        store.clearMapSelection()
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
                .accessibilityLabel("Pulisci percorso dalla mappa")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .deviatoGlassCapsule(interactive: true)
    }

    @ViewBuilder
    private var floatingMapControls: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 12) {
                floatingControlsStack
            }
        } else {
            floatingControlsStack
        }
    }

    private var floatingControlsStack: some View {
        VStack(spacing: 10) {
            Button {
                store.requestLocationRecenter()
            } label: {
                Image(systemName: store.hasLiveLocation ? "location.fill" : "location")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .deviatoGlassCircle(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Centra sulla mia posizione")

            Button {
                refreshSpinCount += 1
                Task { await store.refreshIndex(force: true) }
            } label: {
                Group {
                    if store.isLoadingIndex {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .semibold))
                            .deviatoRotateEffect(value: refreshSpinCount)
                    }
                }
                .frame(width: 42, height: 42)
                .deviatoGlassCircle(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Aggiorna dati GTT")

            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    store.mapStyleChoice = store.mapStyleChoice == .standard ? .hybrid : .standard
                }
            } label: {
                Image(systemName: store.mapStyleChoice == .standard ? "map" : "globe.europe.africa.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .deviatoGlassCircle(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cambia stile mappa")
        }
    }

    // MARK: - Apple MapKit Layer

    private var activeMapStyle: MapStyle {
        switch store.mapStyleChoice {
        case .standard:
            .standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll)
        case .hybrid:
            .hybrid(elevation: .flat, pointsOfInterest: .excludingAll)
        }
    }

    private var mapLayer: some View {
        Map(position: $cameraPosition) {
            UserAnnotation()

            if let trip = store.guidance?.option ?? store.selectedTripOption {
                ForEach(store.fullRouteBackgroundLines) { line in
                    MapPolyline(coordinates: line.coordinates)
                        .stroke(
                            line.color.opacity(line.opacity),
                            style: StrokeStyle(lineWidth: line.lineWidth, lineCap: .round, lineJoin: .round)
                        )
                }

                ForEach(store.activeTripSegmentLines) { line in
                    if line.isDashed {
                        MapPolyline(coordinates: line.coordinates)
                            .stroke(
                                line.color.opacity(line.opacity),
                                style: StrokeStyle(lineWidth: line.lineWidth, lineCap: .round, dash: [6, 7])
                            )
                    } else {
                        MapPolyline(coordinates: line.coordinates)
                            .stroke(
                                line.color.opacity(line.opacity),
                                style: StrokeStyle(lineWidth: line.lineWidth, lineCap: .round, lineJoin: .round)
                            )
                    }
                }

                ForEach(Array(trip.legs.enumerated()), id: \.element.id) { idx, leg in
                    tripLegAnnotations(idx: idx, leg: leg, totalLegs: trip.legs.count)
                }
            } else if let lineStatus = store.selectedLineStatus {
                ForEach(filteredShapes(lineStatus)) { shape in
                    lineShapePolyline(shape)
                }
                ForEach(lineStatus.reports) { report in
                    deviationReportPolyline(report)
                }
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

            // Live buses/trams across all tracked lines
            ForEach(store.liveVehicles) { vehicle in
                let norm = RouteKeyNormalizer.normalize(vehicle.routeId)
                let color = store.tripRouteColorsByNormalizedKey[norm] ?? DeviaToTheme.brandAccent
                let textColor: Color = (color == DeviaToTheme.brandAccent) ? DeviaToTheme.brandInk : .white
                Annotation(norm, coordinate: vehicle.coordinate.clCoordinate) {
                    ZStack {
                        Circle()
                            .fill(color)
                            .frame(width: 28, height: 28)
                            .overlay(Circle().stroke(Color.white, lineWidth: 2.2))
                            .shadow(color: .black.opacity(0.28), radius: 4, y: 1)
                        Text(norm)
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(textColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, 2)
                    }
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(activeMapStyle)
        .mapControls {
            MapCompass()
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 12).onChanged { _ in
                if store.guidance == nil {
                    store.collapseSheetTrigger += 1
                }
            }
        )
    }

    @MapContentBuilder
    private func tripLegAnnotations(idx: Int, leg: TripLeg, totalLegs: Int) -> some MapContent {
        // Origin pin on the first leg
        if idx == 0, let origin = leg.points.first {
            Annotation("Partenza", coordinate: origin.clCoordinate, anchor: .center) {
                Circle()
                    .fill(DeviaToTheme.routeOutboundBlue)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().stroke(.white, lineWidth: 2.5))
                    .shadow(radius: 3)
            }
            .annotationTitles(.hidden)
        }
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
        if idx == totalLegs - 1, let dest = leg.points.last {
            Annotation("Destinazione", coordinate: dest.clCoordinate, anchor: .bottom) {
                Image(systemName: "mappin.circle.fill")
                    .font(.title2)
                    .foregroundStyle(DeviaToTheme.statusAlertRed, .white)
                    .shadow(radius: 3)
            }
            .annotationTitles(.hidden)
        }
    }

    @MapContentBuilder
    private func lineShapePolyline(_ shape: RouteShape) -> some MapContent {
        if shape.points.count >= 2 {
            let color = shape.directionId == 0
                ? DeviaToTheme.routeOutboundBlue
                : DeviaToTheme.routeInboundGreen
            MapPolyline(coordinates: shape.points.map(\.clCoordinate))
                .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
    }

    @MapContentBuilder
    private func deviationReportPolyline(_ report: LineDeviationReport) -> some MapContent {
        if let geom = report.deviatedGeometry, geom.count >= 2 {
            MapPolyline(coordinates: geom.map(\.clCoordinate))
                .stroke(DeviaToTheme.statusAlertRed, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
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

    @ViewBuilder
    private func modalContent(for route: SelectedSheetRoute) -> some View {
        switch route {
        case .line(let line):
            LineDetailSheet(line: line)
                .environment(store)
        case .stop(let stop):
            StopDetailSheet(stop: stop)
                .environment(store)
        case .unifiedSearch(let pickingOrigin, let savingFavoritePreset):
            UnifiedSearchSheet(pickingOrigin: pickingOrigin, savingFavoritePreset: savingFavoritePreset)
                .environment(store)
        case .tripPlanner:
            TripPlannerSheet()
                .environment(store)
        case .settings:
            MenuAndSettingsSheet()
                .environment(store)
        }
    }

    private func regionFitting(_ coords: [GeoCoordinate], forGuidance: Bool = false) -> MapCameraPosition {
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
        let rawLatDelta = max(0.008, maxLat - minLat)
        let rawLonDelta = max(0.008, maxLon - minLon)
        let latMultiplier = forGuidance ? 2.15 : 1.55
        let lonMultiplier = forGuidance ? 1.75 : 1.45
        let latDelta = max(0.014, rawLatDelta * latMultiplier)
        let lonDelta = max(0.014, rawLonDelta * lonMultiplier)
        // Shift center slightly north so route badges stay below the top guidance overlay!
        let centerLat = (minLat + maxLat) / 2.0 + (forGuidance ? latDelta * 0.14 : 0)
        let center = CLLocationCoordinate2D(latitude: centerLat, longitude: (minLon + maxLon) / 2.0)
        return .region(MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)))
    }
}

// MARK: - Isolated 120Hz Draggable Bottom Sheet (ZERO Map re-renders during drag, ZERO bottom gap!)

private enum SheetSnap: CaseIterable {
    case collapsed
    case medium
    case expanded
}

enum HomeTab: String, CaseIterable {
    case favorites = "Preferiti"
    case allLines = "Tutte le linee"
}

private struct HomeDraggableSheetView: View {
    @Environment(AppStore.self) private var store
    @State private var sheetSnap: SheetSnap = .medium
    @GestureState private var sheetDragY: CGFloat = 0
    @State private var selectedTab: HomeTab = .favorites
    @State private var onlyDeviatedLines = false
    @State private var lineFilter = ""
    @Namespace private var tabNS

    var body: some View {
        GeometryReader { geo in
            let safeH = geo.size.height
            let bottomInset = geo.safeAreaInsets.bottom
            let collapsedH: CGFloat = 86 + bottomInset
            let mediumH: CGFloat = max(290, safeH * 0.44) + bottomInset
            let expandedH: CGFloat = safeH * 0.88 + bottomInset

            let baseH: CGFloat = switch sheetSnap {
            case .collapsed: collapsedH
            case .medium: mediumH
            case .expanded: expandedH
            }
            let currentH = max(collapsedH, min(expandedH, baseH - sheetDragY))

            VStack(spacing: 0) {
                Spacer(minLength: 0)

                VStack(spacing: 0) {
                    // Full top header is effortlessly draggable (handle + search bar + tab bar!)
                    VStack(spacing: 10) {
                        // Generous tap/drag handle pill (tap toggles collapsed <-> medium!)
                        VStack(spacing: 0) {
                            Capsule()
                                .fill(Color.secondary.opacity(0.45))
                                .frame(width: 44, height: 5)
                                .padding(.top, 10)
                                .padding(.bottom, 6)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.86)) {
                                sheetSnap = (sheetSnap == .collapsed) ? .medium : .collapsed
                            }
                        }

                        sheetHeaderBar
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 3)
                            .updating($sheetDragY) { value, state, _ in
                                state = value.translation.height
                            }
                            .onEnded { value in
                                let dy = value.translation.height
                                let pred = value.predictedEndTranslation.height
                                let target: SheetSnap
                                // Effortless directional flick: a short 40pt swipe immediately steps up/down!
                                if dy > 40 || pred > 85 {
                                    switch sheetSnap {
                                    case .expanded: target = (dy > 220 || pred > 320) ? .collapsed : .medium
                                    case .medium, .collapsed: target = .collapsed
                                    }
                                } else if dy < -40 || pred < -85 {
                                    switch sheetSnap {
                                    case .collapsed: target = (dy < -220 || pred < -320) ? .expanded : .medium
                                    case .medium, .expanded: target = .expanded
                                    }
                                } else {
                                    let projected = baseH - pred
                                    if projected < (collapsedH + mediumH) / 2 {
                                        target = .collapsed
                                    } else if projected < (mediumH + expandedH) / 2 {
                                        target = .medium
                                    } else {
                                        target = .expanded
                                    }
                                }
                                withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
                                    sheetSnap = target
                                }
                            }
                    )

                    if sheetSnap != .collapsed {
                        ScrollView {
                            if selectedTab == .favorites {
                                favoritesSection(bottomInset: bottomInset)
                            } else {
                                allLinesSection(bottomInset: bottomInset)
                            }
                        }
                        .transaction { $0.animation = nil }
                        .deviatoSoftScrollEdge()
                        .padding(.top, 6)
                    }
                }
                .frame(height: currentH, alignment: .top)
                .frame(maxWidth: .infinity)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 26,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 26,
                        style: .continuous
                    )
                    .fill(Color(.systemGroupedBackground))
                    .shadow(color: .black.opacity(0.18), radius: 16, y: -4)
                )
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .onChange(of: store.requestDeviatedLinesFilterTrigger) { _, _ in
            selectedTab = .allLines
            onlyDeviatedLines = true
            withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.86)) {
                sheetSnap = .expanded
            }
        }
        .onChange(of: store.collapseSheetTrigger) { _, _ in
            withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.86)) {
                sheetSnap = .collapsed
            }
        }
        .onChange(of: store.guidance?.option.id) { _, newVal in
            if newVal != nil {
                withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.86)) {
                    sheetSnap = .collapsed
                }
            }
        }
    }

    private var sheetHeaderBar: some View {
        VStack(spacing: 10) {
            // Spacious Search Bar ("Dove vai?") + Compact "Direzioni" CTA
            HStack(spacing: 10) {
                Button {
                    store.openDestinationSearch()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        Text("Dove vai?")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    store.activeModal = .tripPlanner
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                            .font(.subheadline.weight(.bold))
                        Text("Direzioni")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(DeviaToTheme.brandInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(DeviaToTheme.brandAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

            if sheetSnap != .collapsed {
                // Fast matchedGeometryEffect tab bar (auto-expands sheet on "Tutte le linee"!)
                HStack(spacing: 6) {
                    ForEach(HomeTab.allCases, id: \.self) { tab in
                        let isSelected = selectedTab == tab
                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                selectedTab = tab
                                if tab == .allLines && sheetSnap == .medium {
                                    sheetSnap = .expanded
                                }
                            }
                        } label: {
                            Text(tab.rawValue)
                                .font(.subheadline.weight(isSelected ? .bold : .medium))
                                .foregroundStyle(isSelected ? DeviaToTheme.brandInk : .secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(DeviaToTheme.brandAccent)
                                            .matchedGeometryEffect(id: "homeTabPill", in: tabNS)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
    }

    private func favoritesSection(bottomInset: CGFloat) -> some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if store.favoritePlaces.isEmpty && store.favoriteStops.isEmpty && store.savedLines.isEmpty {
                VStack(spacing: 12) {
                    DeviaToLogoView(size: 56)
                    Text("Salva Casa, fermate e linee")
                        .font(.headline)
                    Text("Aggiungi il tuo indirizzo di Casa o cerca una fermata e una linea GTT per averli sempre a portata di mano.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button {
                            store.openSearchToAddFavorite(presetLabel: "Casa")
                        } label: {
                            Label("Aggiungi Casa", systemImage: "house.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(DeviaToTheme.brandInk)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(DeviaToTheme.brandAccent, in: Capsule())
                        }
                        Button {
                            withAnimation(.snappy(duration: 0.22)) { selectedTab = .allLines }
                        } label: {
                            Text("Tutte le linee")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color.secondary.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .padding(.horizontal, 20)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 16)
            }

            if !store.favoritePlaces.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Indirizzi preferiti")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        Spacer()
                        Button("+ Aggiungi") {
                            store.openSearchToAddFavorite(presetLabel: "Preferito")
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 20)

                    ForEach(store.favoritePlaces) { place in
                        Button {
                            store.startDirections(to: place)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: place.icon)
                                    .font(.title3)
                                    .foregroundStyle(DeviaToTheme.brandAccent)
                                    .frame(width: 26)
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
                                Spacer()
                                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DeviaToTheme.brandAccent)
                            }
                            .padding(14)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                store.removeFavoritePlace(place.id)
                            } label: {
                                Label("Rimuovi indirizzo", systemImage: "trash")
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }

            if !store.favoriteStops.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Fermate preferite")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .padding(.horizontal, 20)

                    ForEach(store.favoriteStops) { fav in
                        let stop = TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate)
                        Button {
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
                        .contextMenu {
                            Button {
                                store.startDirections(to: stop)
                            } label: {
                                Label("Direzioni verso questa fermata", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            }
                            Button {
                                store.setWidgetStop(stop, arrivals: nil)
                            } label: {
                                Label("Mostra nel Widget Home", systemImage: "square.grid.2x2.fill")
                            }
                            Button(role: .destructive) {
                                store.toggleFavoriteStop(stop)
                            } label: {
                                Label("Rimuovi dai preferiti", systemImage: "star.slash")
                            }
                        }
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
                            withAnimation(.snappy(duration: 0.22)) { selectedTab = .allLines }
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 20)

                    ForEach(store.savedLines) { line in
                        lineRow(line)
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.bottom, bottomInset + 16)
    }

    private func allLinesSection(bottomInset: CGFloat) -> some View {
        LazyVStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(.secondary)
                TextField("Filtra linea (es. M1, 4, 15, 72…)", text: $lineFilter)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .onTapGesture {
                        withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.86)) {
                            sheetSnap = .expanded
                        }
                    }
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

            HStack {
                Button {
                    withAnimation(.snappy(duration: 0.22)) { onlyDeviatedLines.toggle() }
                } label: {
                    Label(
                        onlyDeviatedLines ? "Solo linee deviate (attivo)" : "Mostra solo linee deviate",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(onlyDeviatedLines ? .white : DeviaToTheme.statusAlertRed)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(onlyDeviatedLines ? DeviaToTheme.statusAlertRed : DeviaToTheme.statusAlertRed.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 16)

            if let error = store.indexError {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(DeviaToTheme.statusAlertRed)
                    .padding()
            } else if filteredLines.isEmpty && store.isLoadingIndex {
                ProgressView("Caricamento linee GTT…")
                    .padding(32)
            } else if filteredLines.isEmpty {
                Text(onlyDeviatedLines ? "Nessuna linea deviata al momento." : "Nessuna linea trovata.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(28)
            } else {
                ForEach(filteredLines) { line in
                    lineRow(line)
                }
            }
        }
        .padding(.bottom, bottomInset + 20)
    }

    private var filteredLines: [TransitLine] {
        var base = store.lines
        if onlyDeviatedLines {
            base = base.filter { store.hasActiveDeviation(routeId: $0.routeId) }
        }
        let q = lineFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.shortName.lowercased().contains(q) ||
            ($0.longName?.lowercased().contains(q) ?? false)
        }
    }

    private func lineRow(_ line: TransitLine) -> some View {
        let hasDev = store.hasActiveDeviation(routeId: line.routeId)
        let isLiveOn = store.isLiveTracking(line: line)

        return HStack(spacing: 10) {
            Button {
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
                    .frame(minWidth: 52, alignment: .leading)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(line.longName ?? "\(line.modeLabel) \(line.shortName)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            Text(line.isMetro ? "Programmato" : line.modeLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if hasDev {
                                Text("· Deviata")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DeviaToTheme.statusAlertRed)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Inline "Mezzi live" toggle right inside the sheet (stays on the sheet — does NOT jump to map!)
            if !line.isMetro {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        _ = store.toggleLiveVehicles(for: line)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 10, weight: .bold))
                        Text(isLiveOn ? "ON" : "Live")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(isLiveOn ? DeviaToTheme.brandInk : .primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(isLiveOn ? DeviaToTheme.statusLiveGreen : Color.secondary.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contextMenu {
            Button {
                store.toggleSaveLine(line)
            } label: {
                Label(
                    store.isLineSaved(line.routeId) ? "Rimuovi dai preferiti" : "Salva nei preferiti",
                    systemImage: store.isLineSaved(line.routeId) ? "star.slash" : "star.fill"
                )
            }
        }
        .padding(.horizontal, 16)
    }
}
#endif
