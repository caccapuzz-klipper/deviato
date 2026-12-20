#if os(iOS)
import AppIntents
import DeviaToCore
import SwiftUI
import WidgetKit

// MARK: - App Intents for "Modifica Widget" & Interactive Refresh

enum TurinStopPreset: String, AppEnum, Sendable {
    case fromApp
    case portaNuova
    case politecnico
    case portaSusa
    case xviiiDicembre
    case laTorre

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Fermata"

    static let caseDisplayRepresentations: [TurinStopPreset: DisplayRepresentation] = [
        .fromApp: "Fermata preferita dall'app",
        .portaNuova: "Porta Nuova (Palina 40)",
        .politecnico: "Politecnico (Palina 3283)",
        .portaSusa: "Porta Susa (Palina 1297)",
        .xviiiDicembre: "XVIII Dicembre (Palina 29)",
        .laTorre: "La Torre · Nichelino (Palina 918)",
    ]

    var info: (code: String, name: String)? {
        switch self {
        case .fromApp: return nil
        case .portaNuova: return ("40", "Porta Nuova")
        case .politecnico: return ("3283", "Politecnico")
        case .portaSusa: return ("1297", "Porta Susa")
        case .xviiiDicembre: return ("29", "XVIII Dicembre")
        case .laTorre: return ("918", "La Torre")
        }
    }
}

struct SelectStopWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Fermata GTT"
    static let description = IntentDescription("Scegli una fermata GTT o inserisci il numero di palina.")

    @Parameter(title: "Fermata", default: .fromApp)
    var presetStop: TurinStopPreset

    @Parameter(title: "Oppure n° palina (es. 40)", default: "")
    var customPalina: String
}

struct RefreshStopWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Aggiorna fermata"
    static let description = IntentDescription("Aggiorna gli arrivi GTT in tempo reale.")

    func perform() async throws -> some IntentResult {
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

// MARK: - Timeline Entry & Provider

struct DeviatoWidgetEntry: TimelineEntry {
    let date: Date
    let stop: WidgetStopPayload?
}

struct DeviatoWidgetProvider: AppIntentTimelineProvider {
    private let liveClient = GTTLiveClient()

    func placeholder(in context: Context) -> DeviatoWidgetEntry {
        DeviatoWidgetEntry(date: .now, stop: Self.samplePayload)
    }

    func snapshot(for configuration: SelectStopWidgetIntent, in context: Context) async -> DeviatoWidgetEntry {
        if let resolved = resolveTargetStop(for: configuration) {
            return DeviatoWidgetEntry(date: .now, stop: resolved)
        }
        return DeviatoWidgetEntry(date: .now, stop: Self.samplePayload)
    }

    func timeline(for configuration: SelectStopWidgetIntent, in context: Context) async -> Timeline<DeviatoWidgetEntry> {
        guard let target = resolveTargetStop(for: configuration) else {
            let next = Calendar.current.date(byAdding: .minute, value: 15, to: .now) ?? .now
            return Timeline(entries: [DeviatoWidgetEntry(date: .now, stop: nil)], policy: .after(next))
        }

        let palina = (target.code?.isEmpty == false ? target.code : nil) ?? target.id
        var finalPayload = target

        if let response = try? await liveClient.fetchStopArrivals(stopCode: palina, stopId: target.id) {
            let now = Date()
            let liveItems: [WidgetArrivalItem] = response.lines.prefix(5).compactMap { lineArr in
                guard let next = lineArr.nextArrival else { return nil }
                let isMetro = RouteKeyNormalizer.normalize(lineArr.linea) == "M1"
                return WidgetArrivalItem(
                    line: lineArr.linea,
                    direction: lineArr.direzioneBreve ?? lineArr.direzione,
                    eta: next.etaLabel(from: now),
                    orario: next.orario,
                    isRealtime: isMetro ? false : next.isRealtime
                )
            }
            if !liveItems.isEmpty {
                finalPayload = WidgetStopPayload(
                    id: target.id,
                    name: target.name,
                    code: target.code,
                    lines: response.lines.map(\.linea),
                    updatedAt: Date().ISO8601Format(),
                    arrivals: liveItems
                )
            }
        }

        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 5, to: .now) ?? .now
        return Timeline(entries: [DeviatoWidgetEntry(date: .now, stop: finalPayload)], policy: .after(nextRefresh))
    }

    private func resolveTargetStop(for config: SelectStopWidgetIntent) -> WidgetStopPayload? {
        let trimmedCustom = config.customPalina.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            return WidgetStopPayload(
                id: trimmedCustom,
                name: "Palina \(trimmedCustom)",
                code: trimmedCustom,
                lines: nil,
                updatedAt: nil,
                arrivals: []
            )
        }
        if let preset = config.presetStop.info {
            return WidgetStopPayload(
                id: preset.code,
                name: preset.name,
                code: preset.code,
                lines: nil,
                updatedAt: nil,
                arrivals: []
            )
        }
        if let cached = loadAppGroupStop() {
            return cached
        }
        // Sensible default so the widget is immediately alive on first add (editable via "Modifica Widget").
        return WidgetStopPayload(id: "40", name: "Porta Nuova", code: "40", lines: ["4", "15"], updatedAt: nil, arrivals: [])
    }

    private func loadAppGroupStop() -> WidgetStopPayload? {
        guard let defaults = UserDefaults(suiteName: GTTConfig.appGroupId),
              let data = defaults.data(forKey: GTTConfig.widgetPayloadKey),
              let payload = try? JSONDecoder().decode(WidgetStopPayload.self, from: data) else {
            return nil
        }
        return payload
    }

    private static let samplePayload = WidgetStopPayload(
        id: "40",
        name: "Porta Nuova",
        code: "40",
        lines: ["4", "15"],
        updatedAt: nil,
        arrivals: [
            WidgetArrivalItem(line: "4", direction: "FALCHERA", eta: "3 min", orario: "17:04", isRealtime: true),
            WidgetArrivalItem(line: "15", direction: "SASSI", eta: "7 min", orario: "17:08", isRealtime: true),
        ]
    )
}

