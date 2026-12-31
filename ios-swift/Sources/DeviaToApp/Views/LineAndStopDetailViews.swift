#if os(iOS)
import DeviaToCore
import SwiftUI

enum DetailNavDestination: Hashable {
    case line(TransitLine)
    case stop(TransitStop)
    case pickWidgetStop
}

// MARK: - Line Detail Sheet & Pushable Content (value-based NavigationStack, zero opaque recursion)

struct LineDetailSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let line: TransitLine
    @State private var navPath: [DetailNavDestination] = []
    @State private var sheetDetent: PresentationDetent = .medium

    var body: some View {
        NavigationStack(path: $navPath) {
            LineDetailContentView(line: line, onDismissSheet: { dismiss() })
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Chiudi") { dismiss() }
                    }
                }
                .navigationDestination(for: DetailNavDestination.self) { dest in
                    switch dest {
                    case .line(let nextLine):
                        LineDetailContentView(line: nextLine, onDismissSheet: { dismiss() })
                    case .stop(let nextStop):
                        StopDetailContentView(stop: nextStop, onDismissSheet: { dismiss() })
                    case .pickWidgetStop:
                        PlaceSearchListView(
                            pickingOrigin: false,
                            savingFavoritePreset: "WIDGET",
                            showQRButton: false,
                            onPicked: { selection in
                                if let chosen = selection.stop {
                                    store.setWidgetStop(chosen, arrivals: nil)
                                }
                                dismiss()
                            }
                        )
                    }
                }
        }
        .presentationDetents([.medium, .large], selection: $sheetDetent)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
        .onChange(of: navPath) { _, newPath in
            if newPath.contains(.pickWidgetStop) && sheetDetent != .large {
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.24)) {
                    sheetDetent = .large
                }
            }
        }
    }
}

