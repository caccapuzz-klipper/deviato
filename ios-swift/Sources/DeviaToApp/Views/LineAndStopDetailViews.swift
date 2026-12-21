#if os(iOS)
import DeviaToCore
import SwiftUI

// MARK: - Line Detail Sheet (Animated direction pills, Live Radar, Vertical Stop Timeline)

struct LineDetailSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let line: TransitLine

    @State private var status: LineStatus?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var selectedDirection: Int = 0
    @State private var starBounceCount = 0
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

    var body: some View {
        NavigationStack {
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
                        Text(loadError)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Riprova") {
                            Task { await load() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let status {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            headerControls(status)

                            if status.hasActiveDeviation {
                                deviationsCard(status)
                            }

                            if !availableDirections.isEmpty {
                                directionSelector
                            }

                            if let shape = activeShape {
                                verticalStopsTimeline(shape: shape, skippedIds: status.allSkippedStopIds)
                            } else {
                                Text("Nessuna fermata disponibile per questa direzione.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .padding()
                            }
                        }
                        .padding(16)
                    }
                    .deviatoSoftScrollEdge()
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Linea \(line.shortName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.toggleSaveLine(line)
                        starBounceCount += 1
                    } label: {
                        Image(systemName: store.isLineSaved(line.routeId) ? "star.fill" : "star")
                            .foregroundStyle(store.isLineSaved(line.routeId) ? DeviaToTheme.brandAccent : .primary)
                            .symbolEffect(.bounce, value: starBounceCount)
                    }
                    .sensoryFeedback(.selection, trigger: starBounceCount)
                }
            }
            .task {
                await load()
            }
        }
    }

    private func load() async {
        isLoading = true
        loadError = nil
        do {
            let loaded = try await store.repository.loadLineStatus(line: line)
            status = loaded
            store.selectedLineStatus = loaded
            if let firstDir = loaded.shapes.first?.directionId {
                selectedDirection = firstDir
                store.selectedLineDirectionFilter = firstDir
            }
            if let pts = loaded.shapes.first?.points, !pts.isEmpty {
                store.focusMap(on: pts)
            }
        } catch {
            loadError = "Impossibile caricare i dettagli della linea."
        }
        isLoading = false
    }

    private func headerControls(_ status: LineStatus) -> some View {
        HStack(spacing: 12) {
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
                    Text("Orario statico GTFS (no GPS)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(store.showLiveVehicles ? "Mezzi live: \(store.liveVehicles.count)" : "Tocca per seguire i mezzi live")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            Spacer()
            if !line.isMetro {
                let isLiveOn = store.isLiveTracking(line: line)
                Button {
                    let turnedOn = store.toggleLiveVehicles(for: line)
                    if turnedOn {
                        // From line detail card: jump straight to the map and collapse the bottom sheet!
                        store.collapseSheetTrigger += 1
                        dismiss()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isLiveOn {
                            LivePulseDot(color: DeviaToTheme.brandInk, size: 5)
                        } else {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.caption.weight(.bold))
                        }
                        Text(isLiveOn ? "Live ON" : "Mezzi live")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(isLiveOn ? DeviaToTheme.brandInk : .primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(isLiveOn ? DeviaToTheme.statusLiveGreen : Color(.secondarySystemGroupedBackground), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func deviationsCard(_ status: LineStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Avvisi e deviazioni", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(DeviaToTheme.statusAlertRed)
            ForEach(status.reports.prefix(3)) { report in
                VStack(alignment: .leading, spacing: 3) {
                    if let headline = report.notice.headline, !headline.isEmpty {
                        Text(headline)
                            .font(.subheadline.weight(.semibold))
                    }
                    Text(report.notice.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeviaToTheme.statusAlertRed.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var directionSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(availableDirections) { shape in
                    let isSelected = shape.directionId == selectedDirection
                    Button {
                        withAnimation(.snappy(duration: 0.26)) {
                            selectedDirection = shape.directionId
                            store.selectedLineDirectionFilter = shape.directionId
                        }
                        store.focusMap(on: shape.points)
                    } label: {
                        Text(shape.headsign.isEmpty ? "Direzione \(shape.directionId + 1)" : "verso \(shape.headsign)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? DeviaToTheme.brandInk : .primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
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
                    }
                    .buttonStyle(.plain)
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
                        .frame(width: 18, height: 48)

                        Button {
                            store.activeModal = .stop(stop)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(stop.name)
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
                                        Text("· Sospesa")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DeviaToTheme.statusAlertRed)
                                    }
                                }
                            }
                            Spacer()
                        }
                        .buttonStyle(.plain)

                        Button {
                            store.toggleFavoriteStop(stop, lines: [line.shortName])
                        } label: {
                            Image(systemName: isFav ? "star.fill" : "star")
                                .foregroundStyle(isFav ? DeviaToTheme.brandAccent : .secondary)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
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

// MARK: - Stop Detail Sheet (Live Arrivals + Widget Home + 1-Tap Directions)

struct StopDetailSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let stop: TransitStop

    @State private var arrivals: StopArrivalsResponse?
    @State private var isLoading = true
    @State private var widgetFeedback = 0
    @State private var starFeedback = 0
    @State private var showWidgetToast = false

    private var isActiveInWidget: Bool {
        store.widgetStopId == stop.id || showWidgetToast
    }

    var body: some View {
        NavigationStack {
            List {
                if showWidgetToast {
                    Section {
                        if AppGroupStorage.isSharedContainerAvailable {
                            Label("Fermata salvata nel Widget Home!", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DeviaToTheme.statusLiveGreen)
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                Label("Salvata nell'app, ma Widget bloccato da firma gratuita", systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DeviaToTheme.brandAccent)
                                Text("Sideloadly con Apple ID gratuito rimuove gli App Group: iOS impedisce al widget di leggere la fermata scelta.")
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
                        Button {
                            store.toggleFavoriteStop(stop, lines: arrivals?.lines.map(\.linea) ?? [])
                            starFeedback += 1
                        } label: {
                            Image(systemName: store.isStopFavorite(stop.id) ? "star.fill" : "star")
                                .font(.title3)
                                .foregroundStyle(store.isStopFavorite(stop.id) ? DeviaToTheme.brandAccent : .secondary)
                                .symbolEffect(.bounce, value: starFeedback)
                        }
                        .buttonStyle(.plain)
                        .sensoryFeedback(.selection, trigger: starFeedback)
                    }

                    Button {
                        store.startDirections(to: stop)
                    } label: {
                        Label("Direzioni verso questa fermata", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DeviaToTheme.brandAccent)
                    }

                    Button {
                        store.setWidgetStop(stop, arrivals: arrivals)
                        widgetFeedback += 1
                        withAnimation(.snappy) { showWidgetToast = true }
                    } label: {
                        Label(
                            isActiveInWidget
                                ? "Nel Widget Home (Palina \(stop.displayCode))"
                                : "Mostra nel Widget Home",
                            systemImage: isActiveInWidget ? "checkmark.circle.fill" : "square.grid.2x2.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isActiveInWidget ? DeviaToTheme.statusLiveGreen : .primary)
                    }
                    .sensoryFeedback(.success, trigger: widgetFeedback)

                    NavigationLink {
                        PlaceSearchListView(
                            pickingOrigin: false,
                            savingFavoritePreset: "WIDGET",
                            onPicked: { selection in
                                if let chosen = selection.stop {
                                    store.setWidgetStop(chosen, arrivals: nil)
                                }
                                dismiss()
                            }
                        )
                    } label: {
                        Label("Cambia fermata del Widget", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DeviaToTheme.brandAccent)
                    }
                }

                Section("Prossimi passaggi") {
                    if isLoading {
                        HStack {
                            ProgressView()
                            Text("Lettura palina GTT…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else if let arrivals, !arrivals.lines.isEmpty {
                        ForEach(arrivals.lines) { lineArr in
                            let isMetro = RouteKeyNormalizer.normalize(lineArr.linea) == "M1"
                            HStack(spacing: 12) {
                                LineBadgeView(
                                    text: lineArr.linea,
                                    isMetro: isMetro,
                                    hasDeviation: lineArr.avviso,
                                    compact: true
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(lineArr.direzioneBreve ?? lineArr.direzione)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Text(lineArr.passaggi.prefix(3).map(\.orario).joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let next = lineArr.nextArrival {
                                    let isLive = isMetro ? false : next.isRealtime
                                    VStack(alignment: .trailing, spacing: 2) {
                                        HStack(spacing: 4) {
                                            if isLive {
                                                LivePulseDot(color: DeviaToTheme.statusLiveGreen, size: 5)
                                            }
                                            Text(next.etaLabel(from: Date()))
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
                        }
                    } else {
                        Text("Nessun passaggio imminente rilevato per questa palina.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .deviatoSoftScrollEdge()
            .navigationTitle("Fermata")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await loadArrivals() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .task {
                store.focusMap(on: [stop.coordinate])
                await loadArrivals()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
    }

    private func loadArrivals() async {
        isLoading = true
        arrivals = try? await store.liveClient.fetchStopArrivals(stopCode: stop.displayCode, stopId: stop.id)
        isLoading = false
    }
}
#endif