// MARK: - Widget UI

private enum WidgetPalette {
    static let brandYellow = Color(red: 245.0 / 255.0, green: 180.0 / 255.0, blue: 0.0)
    static let brandInk = Color(red: 0.05, green: 0.05, blue: 0.05)
    static let liveGreen = Color(red: 52.0 / 255.0, green: 199.0 / 255.0, blue: 89.0 / 255.0)
}

struct DeviatoWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DeviatoWidgetEntry

    var body: some View {
        Group {
            switch family {
            case .accessoryRectangular:
                lockScreenView
            case .systemSmall:
                smallView
            default:
                mediumView
            }
        }
        .widgetURL(deepLinkURL)
        .containerBackground(for: .widget) {
            Color(.systemBackground)
        }
    }

    private var deepLinkURL: URL? {
        guard let stop = entry.stop else { return URL(string: "deviato://home") }
        let code = stop.code ?? stop.id
        return URL(string: "deviato://stop?code=\(code)")
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Circle()
                    .fill(WidgetPalette.brandYellow)
                    .frame(width: 8, height: 8)
                Text(entry.stop?.name ?? "DeviaTo")
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button(intent: RefreshStopWidgetIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if let stop = entry.stop, !stop.arrivals.isEmpty {
                ForEach(stop.arrivals.prefix(3)) { item in
                    HStack(spacing: 6) {
                        Text(item.line)
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundStyle(WidgetPalette.brandInk)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(WidgetPalette.brandYellow, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        Spacer(minLength: 2)
                        Text(item.eta)
                            .font(.caption.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(item.isRealtime ? WidgetPalette.liveGreen : .primary)
                    }
                }
            } else {
                Spacer()
                Text("Tieni premuto → Modifica Widget per scegliere la palina")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            Spacer(minLength: 0)
        }
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(WidgetPalette.brandYellow)
                        .frame(width: 22, height: 22)
                        .overlay(
                            Image(systemName: "bus.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(WidgetPalette.brandInk)
                        )
                    VStack(alignment: .leading, spacing: 0) {
                        Text(entry.stop?.name ?? "Scegli fermata")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                        if let code = entry.stop?.code {
                            Text("Palina \(code) · Torino GTT")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                Button(intent: RefreshStopWidgetIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .padding(6)
                        .background(Color.secondary.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
            }

            if let stop = entry.stop, !stop.arrivals.isEmpty {
                VStack(spacing: 5) {
                    ForEach(stop.arrivals.prefix(3)) { item in
                        HStack(spacing: 8) {
                            Text(item.line)
                                .font(.system(size: 12, weight: .heavy, design: .rounded))
                                .foregroundStyle(WidgetPalette.brandInk)
                                .frame(minWidth: 32)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(WidgetPalette.brandYellow, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Text(item.direction)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            HStack(spacing: 4) {
                                if item.isRealtime {
                                    Circle()
                                        .fill(WidgetPalette.liveGreen)
                                        .frame(width: 6, height: 6)
                                }
                                Text(item.eta)
                                    .font(.caption.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(item.isRealtime ? WidgetPalette.liveGreen : .primary)
                            }
                        }
                    }
                }
            } else {
                Text("Nessun passaggio imminente · Tieni premuto per cambiare palina")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var lockScreenView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.stop?.name ?? "DeviaTo")
                .font(.caption2.weight(.bold))
                .lineLimit(1)
            if let stop = entry.stop, !stop.arrivals.isEmpty {
                ForEach(stop.arrivals.prefix(2)) { item in
                    HStack {
                        Text("\(item.line) \(item.direction)")
                            .font(.caption2)
                            .lineLimit(1)
                        Spacer()
                        Text(item.eta)
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                    }
                }
            } else {
                Text("Modifica widget per palina")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

@main
struct DeviatoWidgetBundle: WidgetBundle {
    var body: some Widget {
        DeviatoStopWidget()
    }
}

struct DeviatoStopWidget: Widget {
    let kind = "DeviatoStopWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: SelectStopWidgetIntent.self, provider: DeviatoWidgetProvider()) { entry in
            DeviatoWidgetView(entry: entry)
        }
        .configurationDisplayName("Fermata GTT Live")
        .description("Passaggi in tempo reale della tua palina GTT preferita.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}
#else
public enum DeviatoWidgetLinuxPlaceholder {}
#endif
