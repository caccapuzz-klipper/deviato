import SwiftUI
import UIKit
import WidgetKit
#if canImport(AppIntents)
import AppIntents
#endif

private enum DeviatoShared {
  static let appGroupId = "group.it.caccapuzz.deviato"
  static let payloadKey = "deviato_favorite_stop_v1"
  static let transitGreen = Color(red: 2.0 / 255.0, green: 184.0 / 255.0, blue: 117.0 / 255.0)
}

struct WidgetArrivalItem: Codable, Hashable {
  let line: String
  let direction: String
  let eta: String
  let orario: String?
  let isRealtime: Bool
}

struct WidgetStopPayload: Codable {
  let id: String
  let name: String
  let code: String?
  let lines: [String]?
  let updatedAt: String?
  let arrivals: [WidgetArrivalItem]
}

struct DeviatoWidgetEntry: TimelineEntry {
  let date: Date
  let stop: WidgetStopPayload?
}

#if canImport(AppIntents)
@available(iOS 17.0, *)
struct RefreshStopIntent: AppIntent {
  static var title: LocalizedStringResource = "Aggiorna fermata"
  static var description = IntentDescription("Aggiorna gli arrivi GTT in tempo reale.")

  func perform() async throws -> some IntentResult {
    WidgetCenter.shared.reloadAllTimelines()
    return .result()
  }
}
#endif

struct DeviatoTimelineProvider: TimelineProvider {
  func placeholder(in context: Context) -> DeviatoWidgetEntry {
    DeviatoWidgetEntry(
      date: Date(),
      stop: WidgetStopPayload(
        id: "40",
        name: "Porta Nuova",
        code: "40",
        lines: ["4", "15"],
        updatedAt: nil,
        arrivals: [
          WidgetArrivalItem(line: "4", direction: "FALCHERA", eta: "3 min", orario: nil, isRealtime: true),
          WidgetArrivalItem(line: "15", direction: "SASSI", eta: "7 min", orario: nil, isRealtime: true),
        ]
      )
    )
  }

