#if os(iOS)
import DeviaToCore
import SwiftUI

/// Dedicated Menu & Settings sheet opened from the top-left button (always presented
/// cleanly above the bottom sheet so it is never obscured or unresponsive).
struct MenuAndSettingsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    private var deviatedCount: Int {
        store.deviationsSummary?.byRoute.values.filter(\.hasActiveDeviation).count ?? 0
    }

    private var activeWidgetStop: SavedFavoriteStop? {
        guard let id = store.widgetStopId else { return nil }
        return store.favoriteStops.first { $0.id == id }
    }

    var body: some View {
        NavigationStack {
            List {
                // Brand & live network status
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

                    Button {
                        dismiss()
                        store.requestDeviatedLinesFilterTrigger += 1
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: deviatedCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                                .foregroundStyle(deviatedCount > 0 ? DeviaToTheme.statusAlertRed : DeviaToTheme.statusLiveGreen)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(deviatedCount > 0 ? "\(deviatedCount) linee deviate oggi" : "Nessuna deviazione rilevata")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("Mostra subito le linee deviate sulla lista")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                // Favorite Addresses (Casa, Lavoro, custom)
                Section {
                    if store.favoritePlaces.isEmpty {
                        Text("Nessun indirizzo preferito salvato. Aggiungi Casa, Lavoro o qualsiasi indirizzo per raggiungerlo in un tocco.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.favoritePlaces) { place in
                            Button {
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

                    Button {
                        store.openSearchToAddFavorite(presetLabel: "Casa")
                    } label: {
                        Label("Imposta indirizzo di Casa", systemImage: "house.fill")
                            .foregroundStyle(.primary)
                    }

                    Button {
                        store.openSearchToAddFavorite(presetLabel: "Lavoro")
                    } label: {
                        Label("Imposta indirizzo di Lavoro", systemImage: "briefcase.fill")
                            .foregroundStyle(.primary)
                    }

                    Button {
                        store.openSearchToAddFavorite(presetLabel: "Preferito")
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

                    HStack(spacing: 12) {
                        Image(systemName: "square.grid.2x2.fill")
                            .foregroundStyle(DeviaToTheme.brandAccent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Widget Home")
                                .font(.subheadline.weight(.medium))
                            Text(activeWidgetStop.map { "\($0.name) (Palina \($0.code ?? $0.id))" } ?? "Tieni premuto il widget → Modifica Widget per scegliere la palina")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
        }
    }
}
#endif
