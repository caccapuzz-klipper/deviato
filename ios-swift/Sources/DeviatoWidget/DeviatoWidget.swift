#if os(iOS)
import ActivityKit
import DeviaToCore
import SwiftUI
import UIKit
import WidgetKit

// MARK: - StaticConfiguration Timeline Provider (works 100% with xtool — no AppIntents metadata needed!)

struct DeviatoWidgetEntry: TimelineEntry {
    let date: Date
    let stop: WidgetStopPayload
    let isConfigured: Bool
}

private struct SendableTimelineCompletion: @unchecked Sendable {
    let call: (Timeline<DeviatoWidgetEntry>) -> Void
}

struct DeviatoWidgetProvider: TimelineProvider, Sendable {
    private let liveClient = GTTLiveClient()

    func placeholder(in context: Context) -> DeviatoWidgetEntry {
        DeviatoWidgetEntry(date: .now, stop: Self.samplePayload, isConfigured: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (DeviatoWidgetEntry) -> Void) {
        if context.isPreview {
            completion(DeviatoWidgetEntry(date: .now, stop: Self.samplePayload, isConfigured: true))
            return
        }
        if let cached = loadAppGroupStop() {
            completion(DeviatoWidgetEntry(date: .now, stop: cached, isConfigured: true))
        } else {
            completion(DeviatoWidgetEntry(date: .now, stop: Self.unconfiguredPlaceholder, isConfigured: false))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DeviatoWidgetEntry>) -> Void) {
        guard let target = loadAppGroupStop() else {
            let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: .now) ?? .now
            let entry = DeviatoWidgetEntry(date: .now, stop: Self.unconfiguredPlaceholder, isConfigured: false)
            completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
            return
        }
        let palina = (target.code?.isEmpty == false ? target.code : nil) ?? target.id
        let client = liveClient
        let finish = SendableTimelineCompletion(call: completion)

        Task {
            var finalPayload = target
            if let response = try? await client.fetchStopArrivals(stopCode: palina, stopId: target.id) {
                let now = Date()
                let existingByLine = Dictionary(
                    target.arrivals.map { (RouteKeyNormalizer.normalize($0.line), $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                let liveItems: [WidgetArrivalItem] = response.lines.prefix(5).compactMap { lineArr in
                    guard let next = lineArr.nextArrival else { return nil }
                    let norm = RouteKeyNormalizer.normalize(lineArr.linea)
                    let isMetro = norm == "M1"
                    let prior = existingByLine[norm]
                    return WidgetArrivalItem(
                        line: lineArr.linea,
                        direction: lineArr.direzioneBreve ?? lineArr.direzione,
                        eta: next.etaLabel(from: now, calendar: TimeFormatterUtil.turinCalendar),
                        orario: next.orario,
                        isRealtime: isMetro ? false : next.isRealtime,
                        colorHex: prior?.colorHex,
                        isTram: prior?.isTram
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
            let entry = DeviatoWidgetEntry(date: .now, stop: finalPayload, isConfigured: true)
            finish.call(Timeline(entries: [entry], policy: .after(nextRefresh)))
        }
    }

    private func loadAppGroupStop() -> WidgetStopPayload? {
        AppGroupStorage.loadWidgetPayload()
    }

    private static let unconfiguredPlaceholder = WidgetStopPayload(
        id: "",
        name: "Scegli una fermata",
        code: nil,
        lines: [],
        updatedAt: nil,
        arrivals: []
    )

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

// MARK: - Stop Widget UI

private enum WidgetPalette {
    static let brandYellow = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 214.0 / 255.0, blue: 10.0 / 255.0, alpha: 1.0)
            : UIColor(red: 245.0 / 255.0, green: 180.0 / 255.0, blue: 0.0, alpha: 1.0)
    })
    static let brandInk = Color(red: 1.0 / 255.0, green: 1.0 / 255.0, blue: 1.0 / 255.0)
    static let liveGreen = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 48.0 / 255.0, green: 209.0 / 255.0, blue: 88.0 / 255.0, alpha: 1.0)
            : UIColor(red: 24.0 / 255.0, green: 138.0 / 255.0, blue: 56.0 / 255.0, alpha: 1.0)
    })
    static let metroRed = Color(red: 211.0 / 255.0, green: 47.0 / 255.0, blue: 47.0 / 255.0)
    static let tramTeal = Color(red: 0.0, green: 0.48, blue: 0.40)
    static let busBlue = Color(red: 0.14, green: 0.35, blue: 0.68)
    static let progressBlue = Color(red: 10.0 / 255.0, green: 132.0 / 255.0, blue: 1.0)

    private static let turinTramLines: Set<String> = ["3", "4", "7", "9", "10", "13", "15", "16", "16CS", "16CD"]

    static func lineBadgeColors(for item: WidgetArrivalItem) -> (background: Color, foreground: Color) {
        let norm = RouteKeyNormalizer.normalize(item.line)
        if norm == "M1" {
            return (metroRed, .white)
        }
        if let hex = item.colorHex?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")),
           hex.count == 6,
           let value = UInt64(hex, radix: 16) {
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            let lum = relativeLuminance(r: r, g: g, b: b)
            let contrastWithWhite = (1.0 + 0.05) / (lum + 0.05)
            return (Color(red: r, green: g, blue: b), contrastWithWhite >= 4.0 ? .white : brandInk)
        }
        if item.isTram == true || turinTramLines.contains(norm) {
            return (tramTeal, .white)
        }
        return (busBlue, .white)
    }

    private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    static func color(fromHex hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else { return progressBlue }
        return Color(
            red: Double((val >> 16) & 0xFF) / 255.0,
            green: Double((val >> 8) & 0xFF) / 255.0,
            blue: Double(val & 0xFF) / 255.0
        )
    }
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
            Color(.secondarySystemBackground)
        }
    }

    private var deepLinkURL: URL? {
        guard entry.isConfigured else {
            return URL(string: "deviato://widget-setup")
        }
        let code = entry.stop.code ?? entry.stop.id
        return URL(string: "deviato://stop?code=\(code)&name=\(entry.stop.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(WidgetPalette.brandYellow)
                    .frame(width: 8, height: 8)
                Text(entry.stop.name)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if entry.isConfigured {
                    Text(TimeFormatterUtil.hhmm(entry.date))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            if !entry.stop.arrivals.isEmpty {
                ForEach(entry.stop.arrivals.prefix(3)) { item in
                    let badge = WidgetPalette.lineBadgeColors(for: item)
                    HStack(spacing: 6) {
                        Text(item.line)
                            .font(.caption2.weight(.heavy))
                            .monospacedDigit()
                            .foregroundStyle(badge.foreground)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(badge.background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        Spacer(minLength: 2)
                        Text(item.eta)
                            .font(.caption.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(item.isRealtime ? WidgetPalette.liveGreen : .primary)
                    }
                }
            } else if !entry.isConfigured {
                Spacer()
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: "hand.tap.fill")
                        .font(.subheadline)
                        .foregroundStyle(WidgetPalette.progressBlue)
                    Text("Tocca qui per scegliere la tua fermata GTT")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            } else {
                Spacer()
                Text("Palina \(entry.stop.code ?? entry.stop.id) · Tocca per aprire")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(WidgetPalette.brandYellow)
                    .frame(width: 24, height: 24)
                    .overlay(
                        Image(systemName: "bus.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(WidgetPalette.brandInk)
                    )
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.stop.name)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                    if let code = entry.stop.code {
                        Text("Palina \(code) · Torino GTT")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(TimeFormatterUtil.hhmm(entry.date))
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if !entry.stop.arrivals.isEmpty {
                VStack(spacing: 5) {
                    ForEach(entry.stop.arrivals.prefix(3)) { item in
                        let badge = WidgetPalette.lineBadgeColors(for: item)
                        HStack(spacing: 8) {
                            Text(item.line)
                                .font(.caption.weight(.heavy))
                                .monospacedDigit()
                                .foregroundStyle(badge.foreground)
                                .frame(minWidth: 32)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(badge.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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
            } else if !entry.isConfigured {
                HStack(spacing: 8) {
                    Image(systemName: "hand.tap.fill")
                        .font(.subheadline)
                        .foregroundStyle(WidgetPalette.progressBlue)
                    Text("Tocca questo widget per scegliere la palina GTT da mostrare qui.")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } else {
                Text("Nessun passaggio imminente · Tocca per aggiornare nell'app")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var lockScreenView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.stop.name)
                .font(.caption2.weight(.bold))
                .lineLimit(1)
            if !entry.stop.arrivals.isEmpty {
                ForEach(entry.stop.arrivals.prefix(2)) { item in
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
            } else if !entry.isConfigured {
                Text("Tocca per impostare")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("Palina \(entry.stop.code ?? entry.stop.id)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct DeviatoStopWidget: Widget {
    let kind = "DeviatoStopWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: DeviatoWidgetProvider()) { entry in
            DeviatoWidgetView(entry: entry)
        }
        .configurationDisplayName("Fermata GTT Live")
        .description("Passaggi in tempo reale della tua palina GTT preferita.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

// MARK: - Google Maps-Style Live Activity (Lock Screen + Dynamic Island, zero push spam!)

struct DeviatoGuidanceLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DeviatoGuidanceAttributes.self) { context in
            let accent = WidgetPalette.color(fromHex: context.state.legColorHex)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.headline)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("Arrivo \(context.state.arrivalTimeLabel) · \(context.attributes.destinationName)")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(context.state.lineShortName)
                        .font(.caption.weight(.heavy))
                        .foregroundStyle(WidgetPalette.brandInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(WidgetPalette.brandYellow, in: Capsule())
                }

                // Google Maps-style transit progress bar
                GeometryReader { geo in
                    let pct = max(0.06, min(1.0, context.state.progress))
                    let barWidth = geo.size.width
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(0.22))
                            .frame(height: 6)
                        Capsule()
                            .fill(accent)
                            .frame(width: barWidth * pct, height: 6)
                        Circle()
                            .fill(.white)
                            .frame(width: 22, height: 22)
                            .overlay(
                                Image(systemName: context.state.isWalk ? "figure.walk" : "location.north.fill")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(accent)
                                    .rotationEffect(.degrees(context.state.isWalk ? 0 : 90))
                            )
                            .offset(x: max(0, min(barWidth - 22, barWidth * pct - 11)))
                    }
                }
                .frame(height: 22)

                Text(context.state.subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            .padding(16)
            .widgetURL(URL(string: "deviato://guidance"))
            .activityBackgroundTint(Color(red: 0.11, green: 0.12, blue: 0.14))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let accent = WidgetPalette.color(fromHex: context.state.legColorHex)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.state.lineShortName)
                        .font(.caption.weight(.heavy))
                        .foregroundStyle(WidgetPalette.brandInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(WidgetPalette.brandYellow, in: Capsule())
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("Arr. \(context.state.arrivalTimeLabel)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.state.headline)
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                        ProgressView(value: max(0.05, min(1.0, context.state.progress)))
                            .tint(accent)
                        Text(context.state.subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            } compactLeading: {
                if context.state.isWalk {
                    Image(systemName: "figure.walk")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(WidgetPalette.brandYellow)
                } else {
                    Text(context.state.lineShortName)
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(WidgetPalette.brandYellow)
                        .lineLimit(1)
                }
            } compactTrailing: {
                Text(context.state.arrivalTimeLabel)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
            } minimal: {
                Image(systemName: context.state.isWalk ? "figure.walk" : "bus.fill")
                    .foregroundStyle(WidgetPalette.brandYellow)
            }
        }
    }
}

@main
public struct DeviatoWidgetBundle: WidgetBundle {
    public init() {}
    public var body: some Widget {
        DeviatoStopWidget()
        DeviatoGuidanceLiveActivity()
    }
}
#else
public enum DeviatoWidgetLinuxPlaceholder {}
#endif
