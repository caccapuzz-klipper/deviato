import Foundation

// MARK: - GTT Stop QR Code Parser (inspired by upstream `qr_fermata.dart`)

/// Extracts the GTT stop code (`palina`) from a QR code payload or pasted URL.
///
/// Supported formats:
/// - Official GTT palina QR URLs: `http(s)://www.gtt.to.it/cms/percorari/arrivi?palina=597`
///   (and any `*.gtt.to.it` URL carrying a `palina` query parameter).
/// - DeviaTo deep links: `deviato://stop?palina=597` or `deviato://stop?code=597`.
/// - Bare numeric stop codes (`1`–`6` digits, e.g. `40`, `597`, `3445`).
///
/// Unrelated QR codes (tickets, ads, random websites) return `nil`.
public enum GTTStopQRParser {
    public static func extractStopCode(from rawText: String) -> String? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if isValidStopCode(trimmed) {
            return trimmed
        }

        guard let components = URLComponents(string: trimmed) else {
            return nil
        }

        let scheme = components.scheme?.lowercased()
        let host = components.host?.lowercased() ?? ""

        if scheme == "deviato" && host == "stop" {
            let value = components.queryItems?.first(where: {
                let n = $0.name.lowercased()
                return n == "palina" || n == "code"
            })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value, isValidStopCode(value) {
                return value
            }
            return nil
        }

        if host == "gtt.to.it" || host.hasSuffix(".gtt.to.it") {
            let value = components.queryItems?.first(where: {
                $0.name.lowercased() == "palina"
            })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value, isValidStopCode(value) {
                return value
            }
            return nil
        }

        return nil
    }

    private static func isValidStopCode(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 6 else { return false }
        return s.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }
}

// MARK: - Stale Data Evaluator (inspired by upstream `dati_vecchi.dart`)

/// Evaluates whether the published GTT deviation dataset is stale using the
/// real day/night publishing cadence (2h threshold 07:00–23:00, 4h overnight).
public enum StaleDataEvaluator {
    public static func thresholdSeconds(at now: Date, calendar: Calendar = .current) -> TimeInterval {
        let hour = calendar.component(.hour, from: now)
        return (hour >= 7 && hour < 23) ? 2 * 3600 : 4 * 3600
    }

    public static func isStale(generatedAt: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        now.timeIntervalSince(generatedAt) > thresholdSeconds(at: now, calendar: calendar)
    }

    /// Formats a human-friendly Italian phrase such as:
    /// `dalle 14:20`, `da ieri alle 23:20`, `da lunedì alle 09:10`, `dal 20/10 alle 23:20`.
    public static func sinceLabel(
        generatedAt: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let hm = TimeFormatterUtil.hhmm(generatedAt, calendar: calendar)
        let startNow = calendar.startOfDay(for: now)
        let startGen = calendar.startOfDay(for: generatedAt)
        let days = calendar.dateComponents([.day], from: startGen, to: startNow).day ?? 0

        if days <= 0 {
            return "dalle \(hm)"
        }
        if days == 1 {
            return "da ieri alle \(hm)"
        }
        if days < 7 {
            let wd = calendar.component(.weekday, from: generatedAt)
            let weekdayName = italianWeekday(for: wd)
            return "da \(weekdayName) alle \(hm)"
        }
        let day = calendar.component(.day, from: generatedAt)
        let month = calendar.component(.month, from: generatedAt)
        return String(format: "dal %02d/%02d alle %@", day, month, hm)
    }

    private static func italianWeekday(for calendarWeekday: Int) -> String {
        switch calendarWeekday {
        case 1: return "domenica"
        case 2: return "lunedì"
        case 3: return "martedì"
        case 4: return "mercoledì"
        case 5: return "giovedì"
        case 6: return "venerdì"
        case 7: return "sabato"
        default: return ""
        }
    }
}

// MARK: - MIT Strike Notice (`scioperi.json`)

public struct StrikeNotice: Sendable, Codable, Identifiable, Equatable {
    public let id: String
    public let startDate: String // YYYY-MM-DD
    public let endDate: String   // YYYY-MM-DD
    public let unions: String
    public let sector: String
    public let category: String
    public let modality: String
    public let relevance: String
    public let region: String
    public let province: String
    public let notes: String?

    public init(
        startDate: String,
        endDate: String,
        unions: String,
        sector: String,
        category: String,
        modality: String = "",
        relevance: String = "",
        region: String = "",
        province: String = "",
        notes: String? = nil
    ) {
        self.id = "\(startDate)|\(endDate)|\(unions)|\(category)"
        self.startDate = startDate
        self.endDate = endDate
        self.unions = unions
        self.sector = sector
        self.category = category
        self.modality = modality
        self.relevance = relevance
        self.region = region
        self.province = province
        self.notes = notes
    }

    public func parsedStart(calendar: Calendar = .current) -> Date? {
        Self.parseYMD(startDate, calendar: calendar)
    }

    public func parsedEnd(calendar: Calendar = .current) -> Date? {
        Self.parseYMD(endDate, calendar: calendar)
    }

    public func isOngoing(on now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let s = parsedStart(calendar: calendar) else { return false }
        let e = parsedEnd(calendar: calendar) ?? s
        let today = calendar.startOfDay(for: now)
        return today >= s && today <= e
    }

    /// True if the strike is ongoing today or starts within the next `daysAhead` days.
    public func isUpcoming(on now: Date = Date(), daysAhead: Int = 7, calendar: Calendar = .current) -> Bool {
        guard let s = parsedStart(calendar: calendar) else { return false }
        let e = parsedEnd(calendar: calendar) ?? s
        let today = calendar.startOfDay(for: now)
        guard let horizon = calendar.date(byAdding: .day, value: daysAhead, to: today) else {
            return e >= today
        }
        return e >= today && s <= horizon
    }

    public var dateRangeLabel: String {
        let s = Self.formatShortDM(startDate)
        let e = Self.formatShortDM(endDate)
        if endDate.isEmpty || startDate == endDate {
            return s
        }
        return "\(s) – \(e)"
    }

    private static func parseYMD(_ raw: String, calendar: Calendar) -> Date? {
        let prefix = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(10))
        let parts = prefix.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: y, month: m, day: d))
    }

    private static func formatShortDM(_ ymd: String) -> String {
        let prefix = String(ymd.trimmingCharacters(in: .whitespacesAndNewlines).prefix(10))
        let parts = prefix.split(separator: "-")
        guard parts.count == 3 else { return ymd }
        return "\(parts[2])/\(parts[1])"
    }
}
