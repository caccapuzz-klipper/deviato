#if os(iOS)
import DeviaToCore
import SwiftUI

private enum SettingsNavRoute: Hashable {
    case pickWidgetStop
    case pickFavorite(String)
}

/// Dedicated Menu & Settings sheet opened from the top-left button.
struct MenuAndSettingsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var navPath: [SettingsNavRoute] = []

    private var deviatedCount: Int {
        store.totalDeviatedLinesCount
    }

    private var hasCasa: Bool {
        store.favoritePlaces.contains { $0.label.caseInsensitiveCompare("Casa") == .orderedSame }
    }

    private var hasLavoro: Bool {
        store.favoritePlaces.contains { $0.label.caseInsensitiveCompare("Lavoro") == .orderedSame }
    }

    private var activeWidgetStop: SavedFavoriteStop? {
        guard let id = store.widgetStopId else { return nil }
        return store.favoriteStops.first { $0.id == id }
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            List {
                // Brand & unified live network status
                Section {
                    HStack(spacing: 14) {
                        DeviaToLogoView(size: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("DeviaTo")
                                .font(.title3.weight(.bold))
                            Text(store.dataUpdatedAt.map { "Rete GTT aggiornata alle \(TimeFormatterUtil.hhmm($0))" } ?? "Torino · Rete GTT")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)

                    if deviatedCount > 0 {
                        Button {
                            dismiss()
                            store.requestDeviatedLinesFilterTrigger += 1
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(DeviaToTheme.statusAlertRed)
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(deviatedCount) \(deviatedCount == 1 ? "linea deviata" : "linee deviate") oggi")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("Tocca per filtrare subito le linee deviate")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(DeviaToTheme.statusLiveGreen)
                                .font(.title3)
                            Text("Nessuna deviazione rilevata")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                    }
                }

                // Favorite Addresses (Casa, Lavoro, custom — no duplicates!)
                Section {
                    if store.favoritePlaces.isEmpty {
                        Text("Nessun indirizzo preferito salvato. Aggiungi Casa, Lavoro o qualsiasi indirizzo per raggiungerlo in un tocco.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.favoritePlaces) { place in
                            Button {
                                // Immediately close settings and jump straight to calculated directions!
                                dismiss()
                                store.startDirections(to: place)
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
                                    Spacer()
                                    Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                                        .font(.caption)
                                        .foregroundStyle(DeviaToTheme.brandAccent)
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

                    if !hasCasa {
                        Button {
                            navPath.append(.pickFavorite("Casa"))
                        } label: {
                            Label("Imposta indirizzo di Casa", systemImage: "house.fill")
                                .foregroundStyle(.primary)
                        }
                    }

                    if !hasLavoro {
                        Button {
                            navPath.append(.pickFavorite("Lavoro"))
                        } label: {
                            Label("Imposta indirizzo di Lavoro", systemImage: "briefcase.fill")
                                .foregroundStyle(.primary)
                        }
                    }

                    Button {
                        navPath.append(.pickFavorite("Preferito"))
                    } label: {
                        Label("Aggiungi altro indirizzo preferito", systemImage: "plus.circle.fill")
                            .foregroundStyle(DeviaToTheme.brandAccent)
                    }
                } header: {
                    Text("Indirizzi preferiti")
                }

                // Routing & Search Customization
                Section {
                    Toggle(isOn: Binding(
                        get: { store.includeScheduledTrips },
                        set: { store.includeScheduledTrips = $0 }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Mostra percorsi programmati")
                                .font(.subheadline)
                            Text("Include anche corse da orario programmato oltre a quelle live")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(DeviaToTheme.brandAccent)

                    Toggle(isOn: Binding(
                        get: { store.showFavoritePlacesInSearch },
                        set: { store.showFavoritePlacesInSearch = $0 }
                    )) {
                        Text("Indirizzi preferiti nella ricerca")
                            .font(.subheadline)
                    }
                    .tint(DeviaToTheme.brandAccent)

                    Toggle(isOn: Binding(
                        get: { store.showSearchHistory },
                        set: { store.showSearchHistory = $0 }
                    )) {
                        Text("Cronologia posti cercati")
                            .font(.subheadline)
                    }
                    .tint(DeviaToTheme.brandAccent)

                    Toggle(isOn: Binding(
                        get: { store.preferLessWalking },
                        set: { store.preferLessWalking = $0 }
                    )) {
                        Text("Preferisci meno a piedi")
                            .font(.subheadline)
                    }
                    .tint(DeviaToTheme.brandAccent)

                    if !store.recentPlaces.isEmpty {
                        Button(role: .destructive) {
                            store.clearRecentPlaces()
                        } label: {
                            Label("Svuota cronologia ricerche (\(store.recentPlaces.count))", systemImage: "trash")
                        }
                    }
                } header: {
                    Text("Ricerca e percorsi")
                }

                // Map & Widget
                Section {
                    Picker("Stile mappa", selection: Binding(
                        get: { store.mapStyleChoice },
                        set: { store.mapStyleChoice = $0 }
                    )) {
                        Text("Standard").tag(MapStyleChoice.standard)
                        Text("Ibrida (Satellite)").tag(MapStyleChoice.hybrid)
                    }

                    Button {
                        navPath.append(.pickWidgetStop)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "square.grid.2x2.fill")
                                .foregroundStyle(DeviaToTheme.brandAccent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Fermata nel Widget Home")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(activeWidgetStop.map { "\($0.name) (Palina \($0.code ?? $0.id)) · Tocca per cambiare" } ?? "Tocca per scegliere la fermata del Widget")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Button {
                        Task { await store.refreshIndex(force: true) }
                    } label: {
                        HStack {
                            Label("Aggiorna dati rete GTT", systemImage: "arrow.clockwise")
                            Spacer()
                            if store.isLoadingIndex {
                                ProgressView().scaleEffect(0.8)
                            }
                        }
                    }
                } header: {
                    Text("Mappa e Widget")
                } footer: {
                    if AppGroupStorage.isSharedContainerAvailable {
                        Text("Condivisione Widget attiva (\(AppGroupStorage.resolvedGroupId ?? GTTConfig.appGroupId)).")
                    } else {
                        Text("Avviso: con Sideloadly Free (Apple ID gratuito) iOS disabilita gli App Group, quindi il Widget Home non può leggere la fermata scelta dall'app.")
                    }
                }
            }
            .deviatoSoftScrollEdge()
            .navigationTitle("Menu e Impostazioni")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fine") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .navigationDestination(for: SettingsNavRoute.self) { route in
                switch route {
                case .pickWidgetStop:
                    PlaceSearchListView(pickingOrigin: false, savingFavoritePreset: "WIDGET") { selection in
                        if let stop = selection.stop {
                            store.setWidgetStop(stop, arrivals: nil)
                        }
                        navPath.removeAll()
                    }
                case .pickFavorite(let preset):
                    PlaceSearchListView(pickingOrigin: false, savingFavoritePreset: preset) { selection in
                        let icon = preset == "Casa" ? "house.fill" : (preset == "Lavoro" ? "briefcase.fill" : "star.fill")
                        let label = preset == "Preferito" ? selection.name : preset
                        store.saveFavoritePlace(selection, label: label, icon: icon)
                        navPath.removeAll()
                    }
                }
            }
        }
    }
}
#endif