struct LineDetailContentView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let line: TransitLine
    let onDismissSheet: () -> Void

    @State private var status: LineStatus?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var selectedDirection: Int = 0
    @State private var starBounceCount = 0
    @State private var expandedReportIds: Set<String> = []
    @State private var showStatusLegend = false
    @Namespace private var dirNS

    private var availableDirections: [RouteShape] {
        guard let status else { return [] }
        var out: [RouteShape] = []
        if let d0 = status.mainShape(directionId: 0) { out.append(d0) }
        if let d1 = status.mainShape(directionId: 1) { out.append(d1) }
        return out.isEmpty ? Array(status.shapes.prefix(2)) : out
    }

    private var activeShape: RouteShape? {
        availableDirections.first(where: { $0.directionId == selectedDirection }) ?? availableDirections.first
    }

    private func reportsForActiveDirection(_ status: LineStatus) -> [LineDeviationReport] {
        guard let shapeId = activeShape?.shapeId else { return status.activeReports() }
        return status.reports(forShapeId: shapeId)
    }

    private func skippedIdsForActiveDirection(_ status: LineStatus) -> Set<String> {
        guard let shapeId = activeShape?.shapeId else { return status.allSkippedStopIds }
        return status.skippedStopIds(forShapeId: shapeId)
    }

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Caricamento percorsi e fermate…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(loadError)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Riprova") {
                        Task { await load(forceRefresh: true) }
                    }
                    .buttonStyle(DeviaToPrimaryButtonStyle())
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let status {
                let activeReports = reportsForActiveDirection(status)
                let now = Date()
                let ongoingReports = activeReports.filter { ($0.notice.validFrom ?? .distantPast) <= now }
                let upcomingReports = activeReports.filter { ($0.notice.validFrom ?? .distantPast) > now }
                let activeSkipped = skippedIdsForActiveDirection(status)
                let segments = status.closureSegments(forShapeId: activeShape?.shapeId)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerControls(status)

                        if !availableDirections.isEmpty {
                            directionSelector
                        }

                        if !ongoingReports.isEmpty {
                            deviationsCard(
                                title: "Avvisi e deviazioni",
                                icon: "exclamationmark.triangle.fill",
                                accent: DeviaToTheme.statusAlertRed,
                                reports: ongoingReports,
                                skippedCount: activeSkipped.count,
                                segments: segments,
                                isScheduledSection: false
                            )
                        }

                        if !upcomingReports.isEmpty {
                            deviationsCard(
                                title: "Deviazioni in programma",
                                icon: "calendar.badge.clock",
                                accent: DeviaToTheme.statusTightAmber,
                                reports: upcomingReports,
                                skippedCount: 0,
                                segments: [],
                                isScheduledSection: true
                            )
                        }

                        if let shape = activeShape {
                            verticalStopsTimeline(shape: shape, skippedIds: activeSkipped)
                        } else {
                            Text("Nessuna fermata disponibile per questa direzione.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding()
                        }
                    }
                    .padding(16)
                }
                .refreshable {
                    await load(forceRefresh: true)
                }
                .deviatoSoftScrollEdge()
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Linea \(line.shortName)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                let saved = store.isLineSaved(line.routeId)
                Button {
                    store.toggleSaveLine(line)
                    starBounceCount += 1
                } label: {
                    Image(systemName: saved ? "star.fill" : "star")
                        .foregroundStyle(saved ? DeviaToTheme.brandAccent : DeviaToTheme.interactiveTint)
                        .symbolEffect(.bounce, value: starBounceCount)
                }
                .sensoryFeedback(.selection, trigger: starBounceCount)
                .accessibilityLabel(saved ? "Rimuovi linea dai preferiti" : "Salva linea nei preferiti")
            }
        }
        .task(id: line.routeId) {
            await load(forceRefresh: false)
        }
    }

    private func load(forceRefresh: Bool) async {
        if !forceRefresh {
            isLoading = true
        }
        loadError = nil
        do {
            let loaded = try await store.repository.loadLineStatus(line: line, forceRefresh: forceRefresh)
            status = loaded
            if store.guidance == nil {
                store.selectedTripOption = nil
                store.fullRouteBackgroundLines = []
                store.activeTripSegmentLines = []
                store.tripRouteColorsByNormalizedKey = [:]
            }
            store.selectedLineStatus = loaded
            if let firstDir = loaded.shapes.first?.directionId {
                selectedDirection = firstDir
                store.selectedLineDirectionFilter = firstDir
            }
            if let pts = loaded.shapes.first?.points, !pts.isEmpty {
                store.focusMap(on: pts)
            }
        } catch {
            loadError = "Impossibile caricare i dettagli della linea. Controlla la connessione."
        }
        isLoading = false
    }

    private func headerControls(_ status: LineStatus) -> some View {
        let isLiveOn = store.isLiveTracking(line: line)
        return HStack(spacing: 12) {
            LineBadgeView(
                text: line.shortName,
                colorHex: line.colorHex,
                isMetro: line.isMetro,
                isTram: line.isTram,
                hasDeviation: status.hasActiveDeviation
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(status.hasActiveDeviation ? "Deviazione attiva" : "Servizio regolare")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(status.hasActiveDeviation ? DeviaToTheme.statusAlertRed : DeviaToTheme.statusLiveGreen)
                if line.isMetro {
                    Text("Orario programmato (senza GPS live)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(isLiveOn ? "Mezzi live su mappa: \(store.liveVehicles.count)" : "Tocca per vedere i mezzi live sulla mappa")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            Spacer()
            if !line.isMetro {
                Button {
                    let turnedOn = store.toggleLiveVehicles(for: line)
                    if turnedOn {
                        store.homeSheetDetent = .collapsed
                        store.collapseSheetTrigger += 1
                        onDismissSheet()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isLiveOn {
                            LivePulseDot(color: DeviaToTheme.brandInk, size: 5)
                        } else {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.caption.weight(.bold))
                        }
                        Text(isLiveOn ? "Attivo" : "Mezzi live")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(isLiveOn ? DeviaToTheme.brandInk : .primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(isLiveOn ? DeviaToTheme.statusLiveFill : Color(.tertiarySystemGroupedBackground), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Mezzi live linea \(line.shortName)")
                .accessibilityValue(isLiveOn ? "Attivo" : "Disattivo")
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func confidenceDisplay(_ raw: String) -> (label: String, color: Color) {
        switch raw.lowercased() {
        case "verificato", "verified", "high":
            return ("Verificato", DeviaToTheme.statusLiveGreen)
        case "daconfermare", "to_confirm", "medium":
            return ("Da confermare", DeviaToTheme.statusTightAmber)
        default:
            return ("Avviso GTT", .secondary)
        }
    }

    private func deviationsCard(
        title: String,
        icon: String,
        accent: Color,
        reports: [LineDeviationReport],
        skippedCount: Int,
        segments: [ClosureSegment],
        isScheduledSection: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(accent)
                Spacer()
                if skippedCount > 0 {
                    StatusPillView(
                        label: "\(skippedCount) \(skippedCount == 1 ? "fermata sospesa" : "fermate sospese")",
                        color: DeviaToTheme.statusAlertRed
                    )
                } else if isScheduledSection {
                    StatusPillView(label: "In programma", color: DeviaToTheme.statusTightAmber, icon: "calendar")
                }
                Button {
                    withAnimation(reduceMotion ? .none : .snappy(duration: 0.2)) {
                        showStatusLegend.toggle()
                    }
                } label: {
                    Image(systemName: "info.circle")
                        .font(.subheadline)
                        .foregroundStyle(DeviaToTheme.interactiveTint)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Legenda stati affidabilità")
            }

            if showStatusLegend {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Verificato: percorso deviato calcolato e validato. Da confermare: percorso stimato, verifica il testo GTT. Avviso GTT: solo testo ufficiale.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // Scannable contiguous closure summary ("where do I board instead?")
            if !segments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(segments) { seg in
                        let first = seg.skippedStops.first?.cleanName ?? ""
                        let last = seg.skippedStops.last?.cleanName ?? ""
                        let rangeText = seg.skippedStops.count == 1
                            ? "Fermata sospesa: \(first)"
                            : "\(seg.skippedStops.count) fermate sospese di fila: da \(first) a \(last)"
                        let openOptions = [seg.previousOpenStop, seg.nextOpenStop].compactMap { $0?.cleanName }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(rangeText)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            if !openOptions.isEmpty {
                                Text("Fermate aperte ai capi: \(openOptions.joined(separator: " · "))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            ForEach(Array(reports.enumerated()), id: \.element.id) { idx, report in
                let isExpanded = expandedReportIds.contains(report.id)
                let conf = confidenceDisplay(report.confidence)
                let validity = TimeFormatterUtil.shortValidityWindow(
                    from: report.notice.validFrom,
                    until: report.notice.validUntil
                )

                VStack(alignment: .leading, spacing: 6) {
                    if idx > 0 {
                        Divider()
                    }
                    HStack(spacing: 6) {
                        StatusPillView(label: conf.label, color: conf.color)
                        if let validity {
                            Text(validity)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    if let headline = report.notice.headline, !headline.isEmpty {
                        Text(headline)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    Text(report.notice.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(isExpanded ? nil : 3)

                    if !report.stopsAlongDeviation.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Lungo la deviazione passa da", systemImage: "mappin.and.ellipse")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(accent)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(report.stopsAlongDeviation) { alongStop in
                                        NavigationLink(value: DetailNavDestination.stop(alongStop)) {
                                            HStack(spacing: 4) {
                                                Text(alongStop.cleanName)
                                                    .font(.caption.weight(.medium))
                                                    .foregroundStyle(.primary)
                                                if let code = alongStop.code {
                                                    Text("(\(code))")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .background(Color(.systemBackground), in: Capsule())
                                            .overlay(Capsule().stroke(accent.opacity(0.4), lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            Text("Fermate di altre linee lungo il tratto deviato: verifica con l'autista se effettua fermata.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 4)
                    }

                    Button {
                        withAnimation(reduceMotion ? .none : .snappy(duration: 0.22)) {
                            if isExpanded {
                                expandedReportIds.remove(report.id)
                            } else {
                                expandedReportIds.insert(report.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(isExpanded ? "Mostra meno" : "Leggi testo completo GTT")
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DeviaToTheme.interactiveTint)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var directionSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(availableDirections) { shape in
                    let isSelected = shape.directionId == selectedDirection
                    Button {
                        withAnimation(reduceMotion ? .none : .snappy(duration: 0.26)) {
                            selectedDirection = shape.directionId
                            store.selectedLineDirectionFilter = shape.directionId
                        }
                        store.focusMap(on: shape.points)
                    } label: {
                        Text(shape.headsign.isEmpty ? "Direzione \(shape.directionId + 1)" : "verso \(shape.headsign)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? DeviaToTheme.brandInk : .primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(DeviaToTheme.brandAccent)
                                        .matchedGeometryEffect(id: "dirPill", in: dirNS)
                                } else {
                                    Capsule()
                                        .fill(Color(.secondarySystemGroupedBackground))
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private func verticalStopsTimeline(shape: RouteShape, skippedIds: Set<String>) -> some View {
        let dotColor = shape.directionId == 0 ? DeviaToTheme.routeOutboundBlue : DeviaToTheme.routeInboundGreen
        return VStack(alignment: .leading, spacing: 0) {
            Text("Fermate (\(shape.stops.count))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 4)
                .padding(.bottom, 10)

            VStack(spacing: 0) {
                ForEach(Array(shape.stops.enumerated()), id: \.element.id) { idx, stop in
                    let isSkipped = skippedIds.contains(stop.id)
                    let isFav = store.isStopFavorite(stop.id)
                    HStack(spacing: 12) {
                        ZStack {
                            VStack(spacing: 0) {
                                Rectangle()
                                    .fill(idx == 0 ? Color.clear : dotColor.opacity(0.6))
                                    .frame(width: 3)
                                Rectangle()
                                    .fill(idx == shape.stops.count - 1 ? Color.clear : dotColor.opacity(0.6))
                                    .frame(width: 3)
                            }
                            Circle()
                                .fill(isSkipped ? DeviaToTheme.statusAlertRed : Color(.systemBackground))
                                .frame(width: 11, height: 11)
                                .overlay(Circle().stroke(isSkipped ? DeviaToTheme.statusAlertRed : dotColor, lineWidth: 2.5))
                        }
                        .frame(width: 18, height: 52)
                        .accessibilityHidden(true)

                        NavigationLink(value: DetailNavDestination.stop(stop)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(stop.cleanName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(isSkipped ? DeviaToTheme.statusAlertRed : .primary)
                                        .strikethrough(isSkipped)
                                    HStack(spacing: 6) {
                                        if let code = stop.code {
                                            Text("Palina \(code)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        if isSkipped {
                                            Text("· Non servita")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(DeviaToTheme.statusAlertRed)
                                        }
                                    }
                                }
                                Spacer()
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

                        Button {
                            store.toggleFavoriteStop(stop, lines: [line.shortName])
                        } label: {
                            Image(systemName: isFav ? "star.fill" : "star")
                                .foregroundStyle(isFav ? DeviaToTheme.brandAccent : .secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isFav ? "Rimuovi \(stop.cleanName) dai preferiti" : "Salva \(stop.cleanName) nei preferiti")
                    }
                    .padding(.horizontal, 12)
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
                    }
                    if idx < shape.stops.count - 1 {
                        Divider().padding(.leading, 42)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

// MARK: - Stop Detail Sheet & Pushable Content (Live Arrivals + Suspension Alternatives + Swipe-Back)

struct StopDetailSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let stop: TransitStop
    @State private var navPath: [DetailNavDestination] = []
    @State private var sheetDetent: PresentationDetent = .medium

    var body: some View {
        NavigationStack(path: $navPath) {
            StopDetailContentView(stop: stop, onDismissSheet: { dismiss() })
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Chiudi") { dismiss() }
                    }
                }
                .navigationDestination(for: DetailNavDestination.self) { dest in
                    switch dest {
                    case .line(let nextLine):
                        LineDetailContentView(line: nextLine, onDismissSheet: { dismiss() })
                    case .stop(let nextStop):
                        StopDetailContentView(stop: nextStop, onDismissSheet: { dismiss() })
                    case .pickWidgetStop:
                        PlaceSearchListView(
                            pickingOrigin: false,
                            savingFavoritePreset: "WIDGET",
                            showQRButton: false,
                            onPicked: { selection in
                                if let chosen = selection.stop {
                                    store.setWidgetStop(chosen, arrivals: nil)
                                }
                                dismiss()
                            }
                        )
                    }
                }
        }
        .presentationDetents([.medium, .large], selection: $sheetDetent)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
        .onChange(of: navPath) { _, newPath in
            if newPath.contains(.pickWidgetStop) && sheetDetent != .large {
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.24)) {
                    sheetDetent = .large
                }
            }
        }
    }
}

struct StopDetailContentView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let stop: TransitStop
    let onDismissSheet: () -> Void

    @State private var arrivals: StopArrivalsResponse?
    @State private var isLoading = true
    @State private var arrivalsError: String?
    @State private var widgetFeedback = 0
    @State private var starFeedback = 0
    @State private var showWidgetToast = false
    @State private var suspensionAlternatives: [AlternativeStopSuggestion] = []
    @State private var suspensionValidity: String?
    @State private var isLoadingAlternatives = false

    private var isActiveInWidget: Bool {
        store.widgetStopId == stop.id || showWidgetToast
    }

    private var serviceStatus: StopServiceStatus {
        store.stopServiceStatus(stopId: stop.id, knownLines: arrivals?.lines.map(\.linea) ?? [])
    }

    var body: some View {
        List {
            if case .suspended(let blockedLines) = serviceStatus {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.octagon.fill")
                                .font(.title3)
                                .foregroundStyle(DeviaToTheme.statusAlertRed)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Fermata non servita")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(DeviaToTheme.statusAlertRed)
                                if let suspensionValidity {
                                    Text(suspensionValidity)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                }
                                Text("Sospesa o saltata da deviazione. Tocca una linea per vedere il percorso deviato.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // Clickable affected line chips (always reachable even when arrivals list is empty!)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(blockedLines, id: \.self) { rawName in
                                    if let matched = store.findLine(matching: rawName) {
                                        NavigationLink(value: DetailNavDestination.line(matched)) {
                                            HStack(spacing: 5) {
                                                LineBadgeView(
                                                    text: matched.shortName,
                                                    colorHex: matched.colorHex,
                                                    isMetro: matched.isMetro,
                                                    isTram: matched.isTram,
                                                    hasDeviation: true,
                                                    compact: true
                                                )
                                                Text("Vedi mappa")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(DeviaToTheme.interactiveTint)
                                                Image(systemName: "chevron.right")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.tertiary)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                                            .frame(minHeight: 44)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    } else {
                                        StatusPillView(label: "Linea \(rawName)", color: DeviaToTheme.statusAlertRed)
                                    }
                                }
                            }
                        }

                        // Nearest open alternative stop on the same line
                        if isLoadingAlternatives && suspensionAlternatives.isEmpty {
                            Divider()
                            HStack(spacing: 8) {
                                ProgressView().scaleEffect(0.8)
                                Text("Ricerca fermata aperta più vicina…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        } else if !suspensionAlternatives.isEmpty {
                            Divider()
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Dove salire al suo posto")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                                ForEach(suspensionAlternatives) { alt in
                                    NavigationLink(value: DetailNavDestination.stop(alt.stop)) {
                                        HStack(spacing: 8) {
                                            Image(systemName: "figure.walk.circle.fill")
                                                .foregroundStyle(DeviaToTheme.statusLiveGreen)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text("Linea \(alt.lineShortName): \(alt.stop.cleanName)")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                Text("A circa \(Int(alt.distanceMeters.rounded())) m in linea d'aria\(alt.stop.code.map { " · Palina \($0)" } ?? "")")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else if case .lineDeviated(let devLines) = serviceStatus {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title3)
                            .foregroundStyle(DeviaToTheme.statusTightAmber)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Deviazione attiva sulla linea")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(DeviaToTheme.statusTightAmber)
                            Text("Questa palina risulta servita, ma sono presenti deviazioni su: \(devLines.joined(separator: ", ")).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if showWidgetToast {
                Section {
                    if AppGroupStorage.isSharedContainerAvailable {
                        Label("Fermata salvata nel Widget Home!", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DeviaToTheme.statusLiveGreen)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("Salvata nell'app, ma Widget non sincronizzabile", systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DeviaToTheme.statusTightAmber)
                            Text("Su questa installazione iOS non condivide i dati con il Widget Home. Trovi i dettagli nelle Impostazioni.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(stop.cleanName)
                            .font(.headline)
                        Text("Palina \(stop.displayCode)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    let isFav = store.isStopFavorite(stop.id)
                    Button {
                        store.toggleFavoriteStop(stop, lines: arrivals?.lines.map(\.linea) ?? [])
                        starFeedback += 1
                    } label: {
                        Image(systemName: isFav ? "star.fill" : "star")
                            .font(.title3)
                            .foregroundStyle(isFav ? DeviaToTheme.brandAccent : .secondary)
                            .symbolEffect(.bounce, value: starFeedback)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.selection, trigger: starFeedback)
                    .accessibilityLabel(isFav ? "Rimuovi fermata dai preferiti" : "Salva fermata nei preferiti")
                }

                Button {
                    store.startDirections(to: stop)
                } label: {
                    Label("Direzioni verso questa fermata", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DeviaToTheme.interactiveTint)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }

                if isActiveInWidget {
                    NavigationLink(value: DetailNavDestination.pickWidgetStop) {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(DeviaToTheme.statusLiveGreen)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Nel Widget Home")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DeviaToTheme.statusLiveGreen)
                                Text("Tocca per scegliere un'altra fermata")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(minHeight: 44)
                    }
                } else {
                    Button {
                        store.setWidgetStop(stop, arrivals: arrivals)
                        widgetFeedback += 1
                        withAnimation(reduceMotion ? .none : .snappy) { showWidgetToast = true }
                    } label: {
                        Label("Mostra nel Widget Home", systemImage: "square.grid.2x2.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .sensoryFeedback(.success, trigger: widgetFeedback)
                }
            }

            Section("Prossimi passaggi") {
                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Lettura palina GTT…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if let arrivalsError {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(arrivalsError, systemImage: "wifi.exclamationmark")
                            .font(.subheadline)
                            .foregroundStyle(DeviaToTheme.statusAlertRed)
                        Button("Riprova") {
                            Task { await loadArrivals() }
                        }
                        .buttonStyle(DeviaToPrimaryButtonStyle())
                    }
                    .padding(.vertical, 4)
                } else if let arrivals, !arrivals.lines.isEmpty {
                    ForEach(arrivals.lines) { lineArr in
                        let isMetro = RouteKeyNormalizer.normalize(lineArr.linea) == "M1"
                        let matchedLine = store.findLine(matching: lineArr.linea)
                        if let matchedLine {
                            NavigationLink(value: DetailNavDestination.line(matchedLine)) {
                                arrivalRowContent(lineArr: lineArr, matchedLine: matchedLine, isMetro: isMetro)
                            }
                        } else {
                            arrivalRowContent(lineArr: lineArr, matchedLine: nil, isMetro: isMetro)
                        }
                    }
                } else {
                    Text("Nessun passaggio imminente rilevato per questa palina.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .refreshable {
            await loadArrivals()
        }
        .deviatoSoftScrollEdge()
        .navigationTitle("Fermata")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await loadArrivals() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Aggiorna passaggi alla fermata")
            }
        }
        .task(id: stop.id) {
            store.focusMap(on: [stop.coordinate])
            async let arrivalsTask: Void = loadArrivals()
            async let suspensionTask: Void = loadSuspensionDetailsIfNeeded()
            _ = await (arrivalsTask, suspensionTask)
        }
    }

    private func arrivalRowContent(lineArr: LineArrivals, matchedLine: TransitLine?, isMetro: Bool) -> some View {
        HStack(spacing: 12) {
            LineBadgeView(
                text: lineArr.linea,
                colorHex: matchedLine?.colorHex,
                isMetro: isMetro,
                isTram: matchedLine?.isTram ?? false,
                hasDeviation: lineArr.avviso || (matchedLine.map { store.hasActiveDeviation(routeId: $0.routeId) } ?? false),
                compact: true
            )
            VStack(alignment: .leading, spacing: 4) {
                Text(lineArr.direzioneBreve ?? lineArr.direzione)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                StopUpcomingArrivalsChipsView(arrivals: Array(lineArr.passaggi.prefix(4)), isMetro: isMetro)
            }
            Spacer()
            if let next = lineArr.nextArrival {
                let isLive = isMetro ? false : next.isRealtime
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        if isLive {
                            LivePulseDot(color: DeviaToTheme.statusLiveGreen, size: 5)
                        }
                        Text(next.etaLabel(from: Date(), calendar: TimeFormatterUtil.turinCalendar))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(isLive ? DeviaToTheme.statusLiveGreen : .primary)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                    Text(isMetro ? "Programmato" : (isLive ? "Live" : "Previsto"))
                        .font(.caption2)
                        .foregroundStyle(isLive ? DeviaToTheme.statusLiveGreen : .secondary)
                }
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private func loadArrivals() async {
        isLoading = true
        arrivalsError = nil
        do {
            arrivals = try await store.liveClient.fetchStopArrivals(stopCode: stop.displayCode, stopId: stop.id)
        } catch {
            arrivalsError = "Impossibile leggere i passaggi GTT. Controlla la connessione."
        }
        isLoading = false
    }

    private func loadSuspensionDetailsIfNeeded() async {
        guard case .suspended(let blockedLines) = serviceStatus else {
            suspensionAlternatives = []
            suspensionValidity = nil
            isLoadingAlternatives = false
            return
        }
        isLoadingAlternatives = true
        var foundAlternatives: [AlternativeStopSuggestion] = []
        var foundValidity: String?
        var seenStopIds = Set<String>()

        for rawName in blockedLines.prefix(3) {
            guard let matched = store.findLine(matching: rawName),
                  let lineStatus = try? await store.repository.loadLineStatus(line: matched) else {
                continue
            }
            if foundValidity == nil {
                foundValidity = lineStatus.validityWindow(forStopId: stop.id)
            }
            if let alt = lineStatus.nearestOpenStop(from: stop),
               seenStopIds.insert(alt.stop.id).inserted {
                foundAlternatives.append(alt)
            }
        }
        suspensionAlternatives = foundAlternatives
        suspensionValidity = foundValidity
        isLoadingAlternatives = false
    }
}

private struct StopUpcomingArrivalsChipsView: View {
    let arrivals: [StopArrival]
    let isMetro: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(Array(arrivals.enumerated()), id: \.offset) { _, arrival in
                    let isLive = !isMetro && arrival.isRealtime
                    HStack(spacing: 3) {
                        Image(systemName: isLive ? "dot.radiowaves.right" : "clock")
                            .font(.system(size: 9, weight: .bold))
                        Text(arrival.orario)
                            .font(.caption2.weight(isLive ? .bold : .medium))
                            .monospacedDigit()
                    }
                    .foregroundStyle(isLive ? DeviaToTheme.statusLiveGreen : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        isLive ? DeviaToTheme.statusLiveGreen.opacity(0.12) : Color(.tertiarySystemGroupedBackground),
                        in: Capsule()
                    )
                }
            }
        }
    }
}
#endif