  func getSnapshot(in context: Context, completion: @escaping (DeviatoWidgetEntry) -> Void) {
    let cached = loadCachedStop()
    completion(DeviatoWidgetEntry(date: Date(), stop: cached ?? placeholder(in: context).stop))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<DeviatoWidgetEntry>) -> Void) {
    let cached = loadCachedStop()
    guard let stop = cached else {
      let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date()
      completion(Timeline(entries: [DeviatoWidgetEntry(date: Date(), stop: nil)], policy: .after(next)))
      return
    }

    let palina = (stop.code?.isEmpty == false ? stop.code : nil) ?? stop.id
    fetchLiveArrivals(palina: palina) { liveItems in
      let merged = WidgetStopPayload(
        id: stop.id,
        name: stop.name,
        code: stop.code,
        lines: stop.lines,
        updatedAt: ISO8601DateFormatter().string(from: Date()),
        arrivals: liveItems ?? stop.arrivals
      )
      if liveItems != nil {
        saveCachedStop(merged)
      }
      let next = Calendar.current.date(byAdding: .minute, value: 5, to: Date()) ?? Date()
      completion(Timeline(entries: [DeviatoWidgetEntry(date: Date(), stop: merged)], policy: .after(next)))
    }
  }

  private func loadCachedStop() -> WidgetStopPayload? {
    guard
      let defaults = UserDefaults(suiteName: DeviatoShared.appGroupId),
      let raw = defaults.string(forKey: DeviatoShared.payloadKey),
      let data = raw.data(using: .utf8)
    else {
      return nil
    }
    return try? JSONDecoder().decode(WidgetStopPayload.self, from: data)
  }

  private func saveCachedStop(_ payload: WidgetStopPayload) {
    guard
      let defaults = UserDefaults(suiteName: DeviatoShared.appGroupId),
      let data = try? JSONEncoder().encode(payload),
      let raw = String(data: data, encoding: .utf8)
    else {
      return
    }
    defaults.set(raw, forKey: DeviatoShared.payloadKey)
  }

  private func fetchLiveArrivals(palina: String, completion: @escaping ([WidgetArrivalItem]?) -> Void) {
    let encoded = palina.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? palina
    let urlString =
      "https://www.gtt.to.it/cms/index.php?option=com_gtt&task=palina.getTransitiOld&palina=\(encoded)&bacino=U&realtime=true&get_param=value"
    guard let url = URL(string: urlString) else {
      completion(nil)
      return
    }

    var request = URLRequest(url: url, timeoutInterval: 8)
    request.setValue("DeviaTo/2.0 (+https://github.com/TCdesign-dev/deviato)", forHTTPHeaderField: "User-Agent")

    URLSession.shared.dataTask(with: request) { data, _, _ in
      guard
        let data = data,
        let rawList = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
      else {
        completion(nil)
        return
      }

      var items: [WidgetArrivalItem] = []
      let now = Date()
      for entry in rawList {
        guard let line = (entry["Linea"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !line.isEmpty
        else { continue }

        let dir = ((entry["DirezioneBreve"] as? String) ?? (entry["Direzione"] as? String) ?? "")
          .trimmingCharacters(in: .whitespacesAndNewlines)

        let rt = (entry["PassaggiRT"] as? [String])?.first
        let pr = (entry["PassaggiPR"] as? [String])?.first
        let chosen = rt ?? pr
        guard let orario = chosen, !orario.isEmpty else { continue }

        let eta = formatEta(orario: orario, now: now)
        items.append(
          WidgetArrivalItem(
            line: line,
            direction: dir,
            eta: eta,
            orario: orario,
            isRealtime: rt != nil
          )
        )
        if items.count >= 4 { break }
      }
      completion(items)
    }.resume()
  }

  private func formatEta(orario: String, now: Date) -> String {
    let parts = orario.split(separator: ":")
    guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else {
      return orario
    }
    let cal = Calendar.current
    var comps = cal.dateComponents([.year, .month, .day], from: now)
    comps.hour = h
    comps.minute = m
    guard var arrival = cal.date(from: comps) else { return orario }
    if arrival < now.addingTimeInterval(-7200) {
      arrival = cal.date(byAdding: .day, value: 1, to: arrival) ?? arrival
    }
    let mins = Int(arrival.timeIntervalSince(now) / 60.0)
    if mins <= 0 { return "Adesso" }
    if mins <= 45 { return "\(mins) min" }
    return orario
  }
}

struct DeviatoWidgetView: View {
  let entry: DeviatoWidgetEntry
  @Environment(\.widgetFamily) private var family
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Group {
      if let stop = entry.stop {
        content(for: stop)
      } else {
        emptyState
      }
    }
    .widgetURL(deepLinkURL)
    .modifier(DeviatoWidgetBackground())
  }

  private var deepLinkURL: URL? {
    guard let stop = entry.stop else { return URL(string: "deviato://home") }
    var comps = URLComponents()
    comps.scheme = "deviato"
    comps.host = "stop"
    comps.queryItems = [
      URLQueryItem(name: "id", value: stop.id),
      URLQueryItem(name: "name", value: stop.name),
      ifLetCode(stop.code),
    ].compactMap { $0 }
    return comps.url
  }

  private func ifLetCode(_ code: String?) -> URLQueryItem? {
    guard let code = code, !code.isEmpty else { return nil }
    return URLQueryItem(name: "code", value: code)
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Image(systemName: "tram.fill")
          .foregroundStyle(DeviatoShared.transitGreen)
        Text("DeviaTo")
          .font(.caption.bold())
      }
      Spacer()
      Text("Scegli una fermata preferita nell'app")
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .padding(14)
  }

  @ViewBuilder
  private func content(for stop: WidgetStopPayload) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 6) {
        Circle()
          .fill(DeviatoShared.transitGreen)
          .frame(width: 8, height: 8)
        Text(stop.name)
          .font(.subheadline.bold())
          .lineLimit(1)
        Spacer()
        if let code = stop.code, !code.isEmpty {
          Text(code)
            .font(.caption2.monospacedDigit().bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.18), in: Capsule())
        }
        #if canImport(AppIntents)
        if #available(iOS 17.0, *) {
          Button(intent: RefreshStopIntent()) {
            Image(systemName: "arrow.clockwise")
              .font(.caption.bold())
              .symbolRenderingMode(.hierarchical)
              .foregroundStyle(DeviatoShared.transitGreen)
          }
          .buttonStyle(.plain)
        }
        #endif
      }

      if stop.arrivals.isEmpty {
        Spacer()
        Text("Nessun passaggio imminente")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
      } else {
        let limit = family == .systemSmall ? 2 : 3
        ForEach(Array(stop.arrivals.prefix(limit).enumerated()), id: \.offset) { _, item in
          HStack(spacing: 8) {
            Text(item.line)
              .font(.caption.bold())
              .foregroundStyle(.white)
              .padding(.horizontal, 7)
              .padding(.vertical, 3)
              .background(DeviatoShared.transitGreen, in: RoundedRectangle(cornerRadius: 6))

            if family != .systemSmall {
              Text(item.direction)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 3) {
              if item.isRealtime {
                LiveSignalIcon(isActive: item.isRealtime, reduceMotion: reduceMotion)
              }
              EtaNumericText(eta: item.eta, reduceMotion: reduceMotion)
            }
          }
        }
        Spacer(minLength: 0)
      }
    }
    .padding(14)
  }
}

private struct LiveSignalIcon: View {
  let isActive: Bool
  let reduceMotion: Bool

  var body: some View {
    let icon = Image(systemName: "dot.radiowaves.left.and.right")
      .font(.caption2)
      .symbolRenderingMode(.hierarchical)
      .foregroundStyle(DeviatoShared.transitGreen)
    if #available(iOS 17.0, *) {
      icon
        .symbolEffect(
          .variableColor.iterative.dimInactiveLayers,
          isActive: isActive && !reduceMotion
        )
        .symbolEffectsRemoved(reduceMotion)
    } else {
      icon
    }
  }
}

private struct EtaNumericText: View {
  let eta: String
  let reduceMotion: Bool

  var body: some View {
    let text = Text(eta)
      .font(.caption.monospacedDigit().bold())
    if #available(iOS 17.0, *) {
      text
        .contentTransition(.numericText(countsDown: true))
        .animation(reduceMotion ? .none : .snappy, value: eta)
    } else {
      text
    }
  }
}

private struct DeviatoWidgetBackground: ViewModifier {
  func body(content: Content) -> some View {
    if #available(iOS 17.0, *) {
      content.containerBackground(.fill.tertiary, for: .widget)
    } else {
      content.background(Color(.systemBackground))
    }
  }
}

struct DeviatoStopWidget: Widget {
  let kind: String = "DeviatoStopWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: DeviatoTimelineProvider()) { entry in
      DeviatoWidgetView(entry: entry)
    }
    .configurationDisplayName("Fermata Preferita GTT")
    .description("Mostra i prossimi passaggi in tempo reale della tua fermata.")
    .supportedFamilies([.systemSmall, .systemMedium])
    .contentMarginsDisabled()
  }
}

@main
struct DeviatoWidgetBundle: WidgetBundle {
  var body: some Widget {
    DeviatoStopWidget()
  }
}
