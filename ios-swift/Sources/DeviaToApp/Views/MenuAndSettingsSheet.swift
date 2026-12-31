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
    @State private var refreshOutcome: RefreshOutcome?
    @State private var showWidgetDiagnostics = false

    private enum RefreshOutcome {
        case success
        case failed
    }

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
                                .foregroundStyle(store.isDataStale ? DeviaToTheme.statusTightAmber : .secondary)
                            if store.isDataStale, let updated = store.dataUpdatedAt {
                                Text("Avvisi fermi \(StaleDataEvaluator.sinceLabel(generatedAt: updated, calendar: TimeFormatterUtil.turinCalendar))")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(DeviaToTheme.statusTightAmber)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)

                    if deviatedCount > 0 {
                        Button {
                            store.openDeviatedLinesFilter()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(DeviaToTheme.statusAlertRed)
                                    .font(.title3)
                                    .accessibilityHidden(true)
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
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                        }
                    } else {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(DeviaToTheme.statusLiveGreen)
                                .font(.title3)
                                .accessibilityHidden(true)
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
                                store.startDirections(to: place)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: place.icon)
                                        .foregroundStyle(DeviaToTheme.interactiveTint)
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
                                        .foregroundStyle(DeviaToTheme.interactiveTint)
                                }
                                .frame(minHeight: 44)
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
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }

                    if !hasLavoro {
                        Button {
                            navPath.append(.pickFavorite("Lavoro"))
                        } label: {
                            Label("Imposta indirizzo di Lavoro", systemImage: "briefcase.fill")
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }

                    Button {
                        navPath.append(.pickFavorite("Preferito"))
                    } label: {
                        Label("Aggiungi altro indirizzo preferito", systemImage: "plus.circle.fill")
                            .foregroundStyle(DeviaToTheme.interactiveTint)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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
                    .tint(DeviaToTheme.interactiveTint)

                    Toggle(isOn: Binding(
                        get: { store.showFavoritePlacesInSearch },
                        set: { store.showFavoritePlacesInSearch = $0 }
                    )) {
                        Text("Indirizzi preferiti nella ricerca")
                            .font(.subheadline)
                    }
                    .tint(DeviaToTheme.interactiveTint)

                    Toggle(isOn: Binding(
                        get: { store.showSearchHistory },
                        set: { store.showSearchHistory = $0 }
                    )) {
                        Text("Cronologia posti cercati")
                            .font(.subheadline)
                    }
                    .tint(DeviaToTheme.interactiveTint)

                    Toggle(isOn: Binding(
                        get: { store.preferLessWalking },
                        set: { store.preferLessWalking = $0 }
                    )) {
                        Text("Preferisci meno a piedi")
                            .font(.subheadline)
                    }
                    .tint(DeviaToTheme.interactiveTint)

                    if !store.recentPlaces.isEmpty {
                        Button(role: .destructive) {
                            store.clearRecentPlaces()
                        } label: {
                            Label("Svuota cronologia ricerche (\(store.recentPlaces.count))", systemImage: "trash")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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
                                .foregroundStyle(DeviaToTheme.interactiveTint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Fermata nel Widget Home")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(activeWidgetStop.map { fav in
                                    let clean = TransitStop(id: fav.id, code: fav.code, name: fav.name, coordinate: fav.coordinate).cleanName
                                    return "\(clean) (Palina \(fav.code ?? fav.id)) · Tocca per cambiare"
                                } ?? "Tocca per scegliere la fermata del Widget")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 44)
                    }

                    Button {
                        Task {
                            refreshOutcome = nil
                            let ok = await store.refreshIndex(force: true)
                            refreshOutcome = ok ? .success : .failed
                        }
                    } label: {
                        HStack {
                            Label("Aggiorna dati rete GTT", systemImage: "arrow.clockwise")
                            Spacer()
                            if store.isLoadingIndex {
                                ProgressView().scaleEffect(0.8)
                            } else if refreshOutcome == .success {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(DeviaToTheme.statusLiveGreen)
                                    .accessibilityLabel("Aggiornamento riuscito")
                            } else if refreshOutcome == .failed {
                                Label("Offline", systemImage: "wifi.exclamationmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DeviaToTheme.statusAlertRed)
                            }
                        }
                        .frame(minHeight: 44)
                    }

                    DisclosureGroup("Stato sincronizzazione Widget", isExpanded: $showWidgetDiagnostics) {
                        VStack(alignment: .leading, spacing: 4) {
                            if AppGroupStorage.isSharedContainerAvailable {
                                Label("Sincronizzazione attiva", systemImage: "checkmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DeviaToTheme.statusLiveGreen)
                                Text("Il Widget Home riceve automaticamente la fermata scelta nell'app.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Label("Sincronizzazione limitata su questa installazione", systemImage: "info.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DeviaToTheme.statusTightAmber)
                                Text("Le firme con Apple ID gratuito disabilitano la condivisione tra app e Widget Home.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .font(.subheadline)
                } header: {
                    Text("Mappa e Widget")
                }

                // Legend, Privacy & Mandatory Open-Data Attribution
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        legendRow(
                            pill: "Verificato",
                            color: DeviaToTheme.statusLiveGreen,
                            description: "Percorso deviato ricostruito sulle vie e validato."
                        )
                        legendRow(
                            pill: "Da confermare",
                            color: DeviaToTheme.statusTightAmber,
                            description: "Percorso stimato: verifica sempre il testo ufficiale GTT."
                        )
                        legendRow(
                            pill: "Avviso GTT",
                            color: .secondary,
                            description: "Solo testo ufficiale, senza ricostruzione geometrica."
                        )
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Dati di trasporto: GTT S.p.A. – Gruppo Torinese Trasporti (dati aperti CC BY 4.0, solo uso non commerciale). Cartografia: Apple MapKit.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("DeviaTo è un progetto indipendente, non affiliato né approvato da GTT. Nessun account, nessuna pubblicità: la posizione non lascia il dispositivo.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Legenda e attribuzioni")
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
                    PlaceSearchListView(pickingOrigin: false, savingFavoritePreset: "WIDGET", showQRButton: false) { selection in
                        if let stop = selection.stop {
                            store.setWidgetStop(stop, arrivals: nil)
                        }
                        navPath.removeAll()
                    }
                case .pickFavorite(let preset):
                    PlaceSearchListView(pickingOrigin: false, savingFavoritePreset: preset, showQRButton: false) { selection in
                        let icon = preset == "Casa" ? "house.fill" : (preset == "Lavoro" ? "briefcase.fill" : "star.fill")
                        let label = preset == "Preferito" ? selection.name : preset
                        store.saveFavoritePlace(selection, label: label, icon: icon)
                        navPath.removeAll()
                    }
                }
            }
        }
    }

    private func legendRow(pill: String, color: Color, description: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            StatusPillView(label: pill, color: color)
            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
#endif
