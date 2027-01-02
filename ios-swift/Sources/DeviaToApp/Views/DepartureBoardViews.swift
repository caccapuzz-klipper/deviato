#if os(iOS)
import DeviaToCore
import SwiftUI

// MARK: - Level 2: Google Maps-Style "Partenze" Sheet

private enum DeparturesTab: String, CaseIterable {
    case live
    case scheduled
}

struct LegDeparturesListView: View {
    @Environment(AppStore.self) private var store
    let leg: TripLeg
    let transitIndex: Int
    let referenceDate: Date
    let onSelectRun: (LegDeparturesBoard, ScheduledDepartureRun) -> Void

    @State private var board: LegDeparturesBoard?
    @State private var isLoading = true
    @State private var alertsExpanded = false
    @State private var selectedTab: DeparturesTab = .live

    private var legColor: Color {
        DeviaToTheme.tripLegColor(
            transitIndex: transitIndex,
            line: leg.line,
            hasDeviation: leg.hasDeviation
        ).color
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerBlock

                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Caricamento partenze e orari…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity)
                } else if let board {
                    if !board.reports.isEmpty {
                        alertBanner(reports: board.reports, lineName: board.line.shortName)
                    }

                    Picker("Tipo di orario", selection: $selectedTab) {
                        Text("Live (\(board.liveRuns.count))").tag(DeparturesTab.live)
                        Text("Programmati (\(board.scheduledRuns.count))").tag(DeparturesTab.scheduled)
                    }
                    .pickerStyle(.segmented)

                    let displayedRuns = (selectedTab == .live) ? board.liveRuns : board.scheduledRuns
                    if displayedRuns.isEmpty {
                        VStack(spacing: 10) {
                            Text(selectedTab == .live
                                 ? (leg.isMetroStatic
                                    ? "La Metro M1 usa solo orari programmati da tabella."
                                    : "Nessun passaggio GPS live rilevato al momento per questa fermata.")
                                 : "Nessuna partenza programmata imminente trovata per questa fermata.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            if selectedTab == .live && !board.scheduledRuns.isEmpty {
                                Button("Mostra orari programmati") {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        selectedTab = .scheduled
                                    }
                                }
                                .font(.subheadline.weight(.semibold))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(displayedRuns.enumerated()), id: \.element.id) { idx, run in
                                DepartureRunRowButton(
                                    run: run,
                                    line: board.line,
                                    legColor: legColor,
                                    isMetroStatic: leg.isMetroStatic
                                ) {
                                    onSelectRun(board, run)
                                }
                                if idx < displayedRuns.count - 1 {
                                    Divider().padding(.leading, 56)
                                }
                            }
                        }
                        .background(
                            Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                    }
                } else {
                    Text("Impossibile caricare le partenze per questa tratta.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 20)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Partenze")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await reloadBoard() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Aggiorna partenze")
            }
        }
        .task(id: leg.id) {
            await reloadBoard()
        }
    }

    private var headerBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Partenze")
                .font(.title2.weight(.bold))
            Text("Da \(leg.fromStop?.cleanName ?? leg.fromName)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func alertBanner(reports: [LineDeviationReport], lineName: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    alertsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DeviaToTheme.statusTightAmber)
                    Text(reports.first?.notice.headline ?? "Avviso linea \(lineName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Text("\(reports.count) \(reports.count == 1 ? "avviso" : "avvisi")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Image(systemName: alertsExpanded ? "chevron.up" : "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            if alertsExpanded {
                ForEach(reports) { report in
                    Text(report.notice.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .background(
            DeviaToTheme.statusTightAmber.opacity(0.14),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private func reloadBoard() async {
        isLoading = true
        let loaded = await DepartureScheduleService().loadBoard(
            for: leg,
            at: referenceDate,
            repository: store.repository,
            liveClient: store.liveClient,
            calendar: TimeFormatterUtil.turinCalendar
        )
        board = loaded
        if let loaded {
            selectedTab = (!leg.isMetroStatic && !loaded.liveRuns.isEmpty) ? .live : .scheduled
        }
        isLoading = false

        if let loaded, let shape = loaded.shape {
            store.setInspectedDepartureOverlay(
                InspectedDepartureMapOverlay(
                    line: loaded.line,
                    shape: shape,
                    boardingStop: loaded.boardingStop,
                    color: legColor,
                    skippedStopIds: loaded.skippedStopIds
                )
            )
        }
    }
}

private struct DepartureRunRowButton: View {
    let run: ScheduledDepartureRun
    let line: TransitLine
    let legColor: Color
    let isMetroStatic: Bool
    let action: () -> Void

    private var isLive: Bool {
        run.isRealtime && !isMetroStatic
    }

    private var minutesAway: Int {
        Int(floor(run.departureDate.timeIntervalSinceNow / 60.0))
    }

    private var subtitleText: String {
        if isLive {
            return (minutesAway > 0 && minutesAway < 60) ? "In orario · \(run.timeLabel)" : "In orario"
        }
        return (minutesAway > 0 && minutesAway < 60) ? "Programmato · \(run.timeLabel)" : "Programmato"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Image(systemName: line.isMetro ? "tram.fill.tunnel" : (line.isTram ? "lightrail.fill" : "bus.fill"))
                        .font(.caption2.weight(.bold))
                    Text(line.shortName)
                        .font(.footnote.weight(.heavy))
                        .monospacedDigit()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(legColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(run.headsign)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if isLive {
                            Image(systemName: "dot.radiowaves.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(DeviaToTheme.statusLiveGreen)
                        }
                        Text(subtitleText)
                            .font(.caption.weight(isLive ? .semibold : .regular))
                            .foregroundStyle(isLive ? DeviaToTheme.statusLiveGreen : .secondary)
                    }
                }

                Spacer(minLength: 8)

                if minutesAway <= 0 {
                    Text("Adesso")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(isLive ? DeviaToTheme.statusLiveGreen : .primary)
                } else if minutesAway < 60 {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(minutesAway)")
                            .font(.headline.weight(.bold))
                            .monospacedDigit()
                        Text("min")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(isLive ? DeviaToTheme.statusLiveGreen : .primary)
                } else {
                    Text(run.timeLabel)
                        .font(.headline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(isLive ? DeviaToTheme.statusLiveGreen : .primary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Level 3: Single Trip Schedule with Horizontal Time Tabs & Synchronized Map

struct DepartureTripScheduleView: View {
    @Environment(AppStore.self) private var store
    let board: LegDeparturesBoard
    let legColor: Color
    let isMetroStatic: Bool

    @State private var selectedRunId: String
    @State private var showPreviousStops = false

    init(
        board: LegDeparturesBoard,
        initialRunId: String,
        legColor: Color,
        isMetroStatic: Bool
    ) {
        self.board = board
        self.legColor = legColor
        self.isMetroStatic = isMetroStatic
        self._selectedRunId = State(initialValue: initialRunId)
    }

    private var allRuns: [ScheduledDepartureRun] {
        var seen = Set<String>()
        return (board.liveRuns + board.scheduledRuns + board.runs).filter { seen.insert($0.id).inserted }
    }

    private var activeRun: ScheduledDepartureRun? {
        allRuns.first(where: { $0.id == selectedRunId }) ?? board.runs.first ?? allRuns.first
    }

    private var stripRuns: [ScheduledDepartureRun] {
        if let active = activeRun, active.isRealtime && !isMetroStatic && !board.liveRuns.isEmpty {
            return board.liveRuns
        }
        if !board.scheduledRuns.isEmpty, activeRun?.isRealtime == false || isMetroStatic {
            return board.scheduledRuns
        }
        return board.runs.isEmpty ? allRuns : board.runs
    }

    var body: some View {
        VStack(spacing: 0) {
            tripHeader
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 8)

            timeTabsStrip

            Divider()

            if let run = activeRun {
                stopsScrollList(run: run)
            } else {
                Spacer()
                Text("Dettaglio orari non disponibile.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle(board.line.shortName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let shape = board.shape {
                store.setInspectedDepartureOverlay(
                    InspectedDepartureMapOverlay(
                        line: board.line,
                        shape: shape,
                        boardingStop: board.boardingStop,
                        color: legColor,
                        skippedStopIds: board.skippedStopIds
                    )
                )
            }
        }
    }

    private var tripHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: board.line.isMetro ? "tram.fill.tunnel" : (board.line.isTram ? "lightrail.fill" : "bus.fill"))
                        .font(.caption2.weight(.bold))
                    Text(board.line.shortName)
                        .font(.footnote.weight(.heavy))
                        .monospacedDigit()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(legColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text(activeRun?.headsign ?? board.headsign)
                    .font(.headline)
                    .lineLimit(1)
            }
            Text("Da \(board.boardingStop.cleanName)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var timeTabsStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(stripRuns) { run in
                        let isSelected = run.id == (activeRun?.id ?? selectedRunId)
                        let isLive = run.isRealtime && !isMetroStatic
                        Button {
                            withAnimation(.snappy(duration: 0.18)) {
                                selectedRunId = run.id
                            }
                        } label: {
                            VStack(spacing: 6) {
                                HStack(spacing: 3) {
                                    if isLive {
                                        Image(systemName: "dot.radiowaves.right")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(DeviaToTheme.statusLiveGreen)
                                    }
                                    Text(run.timeLabel)
                                        .font(.subheadline.weight(isSelected ? .bold : .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(isSelected ? .primary : .secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected ? Color(.secondarySystemGroupedBackground) : Color.clear,
                                    in: Capsule()
                                )

                                Rectangle()
                                    .fill(isSelected ? (isLive ? DeviaToTheme.statusLiveGreen : DeviaToTheme.interactiveTint) : Color.clear)
                                    .frame(height: 2.5)
                            }
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(run.id)
                    }
                }
                .padding(.horizontal, 12)
            }
            .onAppear {
                proxy.scrollTo(selectedRunId, anchor: .center)
            }
            .onChange(of: selectedRunId) { _, newId in
                withAnimation(.snappy(duration: 0.2)) {
                    proxy.scrollTo(newId, anchor: .center)
                }
            }
        }
    }

    private func stopsScrollList(run: ScheduledDepartureRun) -> some View {
        let previousStops = run.stops.filter(\.isBeforeBoarding)
        let currentAndFollowing = run.stops.filter { !$0.isBeforeBoarding }

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !previousStops.isEmpty {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            showPreviousStops.toggle()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: showPreviousStops ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            Text(showPreviousStops
                                 ? "Nascondi fermate precedenti"
                                 : "Mostra fermate precedenti (\(previousStops.count))")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showPreviousStops {
                        ForEach(previousStops) { item in
                            DepartureStopRow(
                                item: item,
                                legColor: legColor.opacity(0.45),
                                isMetroStatic: isMetroStatic,
                                isFirst: item.id == previousStops.first?.id,
                                isLast: false
                            )
                        }
                    }
                }

                ForEach(currentAndFollowing) { item in
                    DepartureStopRow(
                        item: item,
                        legColor: legColor,
                        isMetroStatic: isMetroStatic,
                        isFirst: item.isBoardingStop && (!showPreviousStops || previousStops.isEmpty),
                        isLast: item.id == currentAndFollowing.last?.id
                    )

                    if item.isBoardingStop, let firstReport = board.reports.first {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(DeviaToTheme.statusTightAmber)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(firstReport.notice.headline ?? "Avviso fermata")
                                    .font(.caption.weight(.semibold))
                                Text(firstReport.notice.reason ?? firstReport.notice.text)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Text("\(board.reports.count) \(board.reports.count == 1 ? "avviso" : "avvisi")")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(
                            DeviaToTheme.statusTightAmber.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .padding(.leading, 52)
                        .padding(.trailing, 16)
                        .padding(.bottom, 8)
                    }
                }
            }
            .padding(.bottom, 24)
        }
    }
}

private struct DepartureStopRow: View {
    let item: DepartureStopTime
    let legColor: Color
    let isMetroStatic: Bool
    let isFirst: Bool
    let isLast: Bool

    private var isLive: Bool {
        item.isRealtime && !isMetroStatic && !(item.isBeforeBoarding && item.scheduledTime < Date())
    }

    private var isPastBeforeBoarding: Bool {
        item.isBeforeBoarding && item.scheduledTime < Date()
    }

    private var etaStatusText: String {
        if isPastBeforeBoarding {
            return "Passata"
        }
        let mins = Int(floor(item.scheduledTime.timeIntervalSinceNow / 60.0))
        let prefix = isLive ? "In orario" : "Programmato"
        if mins <= 0 {
            return "\(prefix) · adesso"
        }
        if mins < 60 {
            return "\(prefix) · tra \(mins) min"
        }
        return prefix
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(isFirst ? Color.clear : legColor)
                        .frame(width: 5)
                    Rectangle()
                        .fill(isLast ? Color.clear : legColor)
                        .frame(width: 5)
                }
                if item.isBoardingStop {
                    Circle()
                        .fill(legColor)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                } else {
                    Circle()
                        .fill(item.isSkipped ? DeviaToTheme.statusAlertRed : Color(.systemBackground))
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(item.isSkipped ? DeviaToTheme.statusAlertRed : legColor, lineWidth: 2.5))
                }
            }
            .frame(width: 24, height: item.isBoardingStop ? 56 : 48)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.stop.cleanName)
                    .font(item.isBoardingStop ? .subheadline.weight(.bold) : .subheadline.weight(.medium))
                    .foregroundStyle(item.isSkipped ? DeviaToTheme.statusAlertRed : (item.isBeforeBoarding ? .secondary : .primary))
                    .strikethrough(item.isSkipped)
                    .lineLimit(1)

                Text(item.isSkipped ? "Fermata sospesa" : etaStatusText)
                    .font(.caption)
                    .foregroundStyle(item.isSkipped ? DeviaToTheme.statusAlertRed : (isLive ? DeviaToTheme.statusLiveGreen : .secondary))
            }

            Spacer(minLength: 8)

            Text(item.timeLabel)
                .font(item.isBoardingStop ? .subheadline.weight(.bold) : .subheadline.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(item.isBeforeBoarding ? .secondary : .primary)
        }
        .padding(.horizontal, 16)
    }
}
#endif
