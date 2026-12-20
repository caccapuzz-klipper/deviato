#if os(iOS)
import DeviaToCore
import SwiftUI

/// Slide-over sidebar drawer with real utility:
/// - GTT network live status + quick filter to today's deviated lines
/// - 1-tap quick directions (saved journeys + key Turin hubs + custom Da -> A)
/// - Home Widget stop status & quick picker
/// - Map style switch (Standard / Hybrid) & Walking preference
struct SidebarDrawerView: View {
    @Environment(AppStore.self) private var store
    @Binding var isOpen: Bool
    var onShowDeviatedLines: () -> Void
    @GestureState private var dragOffset: CGFloat = 0

    private var deviatedCount: Int {
        store.deviationsSummary?.byRoute.values.filter(\.hasActiveDeviation).count ?? 0
    }

    private var activeWidgetStop: SavedFavoriteStop? {
        guard let id = store.widgetStopId else { return nil }
        return store.favoriteStops.first { $0.id == id }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if isOpen {
                Color.black.opacity(0.38)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture {
                        withAnimation(.snappy(duration: 0.28)) {
                            isOpen = false
                        }
                    }

                drawerContent
                    .frame(width: 304)
                    .offset(x: min(0, dragOffset))
                    .transition(.move(edge: .leading))
                    .gesture(
                        DragGesture(minimumDistance: 12)
                            .updating($dragOffset) { value, state, _ in
                                if value.translation.width < 0 {
                                    state = value.translation.width
                                }
                            }
                            .onEnded { value in
                                if value.translation.width < -75 || value.predictedEndTranslation.width < -140 {
                                    withAnimation(.snappy(duration: 0.26)) {
                                        isOpen = false
                                    }
                                }
                            }
                    )
            }
        }
        .animation(.snappy(duration: 0.3), value: isOpen)
    }

    private var drawerContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(DeviaToTheme.brandAccent)
                        .frame(width: 40, height: 40)
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundStyle(DeviaToTheme.brandInk)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("DeviaTo")
                        .font(.title3.weight(.bold))
                    Text(store.dataUpdatedAt.map { "Aggiornata alle \(TimeFormatterUtil.hhmm($0))" } ?? "Torino · Rete GTT")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        isOpen = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // 1. Network status & Deviations filter
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader("Stato rete GTT")
                        Button {
                            withAnimation(.snappy) { isOpen = false }
                            onShowDeviatedLines()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: deviatedCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                                    .foregroundStyle(deviatedCount > 0 ? DeviaToTheme.statusAlertRed : DeviaToTheme.statusLiveGreen)
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(deviatedCount > 0 ? "\(deviatedCount) linee deviate oggi" : "Nessuna deviazione rilevata")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .contentTransition(.numericText())
                                    Text("Tocca per filtrare le linee deviate")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(12)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    // 2. Quick Directions
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader("Direzioni rapide")

                        Button {
                            withAnimation(.snappy) { isOpen = false }
                            store.activeModal = .tripPlanner
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                                    .foregroundStyle(DeviaToTheme.brandInk)
                                Text("Nuovo percorso Da → A")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(DeviaToTheme.brandInk)
                                Spacer()
                            }
                            .padding(12)
                            .background(DeviaToTheme.brandAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        ForEach(AppStore.quickTurinHubs) { hub in
                            Button {
                                withAnimation(.snappy) { isOpen = false }
                                store.applyPlaceSelection(hub, pickingOrigin: false)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "mappin.circle.fill")
                                        .foregroundStyle(DeviaToTheme.brandAccent)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(hub.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        if let sub = hub.subtitle {
                                            Text(sub)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // 3. Home Widget Status
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader("Widget Home")
                        HStack(spacing: 10) {
                            Image(systemName: "square.grid.2x2.fill")
                                .foregroundStyle(DeviaToTheme.brandAccent)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(activeWidgetStop?.name ?? "Configurabile da Home")
                                    .font(.subheadline.weight(.semibold))
                                Text(activeWidgetStop?.code.map { "Palina \($0) · attiva" } ?? "Tieni premuto il widget → Modifica Widget")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    // 4. Map & Routing Preferences
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader("Mappa e preferenze")

                        Picker("Stile mappa", selection: Binding(
                            get: { store.mapStyleChoice },
                            set: { store.mapStyleChoice = $0 }
                        )) {
                            Text("Standard").tag(MapStyleChoice.standard)
                            Text("Ibrida").tag(MapStyleChoice.hybrid)
                        }
                        .pickerStyle(.segmented)

                        Toggle(isOn: Binding(
                            get: { store.preferLessWalking },
                            set: { store.preferLessWalking = $0 }
                        )) {
                            Label("Preferisci meno a piedi", systemImage: "figure.walk")
                                .font(.subheadline)
                        }
                        .tint(DeviaToTheme.brandAccent)

                        Button {
                            Task { await store.refreshIndex(force: true) }
                        } label: {
                            HStack {
                                Label("Aggiorna dati GTT", systemImage: "arrow.clockwise")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                if store.isLoadingIndex {
                                    ProgressView().scaleEffect(0.8)
                                }
                            }
                            .padding(12)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(18)
            }
            .deviatoSoftScrollEdge()
        }
        .background(.ultraThickMaterial)
        .ignoresSafeArea(edges: .bottom)
        .shadow(color: .black.opacity(0.24), radius: 22, x: 6)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.leading, 4)
    }
}
#endif
