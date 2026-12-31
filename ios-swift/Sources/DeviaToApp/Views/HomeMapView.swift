#if os(iOS)
import DeviaToCore
import MapKit
import SwiftUI
import UIKit

struct HomeMapView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Namespace private var mapScope

    @State private var cameraPosition: MapCameraPosition = .region(
        MKCoordinateRegion(
            center: GeoCoordinate.turinCenter.clCoordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.06, longitudeDelta: 0.06)
        )
    )
    @State private var refreshSpinCount = 0
    @State private var showStopGuidanceConfirm = false
    @State private var dismissedStaleBanner = false

    private var modalBinding: Binding<SelectedSheetRoute?> {
        Binding(
            get: { store.activeModal },
            set: { newVal in
                if store.activeModal != newVal {
                    store.activeModal = newVal
                }
            }
        )
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            mapLayer
                .ignoresSafeArea()

            // Top floating controls & Active Guidance
            VStack(spacing: 8) {
                if let guidance = store.guidance {
                    ActiveGuidanceOverlay(guidance: guidance)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                } else {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            topBarControls

                            if let activeLine = store.selectedLineStatus {
                                activeLineContextPill(activeLine)
                            }

                            if store.showLiveVehicles {
                                liveTrackingHudPill
                            }
                        }

                        Spacer(minLength: 0)

                        floatingMapControls
                            .layoutPriority(1)
                            .opacity(store.homeSheetDetent == .expanded ? 0 : 1)
                            .allowsHitTesting(store.homeSheetDetent != .expanded)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)

                    if let locMsg = store.locationStatusMessage {
                        statusAlertBanner(
                            icon: "location.slash.fill",
                            color: DeviaToTheme.statusTightAmber,
                            message: locMsg,
                            actionLabel: store.isLocationDenied ? "Impostazioni" : nil,
                            onAction: {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    openURL(url)
                                }
                            },
                            onDismiss: { store.locationStatusMessage = nil }
                        )
                        .padding(.horizontal, 14)
                    } else if store.lastRefreshFailed {
                        statusAlertBanner(
                            icon: "wifi.exclamationmark",
                            color: DeviaToTheme.statusAlertRed,
                            message: "Aggiornamento non riuscito: stai vedendo i dati salvati.",
                            actionLabel: "Riprova",
                            onAction: { Task { _ = await store.refreshIndex(force: true) } },
                            onDismiss: { store.lastRefreshFailed = false }
                        )
                        .padding(.horizontal, 14)
                    } else if !dismissedStaleBanner, let staleMsg = store.staleDataBannerText {
                        statusAlertBanner(
                            icon: "clock.badge.exclamationmark",
                            color: DeviaToTheme.statusTightAmber,
                            message: staleMsg,
                            actionLabel: "Aggiorna",
                            onAction: {
                                dismissedStaleBanner = false
                                Task { _ = await store.refreshIndex(force: true) }
                            },
                            onDismiss: { dismissedStaleBanner = true }
                        )
                        .padding(.horizontal, 14)
                    }
                }
                Spacer(minLength: 0)
            }
            .zIndex(2)

            // During active guidance: bottom trip summary bar + GPS recenter button.
            // Outside guidance: persistent 120Hz bottom sheet (smoothly hidden while a modal sheet is open
            // so modal `.presentationBackgroundInteraction(.enabled)` interacts directly with Apple Maps!).
            if let guidance = store.guidance {
                VStack(spacing: 10) {
                    HStack {
                        Spacer()
                        Button {
                            store.requestLocationRecenter()
                        } label: {
                            Image(systemName: store.hasLiveLocation ? "location.fill" : "location")
                                .font(.body.weight(.semibold))
                                .frame(width: 44, height: 44)
                                .deviatoGlassCircle(interactive: true)
                                .contentShape(Circle())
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
                let showHomeSheet = store.activeModal == nil && !store.isTransitioningModal
                HomeSheetRootView()
                    .opacity(showHomeSheet ? 1 : 0)
                    .allowsHitTesting(showHomeSheet)
                    .animation(reduceMotion ? .none : .easeOut(duration: 0.16), value: showHomeSheet)
                    .zIndex(3)
            }
        }
        .mapScope(mapScope)
        .onChange(of: store.cameraFocusRequest?.id) { _, _ in
            guard let coords = store.cameraFocusRequest?.coordinates, !coords.isEmpty else { return }
            withAnimation(reduceMotion ? .none : .easeInOut(duration: 0.28)) {
                cameraPosition = regionFitting(coords, forGuidance: store.guidance != nil)
            }
        }
        .onChange(of: store.collapseSheetTrigger) { _, _ in
            withAnimation(reduceMotion ? .none : .snappy(duration: 0.24)) {
                store.homeSheetDetent = .collapsed
            }
        }
        .confirmationDialog(
            "Terminare la guida live?",
            isPresented: $showStopGuidanceConfirm,
            titleVisibility: .visible
        ) {
            Button("Termina guida", role: .destructive) {
                withAnimation(reduceMotion ? .none : .smooth(duration: 0.22)) {
                    store.stopGuidance()
                }
            }
            Button("Continua viaggio", role: .cancel) {}
        } message: {
            Text("La guida passo passo e la Live Activity verranno chiuse.")
        }
        .sheet(item: modalBinding) { route in
            HomeModalRouterView(route: route)
                .environment(store)
        }
    }

    // MARK: - Top Bar & Floating Controls (Liquid Glass grouped)

    @ViewBuilder
    private var topBarControls: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 12) {
                topBarRow
            }
        } else {
            topBarRow
        }
        #else
        topBarRow
        #endif
    }

    private var topBarRow: some View {
        let hasTripOnlyOverlay = store.selectedTripOption != nil && store.selectedLineStatus == nil
        return HStack(spacing: 10) {
            Button {
                store.presentModal(.settings)
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .deviatoGlassCircle(interactive: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Apri menu e impostazioni")

            brandPill

            if hasTripOnlyOverlay {
                Button {
                    withAnimation(reduceMotion ? .none : .snappy(duration: 0.22)) {
                        store.clearMapSelection()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 44, height: 44)
                        .deviatoGlassCircle(interactive: true)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pulisci percorso dalla mappa")
            }
        }
    }

    /// Context chip identifying which line and direction are drawn on the map, with 1-tap reopen & clear.
    private func activeLineContextPill(_ status: LineStatus) -> some View {
        let shapes = availableDirectionShapes(status)
        let activeDirLabel: String = {
            if let dir = store.selectedLineDirectionFilter,
               let match = shapes.first(where: { $0.directionId == dir }) {
                return match.headsign.isEmpty ? "Dir. \(dir + 1)" : "verso \(match.headsign)"
            }
            return shapes.count > 1 ? "Entrambe le direzioni" : (shapes.first?.headsign ?? "Percorso")
        }()

        return HStack(spacing: 6) {
            Button {
                store.presentModal(.line(status.line))
            } label: {
                HStack(spacing: 8) {
                    LineBadgeView(
                        text: status.line.shortName,
                        colorHex: status.line.colorHex,
                        isMetro: status.line.isMetro,
                        isTram: status.line.isTram,
                        hasDeviation: status.hasActiveDeviation,
                        compact: true
                    )
                    VStack(alignment: .leading, spacing: 1) {
                        Text(activeDirLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(status.hasActiveDeviation ? "Deviata · Tocca per dettagli" : "Regolare · Tocca per dettagli")
                            .font(.caption2)
                            .foregroundStyle(status.hasActiveDeviation ? DeviaToTheme.statusAlertRed : .secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Linea \(status.line.shortName) sulla mappa, \(activeDirLabel)")
            .accessibilityHint("Tocca per riaprire i dettagli della linea")

            if shapes.count > 1 {
                Button {
                    withAnimation(reduceMotion ? .none : .snappy(duration: 0.2)) {
                        cycleDirectionFilter(shapes: shapes)
                    }
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(DeviaToTheme.interactiveTint)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cambia direzione mostrata sulla mappa")
            }

            Button {
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.22)) {
                    store.clearMapSelection()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Rimuovi linea dalla mappa")
        }
        .padding(.trailing, 2)
        .deviatoGlassCapsule(interactive: false)
    }

    private func availableDirectionShapes(_ status: LineStatus) -> [RouteShape] {
        var out: [RouteShape] = []
        if let d0 = status.mainShape(directionId: 0) { out.append(d0) }
        if let d1 = status.mainShape(directionId: 1) { out.append(d1) }
        return out.isEmpty ? Array(status.shapes.prefix(2)) : out
    }

    private func cycleDirectionFilter(shapes: [RouteShape]) {
        guard shapes.count >= 2 else { return }
        switch store.selectedLineDirectionFilter {
        case nil:
            store.selectedLineDirectionFilter = shapes[0].directionId
        case shapes[0].directionId:
            store.selectedLineDirectionFilter = shapes[1].directionId
        default:
            store.selectedLineDirectionFilter = nil
        }
    }

    private func statusAlertBanner(
        icon: String,
        color: Color,
        message: String,
        actionLabel: String?,
        onAction: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let actionLabel {
                Button(actionLabel, action: onAction)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(DeviaToTheme.interactiveTint)
                    .frame(minHeight: 44)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Chiudi avviso")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .deviatoGlassCard(cornerRadius: 16)
    }

    private var liveTrackingHudPill: some View {
        HStack(spacing: 8) {
            if store.liveVehiclesError != nil {
                Image(systemName: "wifi.exclamationmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(DeviaToTheme.statusAlertRed)
            } else if store.liveFeedOff {
                Image(systemName: "moon.zzz.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(DeviaToTheme.statusTightAmber)
            } else {
                LivePulseDot(color: DeviaToTheme.statusLiveGreen, size: 6)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(store.liveTrackedLineName.map { "Linea \($0) live" } ?? "Mezzi live")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Text(liveHudSubtitle)
                    .font(.caption2)
                    .foregroundStyle(liveHudSubtitleColor)
                    .contentTransition(.numericText())
            }

            if store.liveVehiclesError != nil {
                Button("Riprova") {
                    store.retryLiveVehiclePolling()
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(DeviaToTheme.interactiveTint)
                .frame(minHeight: 44)
            }

            Button {
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.2)) {
                    store.stopAllLiveVehicles()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Interrompi osservazione mezzi live")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .deviatoGlassCapsule(interactive: false)
    }

    private var liveHudSubtitle: String {
        if let err = store.liveVehiclesError {
            return err
        }
        if store.liveFeedOff {
            return "Feed GPS GTT spento (notturno)"
        }
        if store.liveVehicles.isEmpty {
            return "Ricerca mezzi in corso…"
        }
        return "\(store.liveVehicles.count) \(store.liveVehicles.count == 1 ? "mezzo rilevato" : "mezzi rilevati")"
    }

    private var liveHudSubtitleColor: Color {
        if store.liveVehiclesError != nil { return DeviaToTheme.statusAlertRed }
        if store.liveFeedOff { return DeviaToTheme.statusTightAmber }
        return .secondary
    }

    private func guidanceBottomSummaryBar(_ guidance: ActiveGuidanceState) -> some View {
        HStack(spacing: 10) {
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

            Spacer(minLength: 4)

            Button {
                store.presentModal(.tripPlanner)
            } label: {
                Text("Alternative")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Color.secondary.opacity(0.18), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mostra percorsi alternativi")

            // Hide duplicate red "Termina" on the final step where top card already shows green "Arrivato · Termina"
            if guidance.canGoNext {
                Button {
                    showStopGuidanceConfirm = true
                } label: {
                    Text("Termina")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(DeviaToTheme.statusAlertRed, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Termina guida live")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .deviatoGlassCapsule(interactive: false)
    }

    private var brandPill: some View {
        let devCount = store.totalDeviatedLinesCount
        let isStale = store.isDataStale
        let statusDotColor: Color = isStale
            ? DeviaToTheme.statusTightAmber
            : (devCount > 0 ? DeviaToTheme.statusAlertRed : DeviaToTheme.statusLiveGreen)
        let statusText: String = {
            if isStale {
                return store.dataUpdatedAt.map { "Agg. \(TimeFormatterUtil.hhmm($0))" } ?? "Dati non recenti"
            }
            if devCount > 0 {
                return "\(devCount) \(devCount == 1 ? "deviazione" : "deviazioni")"
            }
            return "Rete regolare"
        }()

        return Button {
            if devCount > 0 {
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.24)) {
                    store.openDeviatedLinesFilter()
                }
            } else {
                store.requestLocationRecenter()
            }
        } label: {
            HStack(spacing: 8) {
                DeviaToLogoView(size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("DeviaTo")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(statusText)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(isStale ? DeviaToTheme.statusTightAmber : (devCount > 0 ? DeviaToTheme.statusAlertRed : .secondary))
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .deviatoGlassCapsule(interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("DeviaTo, \(statusText)")
        .accessibilityHint(devCount > 0 ? "Tocca per vedere le linee deviate" : "Tocca per centrare la mappa sulla tua posizione")
    }

    @ViewBuilder
    private var floatingMapControls: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 12) {
                floatingControlsStack
            }
        } else {
            floatingControlsStack
        }
        #else
        floatingControlsStack
        #endif
    }

    private var floatingControlsStack: some View {
        VStack(spacing: 10) {
            // Native MapCompass scoped into our stack so it never collides with our controls!
            MapCompass(scope: mapScope)

            Button {
                store.requestLocationRecenter()
            } label: {
                Image(systemName: store.isLocationDenied ? "location.slash" : (store.hasLiveLocation ? "location.fill" : "location"))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(store.isLocationDenied ? DeviaToTheme.statusTightAmber : (store.hasLiveLocation ? DeviaToTheme.interactiveTint : .primary))
                    .frame(width: 44, height: 44)
                    .deviatoGlassCircle(interactive: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(store.isLocationDenied ? "Posizione disattivata" : "Centra sulla mia posizione")

            Button {
                refreshSpinCount += 1
                Task { _ = await store.refreshIndex(force: true) }
            } label: {
                Group {
                    if store.isLoadingIndex {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.body.weight(.semibold))
                            .deviatoRotateEffect(value: refreshSpinCount)
                    }
                }
                .frame(width: 44, height: 44)
                .deviatoGlassCircle(interactive: true)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Aggiorna dati GTT")

            Button {
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.22)) {
                    store.mapStyleChoice = store.mapStyleChoice == .standard ? .hybrid : .standard
                }
            } label: {
                Image(systemName: store.mapStyleChoice == .standard ? "map" : "globe.europe.africa.fill")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .deviatoGlassCircle(interactive: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cambia stile mappa")
            .accessibilityValue(store.mapStyleChoice == .standard ? "Standard" : "Satellite")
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

    private struct MapStopMarkerItem: Identifiable {
        let stop: TransitStop
        let isSkipped: Bool
        let directionId: Int
        var id: String { stop.id }
    }

    private func deduplicatedMapStops(for lineStatus: LineStatus, shapes: [RouteShape]) -> [MapStopMarkerItem] {
        var byId: [String: MapStopMarkerItem] = [:]
        var order: [String] = []
        for shape in shapes {
            let skipped = lineStatus.skippedStopIds(forShapeId: shape.shapeId)
            for stop in shape.stops {
                let isSkipped = skipped.contains(stop.id)
                if let existing = byId[stop.id] {
                    // Preserve red skipped marker if suspended in either visible direction
                    if isSkipped && !existing.isSkipped {
                        byId[stop.id] = MapStopMarkerItem(stop: stop, isSkipped: true, directionId: shape.directionId)
                    }
                } else {
                    order.append(stop.id)
                    byId[stop.id] = MapStopMarkerItem(stop: stop, isSkipped: isSkipped, directionId: shape.directionId)
                }
            }
        }
        return order.compactMap { byId[$0] }
    }

    private var mapLayer: some View {
        Map(position: $cameraPosition, scope: mapScope) {
            UserAnnotation()

            if let overlay = store.inspectedDepartureOverlay {
                if overlay.shape.points.count >= 2 {
                    MapPolyline(coordinates: overlay.shape.points.map(\.clCoordinate))
                        .stroke(
                            overlay.color,
                            style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
                        )
                }

                ForEach(overlay.shape.stops) { stop in
                    if stop.id != overlay.boardingStop.id {
                        let isSkipped = overlay.skippedStopIds.contains(stop.id)
                        Annotation(stop.cleanName, coordinate: stop.coordinate.clCoordinate) {
                            Circle()
                                .fill(isSkipped ? DeviaToTheme.statusAlertRed : Color(.systemBackground))
                                .frame(width: isSkipped ? 10 : 8, height: isSkipped ? 10 : 8)
                                .overlay(
                                    Circle().stroke(isSkipped ? .white : overlay.color, lineWidth: 2)
                                )
                        }
                        .annotationTitles(.hidden)
                    }
                }

                Annotation(overlay.boardingStop.cleanName, coordinate: overlay.boardingStop.coordinate.clCoordinate, anchor: .bottom) {
                    VStack(spacing: 0) {
                        Image(systemName: "mappin.circle.fill")
                            .font(.title)
                            .foregroundStyle(DeviaToTheme.statusAlertRed)
                            .background(Circle().fill(.white).padding(4))
                            .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                    }
                    .accessibilityLabel("Fermata di salita \(overlay.boardingStop.cleanName)")
                }
                .annotationTitles(.hidden)
            } else if let trip = store.guidance?.option ?? store.selectedTripOption {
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
                let shapes = filteredShapes(lineStatus)
                ForEach(shapes) { shape in
                    lineShapePolyline(shape)
                }
                ForEach(filteredReports(lineStatus, shapes: shapes)) { report in
                    deviationReportPolyline(report)
                }
                ForEach(deduplicatedStopsAlongDeviation(for: lineStatus, shapes: shapes)) { stop in
                    Annotation(stop.cleanName, coordinate: stop.coordinate.clCoordinate) {
                        Button {
                            store.presentModal(.stop(stop))
                        } label: {
                            Circle()
                                .fill(Color(.systemBackground))
                                .frame(width: 11, height: 11)
                                .overlay(
                                    Circle().stroke(DeviaToTheme.statusAlertRed, lineWidth: 2.5)
                                )
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Fermata lungo la deviazione: \(stop.cleanName)")
                    }
                    .annotationTitles(.hidden)
                }
                ForEach(deduplicatedMapStops(for: lineStatus, shapes: shapes)) { item in
                    Annotation(item.stop.cleanName, coordinate: item.stop.coordinate.clCoordinate) {
                        Button {
                            store.presentModal(.stop(item.stop))
                        } label: {
                            Circle()
                                .fill(item.isSkipped ? DeviaToTheme.statusAlertRed : Color(.systemBackground))
                                .frame(width: item.isSkipped ? 11 : 9, height: item.isSkipped ? 11 : 9)
                                .overlay(
                                    Circle().stroke(
                                        item.isSkipped ? .white : (item.directionId == 0 ? DeviaToTheme.routeOutboundBlue : DeviaToTheme.routeInboundGreen),
                                        lineWidth: 2
                                    )
                                )
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Fermata \(item.stop.cleanName)\(item.isSkipped ? ", sospesa" : "")")
                    }
                    .annotationTitles(.hidden)
                }
            }

            // Live buses/trams across all tracked lines
            ForEach(store.liveVehicles) { vehicle in
                let norm = RouteKeyNormalizer.normalize(vehicle.routeId)
                let color = store.tripRouteColorsByNormalizedKey[norm] ?? DeviaToTheme.brandAccent
                let textColor: Color = (color == DeviaToTheme.brandAccent) ? DeviaToTheme.brandInk : .white
                Annotation(norm, coordinate: vehicle.coordinate.clCoordinate) {
                    ZStack {
                        if let bearing = vehicle.bearing {
                            Image(systemName: "arrowtriangle.up.fill")
                                .font(.caption2.weight(.bold))
                                .scaleEffect(0.75)
                                .foregroundStyle(color)
                                .shadow(color: .white, radius: 1)
                                .offset(y: -18)
                                .rotationEffect(.degrees(bearing))
                        }
                        Circle()
                            .fill(color)
                            .frame(width: 28, height: 28)
                            .overlay(Circle().stroke(Color.white, lineWidth: 2.2))
                            .shadow(color: .black.opacity(0.28), radius: 4, y: 1)
                        Text(norm)
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(textColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .padding(.horizontal, 2)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Mezzo linea \(norm) in tempo reale")
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(activeMapStyle)
        .mapControls { }
    }

    @MapContentBuilder
    private func tripLegAnnotations(idx: Int, leg: TripLeg, totalLegs: Int) -> some MapContent {
        if idx == 0, let origin = leg.points.first {
            Annotation("Partenza", coordinate: origin.clCoordinate, anchor: .center) {
                Circle()
                    .fill(DeviaToTheme.routeOutboundBlue)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().stroke(.white, lineWidth: 2.5))
                    .shadow(radius: 3)
                    .accessibilityLabel("Punto di partenza")
            }
            .annotationTitles(.hidden)
        }
        if leg.type == .transit, let from = leg.fromStop {
            Annotation(from.cleanName, coordinate: from.coordinate.clCoordinate, anchor: .center) {
                Circle()
                    .fill(Color(.systemBackground))
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(Color.primary, lineWidth: 2.5))
                    .accessibilityHidden(true)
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
                .accessibilityLabel("Sali su linea \(leg.line?.shortName ?? "") a \(from.cleanName)")
            }
            .annotationTitles(.hidden)
        }
        if idx == totalLegs - 1, let dest = leg.points.last {
            Annotation("Destinazione", coordinate: dest.clCoordinate, anchor: .bottom) {
                Image(systemName: "mappin.circle.fill")
                    .font(.title2)
                    .foregroundStyle(DeviaToTheme.statusAlertRed, .white)
                    .shadow(radius: 3)
                    .accessibilityLabel("Destinazione: \(leg.toStop?.cleanName ?? leg.toName)")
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

    private func filteredReports(_ status: LineStatus, shapes: [RouteShape]) -> [LineDeviationReport] {
        guard store.selectedLineDirectionFilter != nil else { return status.reports }
        let shapeIds = Set(shapes.map(\.shapeId))
        let scoped = status.reports.filter { shapeIds.contains($0.shapeId) }
        return scoped.isEmpty ? status.reports : scoped
    }

    private func deduplicatedStopsAlongDeviation(for status: LineStatus, shapes: [RouteShape]) -> [TransitStop] {
        let regularIds = Set(shapes.flatMap(\.stops).map(\.id))
        var seen = Set<String>()
        var out: [TransitStop] = []
        for report in filteredReports(status, shapes: shapes) {
            for stop in report.stopsAlongDeviation where !regularIds.contains(stop.id) {
                if seen.insert(stop.id).inserted {
                    out.append(stop)
                }
            }
        }
        return out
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
        let centerLat = (minLat + maxLat) / 2.0 + (forGuidance ? latDelta * 0.14 : 0)
        let center = CLLocationCoordinate2D(latitude: centerLat, longitude: (minLon + maxLon) / 2.0)
        return .region(MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)))
    }
}

// MARK: - Shared Modal Router

private struct HomeModalRouterView: View {
    @Environment(AppStore.self) private var store
    let route: SelectedSheetRoute

    var body: some View {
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
        case .qrScanner:
            StopQRScannerSheet()
                .environment(store)
        case .settings:
            MenuAndSettingsSheet()
                .environment(store)
        }
    }
}

// MARK: - Isolated 120Hz Persistent Home Bottom Sheet (zero UIKit modal-swap conflicts!)

private struct HomeSheetRootView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var lineFilter = ""
    @State private var cachedFilteredLines: [TransitLine] = []
    @GestureState private var sheetDragY: CGFloat = 0
    @FocusState private var isLineFilterFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var collapsedBaseHeight: CGFloat = 94
    @Namespace private var tabNS

    private var isCollapsed: Bool {
        store.homeSheetDetent == .collapsed
    }

    var body: some View {
        GeometryReader { geo in
            let safeH = geo.size.height
            let bottomInset = geo.safeAreaInsets.bottom
            let collapsedH: CGFloat = min(136, max(94, collapsedBaseHeight)) + bottomInset
            let mediumH: CGFloat = max(310, safeH * 0.45) + bottomInset
            let expandedH: CGFloat = (isLineFilterFocused ? max(260, safeH - 12) : safeH * 0.89) + bottomInset

            let baseH: CGFloat = switch store.homeSheetDetent {
            case .collapsed: collapsedH
            case .medium: mediumH
            case .expanded: expandedH
            }
            let currentH = max(collapsedH, min(expandedH, baseH - sheetDragY))

            VStack(spacing: 0) {
                Spacer(minLength: 0)

                VStack(spacing: 0) {
                    // Draggable grabber + header area (120Hz fluid snap!)
                    VStack(spacing: 0) {
                        Button {
                            withAnimation(reduceMotion ? .none : .snappy(duration: 0.26)) {
                                store.homeSheetDetent = isCollapsed ? .medium : .collapsed
                            }
                        } label: {
                            Capsule()
                                .fill(Color.secondary.opacity(0.42))
                                .frame(width: 40, height: 5)
                                .padding(.top, 9)
                                .padding(.bottom, 8)
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isCollapsed ? "Espandi pannello principale" : "Riduci pannello principale")

                        sheetHeaderBar
                            .padding(.bottom, isCollapsed ? 8 : 10)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 10)
                            .updating($sheetDragY) { value, state, _ in
                                state = value.translation.height
                            }
                            .onEnded { value in
                                let predictedH = baseH - value.predictedEndTranslation.height
                                let target: HomeSheetDetent
                                let dCollapsed = abs(predictedH - collapsedH)
                                let dMedium = abs(predictedH - mediumH)
                                let dExpanded = abs(predictedH - expandedH)
                                if dCollapsed <= dMedium && dCollapsed <= dExpanded {
                                    target = .collapsed
                                } else if dExpanded <= dMedium {
                                    target = .expanded
                                } else {
                                    target = .medium
                                }
                                if target != .expanded {
                                    isLineFilterFocused = false
                                }
                                withAnimation(reduceMotion ? .none : .snappy(duration: 0.26)) {
                                    store.homeSheetDetent = target
                                }
                            }
                    )

                    if !isCollapsed {
                        if store.homeSelectedTab == .favorites {
                            favoritesList(bottomInset: bottomInset)
                        } else {
                            allLinesList(bottomInset: bottomInset)
                        }
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: currentH, alignment: .top)
                .padding(.bottom, 0)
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
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 26,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 26,
                        style: .continuous
                    )
                )
            }
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .onAppear {
            recomputeFilteredLines()
        }
        .onChange(of: store.homeLineModeFilter) { _, _ in
            recomputeFilteredLines()
        }
        .onChange(of: lineFilter) { _, _ in
            recomputeFilteredLines()
        }
        .onChange(of: store.lines.count) { _, _ in
            recomputeFilteredLines()
        }
        .onChange(of: store.totalDeviatedLinesCount) { _, _ in
            if store.homeLineModeFilter == .deviated {
                recomputeFilteredLines()
            }
        }
        .onChange(of: isLineFilterFocused) { _, focused in
            if focused && store.homeSheetDetent != .expanded {
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.24)) {
                    store.homeSheetDetent = .expanded
                }
            }
        }
    }

    private func recomputeFilteredLines() {
        var base = store.lines
        switch store.homeLineModeFilter {
        case .all:
            break
        case .deviated:
            base = base.filter { store.hasActiveDeviation(routeId: $0.routeId) }
        case .rail:
            base = base.filter { $0.isMetro || $0.isTram }
        case .bus:
            base = base.filter { !$0.isMetro && !$0.isTram }
        }
        let q = lineFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            base = base.filter {
                $0.shortName.lowercased().contains(q) ||
                ($0.longName?.lowercased().contains(q) ?? false)
            }
        }
        cachedFilteredLines = base
    }

    // MARK: - Sheet Header (1 Clean Search Bar + Compact Secondary Directions Trigger)

    private var sheetHeaderBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    store.openDestinationSearch()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        Text("Dove vai? Fermata o indirizzo")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cerca fermata, luogo o destinazione")

                Button {
                    store.openQRScanner()
                } label: {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Scansiona QR code della palina GTT")

                Button {
                    store.presentModal(.tripPlanner)
                } label: {
                    Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(DeviaToTheme.interactiveTint)
                        .frame(width: 44, height: 44)
                        .background(DeviaToTheme.interactiveTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Calcola percorso con i mezzi GTT")
            }
            .padding(.horizontal, 16)

            if !isCollapsed {
                HStack(spacing: 6) {
                    ForEach(HomeTab.allCases, id: \.self) { tab in
                        let isSelected = store.homeSelectedTab == tab
                        Button {
                            withAnimation(reduceMotion ? .none : .snappy(duration: 0.22)) {
                                store.homeSelectedTab = tab
                                if tab == .allLines && store.homeSheetDetent == .medium {
                                    store.homeSheetDetent = .expanded
                                }
                            }
                        } label: {
                            Text(tab.rawValue)
                                .font(.subheadline.weight(isSelected ? .bold : .medium))
                                .foregroundStyle(isSelected ? DeviaToTheme.brandInk : .secondary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(DeviaToTheme.brandAccent)
                                            .matchedGeometryEffect(id: "homeTabPill", in: tabNS)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(4)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Native InsetGrouped Favorites List (Built-In Swipe Actions & Scroll Handoff)

    private func favoritesList(bottomInset: CGFloat) -> some View {
        List {
            if !store.upcomingStrikes.isEmpty {
                Section {
                    StrikeBannerRow(strikes: store.upcomingStrikes)
                }
            }

            if store.favoritePlaces.isEmpty && store.favoriteStops.isEmpty && store.savedLines.isEmpty && store.savedJourneys.isEmpty {
                Section {
                    emptyFavoritesCard
                        .listRowInsets(EdgeInsets(top: 18, leading: 16, bottom: 18, trailing: 16))
                }
            }

            if !store.savedJourneys.isEmpty {
                Section("Percorsi salvati") {
                    ForEach(store.savedJourneys) { journey in
                        savedJourneyRow(journey)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    store.removeSavedJourney(journey.id)
                                } label: {
                                    Label("Elimina", systemImage: "trash")
                                }
                            }
                    }
                }
            }

            if !store.favoriteStops.isEmpty {
                Section("Fermate preferite") {
                    ForEach(store.favoriteStops) { fav in
                        favoriteStopRow(fav)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    let stop = TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate)
                                    store.toggleFavoriteStop(stop)
                                } label: {
                                    Label("Rimuovi", systemImage: "star.slash")
                                }
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                Button {
                                    let stop = TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate)
                                    store.setWidgetStop(stop, arrivals: nil)
                                } label: {
                                    Label("Widget", systemImage: "square.grid.2x2.fill")
                                }
                                .tint(DeviaToTheme.interactiveTint)
                            }
                    }
                }
            }

            if store.hasLiveLocation && !store.nearbyStops.isEmpty {
                Section("Fermate vicine a te") {
                    ForEach(store.nearbyStops) { entry in
                        nearbyStopRow(entry)
                    }
                }
            }

            if !store.favoritePlaces.isEmpty {
                Section {
                    ForEach(store.favoritePlaces) { place in
                        favoritePlaceRow(place)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    store.removeFavoritePlace(place.id)
                                } label: {
                                    Label("Elimina", systemImage: "trash")
                                }
                            }
                    }
                } header: {
                    HStack {
                        Text("Indirizzi preferiti")
                        Spacer()
                        Button("+ Aggiungi") {
                            store.openSearchToAddFavorite(presetLabel: "Preferito")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DeviaToTheme.interactiveTint)
                        .textCase(nil)
                    }
                }
            }

            if !store.savedLines.isEmpty {
                Section {
                    ForEach(store.savedLines) { line in
                        lineRowContent(line)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    store.toggleSaveLine(line)
                                } label: {
                                    Label("Rimuovi", systemImage: "star.slash")
                                }
                            }
                    }
                } header: {
                    HStack {
                        Text("Linee preferite")
                        Spacer()
                        Button("+ Aggiungi") {
                            withAnimation(reduceMotion ? .none : .snappy(duration: 0.22)) {
                                store.homeSelectedTab = .allLines
                                if store.homeSheetDetent == .medium {
                                    store.homeSheetDetent = .expanded
                                }
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DeviaToTheme.interactiveTint)
                        .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 6, for: .scrollContent)
        .contentMargins(.bottom, max(16, bottomInset + 8), for: .scrollContent)
        .scrollContentBackground(.hidden)
        .refreshable {
            _ = await store.refreshIndex(force: true)
        }
        .deviatoSoftScrollEdge()
    }

    private func savedJourneyRow(_ journey: SavedJourney) -> some View {
        Button {
            store.startSavedJourney(journey)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DeviaToTheme.interactiveTint)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(journey.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("Tocca per calcolare le prossime corse")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button(role: .destructive) {
                store.removeSavedJourney(journey.id)
            } label: {
                Label("Rimuovi percorso salvato", systemImage: "trash")
            }
        }
    }

    private var emptyFavoritesCard: some View {
        VStack(spacing: 12) {
            DeviaToLogoView(size: 52)
            Text("Salva Casa, fermate e linee")
                .font(.headline)
            Text("Salva la tua fermata GTT o il tuo indirizzo di Casa per sapere in un colpo d'occhio se è servita o deviata.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button {
                    store.openSearchToAddFavorite(presetLabel: "Casa")
                } label: {
                    Label("Aggiungi Casa", systemImage: "house.fill")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .buttonStyle(DeviaToPrimaryButtonStyle(fullWidth: true))

                Button {
                    store.openDestinationSearch()
                } label: {
                    Text("Cerca fermata")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .buttonStyle(DeviaToSecondaryButtonStyle(fullWidth: true))
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
    }

    private func favoritePlaceRow(_ place: SavedPlace) -> some View {
        Button {
            store.startDirections(to: place)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: place.icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DeviaToTheme.interactiveTint)
                    .frame(width: 28)
                    .accessibilityHidden(true)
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
                Spacer(minLength: 4)
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    .font(.subheadline)
                    .foregroundStyle(DeviaToTheme.interactiveTint)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button(role: .destructive) {
                store.removeFavoritePlace(place.id)
            } label: {
                Label("Rimuovi indirizzo", systemImage: "trash")
            }
        }
    }

    private func favoriteStopRow(_ fav: SavedFavoriteStop) -> some View {
        let stop = TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate)
        let status = store.stopServiceStatus(stopId: fav.id, knownLines: fav.lines)
        return Button {
            store.presentModal(.stop(stop))
        } label: {
            HStack(spacing: 12) {
                Image(systemName: store.widgetStopId == fav.id ? "rectangle.inset.filled" : "mappin.circle.fill")
                    .font(.title3)
                    .foregroundStyle(stopIconColor(for: status, isWidget: store.widgetStopId == fav.id))
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(stop.cleanName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let code = fav.code {
                            Text("Palina \(code)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        stopStatusBadge(status)
                        if store.widgetStopId == fav.id {
                            StatusPillView(label: "Widget", color: DeviaToTheme.interactiveTint, icon: "square.grid.2x2.fill")
                        }
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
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
    }

    private func nearbyStopRow(_ entry: NearbyStopEntry) -> some View {
        let status = store.stopServiceStatus(stopId: entry.stop.id, knownLines: entry.routeIds)
        let previewLines = entry.routeIds.prefix(4).map { store.displayShortName(forRouteId: $0) }
        return Button {
            store.presentModal(.stop(entry.stop))
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "bus.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(stopIconColor(for: status, isWidget: false))
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.stop.cleanName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("· \(Int(entry.distanceMeters.rounded())) m")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    HStack(spacing: 6) {
                        if !previewLines.isEmpty {
                            Text(previewLines.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if status.isAlert {
                            stopStatusBadge(status)
                        }
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func stopIconColor(for status: StopServiceStatus, isWidget: Bool) -> Color {
        switch status {
        case .suspended: return DeviaToTheme.statusAlertRed
        case .lineDeviated: return DeviaToTheme.statusTightAmber
        case .regular: return isWidget ? DeviaToTheme.interactiveTint : .secondary
        }
    }

    @ViewBuilder
    private func stopStatusBadge(_ status: StopServiceStatus) -> some View {
        switch status {
        case .regular:
            StatusPillView(label: "Servita", color: DeviaToTheme.statusLiveGreen)
        case .suspended(let lines):
            let suffix = lines.prefix(2).joined(separator: ", ")
            StatusPillView(label: "Sospesa (\(suffix))", color: DeviaToTheme.statusAlertRed, icon: "exclamationmark.octagon.fill")
        case .lineDeviated(let lines):
            let suffix = lines.prefix(2).joined(separator: ", ")
            StatusPillView(label: "Deviata (\(suffix))", color: DeviaToTheme.statusTightAmber, icon: "exclamationmark.triangle.fill")
        }
    }

    // MARK: - Native InsetGrouped All Lines List (Single Unified Surface, Zero Card Clutter)

    private func allLinesList(bottomInset: CGFloat) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Filtra linea (es. M1, 4, 15, 72…)", text: $lineFilter)
                    .focused($isLineFilterFocused)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                if !lineFilter.isEmpty {
                    Button {
                        lineFilter = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancella filtro linea")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, lineFilter.isEmpty ? 12 : 2)
            .frame(minHeight: 44)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)

            // Quick Mode & Deviation Filter Chips (44 pt touch target height)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(HomeLineModeFilter.allCases) { filter in
                        let isSelected = store.homeLineModeFilter == filter
                        let isDeviatedChip = filter == .deviated
                        let devCount = store.totalDeviatedLinesCount
                        let label: String = isDeviatedChip && devCount > 0 ? "\(filter.rawValue) (\(devCount))" : filter.rawValue
                        Button {
                            withAnimation(reduceMotion ? .none : .snappy(duration: 0.2)) {
                                store.homeLineModeFilter = filter
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if isDeviatedChip {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.caption2.weight(.bold))
                                }
                                Text(label)
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(
                                isSelected
                                    ? (isDeviatedChip ? .white : DeviaToTheme.brandInk)
                                    : (isDeviatedChip ? DeviaToTheme.statusAlertRed : .primary)
                            )
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                isSelected
                                    ? (isDeviatedChip ? DeviaToTheme.statusAlertRed : DeviaToTheme.brandAccent)
                                    : (isDeviatedChip ? DeviaToTheme.statusAlertRed.opacity(0.14) : Color(.secondarySystemGroupedBackground)),
                                in: Capsule()
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }

            List {
                if let error = store.indexError {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.title2)
                                .foregroundStyle(DeviaToTheme.statusAlertRed)
                                .accessibilityHidden(true)
                            Text(error)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("Riprova") {
                                Task { _ = await store.refreshIndex(force: true) }
                            }
                            .buttonStyle(DeviaToPrimaryButtonStyle())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    }
                } else if cachedFilteredLines.isEmpty && store.isLoadingIndex {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Caricamento linee GTT…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    }
                } else if cachedFilteredLines.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Text(store.homeLineModeFilter == .deviated ? "Nessuna linea deviata al momento." : "Nessuna linea trovata.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if store.homeLineModeFilter != .all || !lineFilter.isEmpty {
                                Button("Mostra tutte le linee") {
                                    lineFilter = ""
                                    store.homeLineModeFilter = .all
                                }
                                .buttonStyle(DeviaToSecondaryButtonStyle())
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    }
                } else {
                    Section {
                        ForEach(cachedFilteredLines) { line in
                            let saved = store.isLineSaved(line.routeId)
                            lineRowContent(line)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button {
                                        store.toggleSaveLine(line)
                                    } label: {
                                        Label(saved ? "Rimuovi" : "Preferiti", systemImage: saved ? "star.slash" : "star.fill")
                                    }
                                    .tint(saved ? .red : DeviaToTheme.interactiveTint)
                                }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 6, for: .scrollContent)
            .contentMargins(.bottom, max(16, bottomInset + 8), for: .scrollContent)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                _ = await store.refreshIndex(force: true)
            }
            .deviatoSoftScrollEdge()
        }
    }

    private func lineRowContent(_ line: TransitLine) -> some View {
        let hasDev = store.hasActiveDeviation(routeId: line.routeId)
        let isLiveOn = store.isLiveTracking(line: line)

        return HStack(spacing: 10) {
            Button {
                store.presentModal(.line(line))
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
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Inline "Mezzi live" toggle: collapses sheet on activation so buses appear immediately on the map!
            if !line.isMetro {
                Button {
                    withAnimation(reduceMotion ? .none : .snappy(duration: 0.2)) {
                        let turnedOn = store.toggleLiveVehicles(for: line)
                        if turnedOn {
                            store.homeSheetDetent = .collapsed
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.caption2.weight(.bold))
                        Text(isLiveOn ? "Attivo" : "Live")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(isLiveOn ? DeviaToTheme.brandInk : .primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(isLiveOn ? DeviaToTheme.statusLiveFill : Color.secondary.opacity(0.14), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Mezzi live linea \(line.shortName)")
                .accessibilityValue(isLiveOn ? "Attivo" : "Disattivo")
            }
        }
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
    }
}

// MARK: - MIT Strikes Banner (`scioperi.json`)

private struct StrikeBannerRow: View {
    let strikes: [StrikeNotice]
    @State private var isExpanded = false

    private var hasOngoing: Bool {
        strikes.contains { $0.isOngoing() }
    }

    private var accent: Color {
        hasOngoing ? DeviaToTheme.statusAlertRed : DeviaToTheme.statusTightAmber
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "megaphone.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hasOngoing ? "Sciopero in corso oggi" : "Sciopero previsto nei prossimi giorni")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if let first = strikes.first {
                            Text("\(first.dateRangeLabel) · \(first.unions.isEmpty ? first.sector : first.unions)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                ForEach(strikes) { strike in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(strike.dateRangeLabel)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(accent)
                            if !strike.modality.isEmpty {
                                Text("· \(strike.modality)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !strike.unions.isEmpty {
                            Text(strike.unions)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        if !strike.category.isEmpty {
                            Text(strike.category)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let notes = strike.notes, !notes.isEmpty {
                            Text(notes)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                Text("Fonte: Ministero delle Infrastrutture e dei Trasporti")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }
}
#endif
