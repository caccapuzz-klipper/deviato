import Foundation

// MARK: - Geography

public struct GeoCoordinate: Sendable, Codable, Equatable, Hashable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public static let turinCenter = GeoCoordinate(
        latitude: GTTConfig.refLatitude,
        longitude: GTTConfig.refLongitude
    )

    public var isPlausibleInTurin: Bool {
        latitude >= GTTConfig.bboxMinLat &&
        latitude <= GTTConfig.bboxMaxLat &&
        longitude >= GTTConfig.bboxMinLon &&
        longitude <= GTTConfig.bboxMaxLon
    }

    /// Tighter Turin & first-belt metro area bounding box for filtering out-of-area search results (e.g. Poli RM).
    public var isInTurinSearchArea: Bool {
        latitude >= 44.85 && latitude <= 45.28 &&
        longitude >= 7.38 && longitude <= 7.98
    }

    /// Great-circle Haversine distance in meters.
    public func distance(to other: GeoCoordinate) -> Double {
        let earthRadius = 6_371_000.0
        let dLat = (other.latitude - latitude) * .pi / 180.0
        let dLon = (other.longitude - longitude) * .pi / 180.0
        let lat1 = latitude * .pi / 180.0
        let lat2 = other.latitude * .pi / 180.0
        let sinLat = sin(dLat / 2.0)
        let sinLon = sin(dLon / 2.0)
        let a = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLon * sinLon
        let c = 2.0 * atan2(sqrt(a), sqrt(max(0.0, 1.0 - a)))
        return earthRadius * c
    }
}

// MARK: - Route key normalization

public enum RouteKeyNormalizer {
    /// Normalizes GTT route codes (`"3U"` -> `"3"`, `"72U"` -> `"72"`),
    /// preserving codes like `"M1"`, `"10N"`, `"72B"`.
    public static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count >= 2, let last = trimmed.last, last == "U" || last == "S" || last == "E" else {
            return trimmed
        }
        let prefix = trimmed.dropLast()
        if prefix.allSatisfy(\.isNumber) {
            return String(prefix)
        }
        return trimmed
    }

    public static func matches(_ candidate: String, _ target: String) -> Bool {
        let c = candidate.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if c == t { return true }
        return normalize(c) == normalize(t)
    }

    /// Checks whether a live arrival direction string is compatible with an expected headsign.
    public static func isDirectionCompatible(arrivalDirection: String, expectedHeadsign: String?) -> Bool {
        guard let expected = expectedHeadsign?.trimmingCharacters(in: .whitespacesAndNewlines),
              !expected.isEmpty else {
            return true
        }
        let arrTokens = tokenize(arrivalDirection)
        let expTokens = tokenize(expected)
        if arrTokens.isEmpty || expTokens.isEmpty { return true }
        if !arrTokens.isDisjoint(with: expTokens) { return true }
        let arrLow = arrivalDirection.lowercased()
        let expLow = expected.lowercased()
        return arrLow.contains(expLow) || expLow.contains(arrLow)
    }

    private static let stopWords: Set<String> = [
        "via", "corso", "piazza", "largo", "strada", "capolinea", "cap", "stazione", "metro", "di", "del", "della", "dei", "da", "a", "al", "in", "verso", "p.za", "c.so",
    ]

    private static func tokenize(_ text: String) -> Set<String> {
        let cleaned = text.lowercased().map { ch -> Character in
            ch.isLetter || ch.isNumber ? ch : " "
        }
        let words = String(cleaned)
            .split(separator: " ")
            .map(String.init)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
        return Set(words)
    }
}

// MARK: - Transit models

public struct TransitLine: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let routeId: String
    public let shortName: String
    public let longName: String?
    public let colorHex: String?
    public let routeType: Int?
    public let sortOrder: Int?

    public var id: String { routeId }

    public init(
        routeId: String,
        shortName: String,
        longName: String? = nil,
        colorHex: String? = nil,
        routeType: Int? = nil,
        sortOrder: Int? = nil
    ) {
        self.routeId = routeId
        self.shortName = shortName
        self.longName = longName
        self.colorHex = colorHex
        self.routeType = routeType
        self.sortOrder = sortOrder
    }

    public var isMetro: Bool {
        routeType == 1 || shortName.uppercased() == "M1" || routeId.uppercased() == "M1"
    }

    public var isTram: Bool {
        routeType == 0
    }

    public var normalizedKey: String {
        RouteKeyNormalizer.normalize(shortName)
    }

    public var modeLabel: String {
        if isMetro { return "Metro" }
        if isTram { return "Tram" }
        return "Bus"
    }

    public static func compare(_ lhs: TransitLine, _ rhs: TransitLine) -> Bool {
        if let lo = lhs.sortOrder, let ro = rhs.sortOrder, lo != ro {
            return lo < ro
        }
        if lhs.isMetro != rhs.isMetro { return lhs.isMetro }
        return lhs.shortName.localizedStandardCompare(rhs.shortName) == .orderedAscending
    }
}

public struct TransitStop: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let code: String?
    public let name: String
    public let coordinate: GeoCoordinate

    public init(id: String, code: String? = nil, name: String, coordinate: GeoCoordinate) {
        self.id = id
        self.code = code
        self.name = name
        self.coordinate = coordinate
    }

    public var displayCode: String {
        if let code, !code.isEmpty { return code }
        return id
    }

    /// Removes redundant GTT prefixes like "Fermata 1732 - SACCARELLI" -> "Saccarelli" (or clean title).
    public var cleanName: String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading "Fermata <digits> - " or "Fermata <digits> "
        if s.lowercased().hasPrefix("fermata ") {
            let afterPrefix = s.dropFirst("fermata ".count)
            if let dashRange = afterPrefix.range(of: " - ") {
                s = String(afterPrefix[dashRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let spaceIdx = afterPrefix.firstIndex(of: " "),
                      afterPrefix[..<spaceIdx].allSatisfy(\.isNumber) {
                s = String(afterPrefix[afterPrefix.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // Convert ALL-CAPS GTT stop names into clean title case while preserving acronyms.
        if !s.isEmpty && s == s.uppercased() && s.rangeOfCharacter(from: .lowercaseLetters) == nil {
            s = s.localizedCapitalized
        }
        return s.isEmpty ? name : s
    }
}

public struct RoutePassage: Sendable, Codable, Equatable, Hashable {
    public let routeId: String
    public let directionId: Int

    public init(routeId: String, directionId: Int) {
        self.routeId = routeId
        self.directionId = directionId
    }
}

public struct SearchableStop: Sendable, Codable, Identifiable, Equatable {
    public let stop: TransitStop
    public let passages: [RoutePassage]

    public var id: String { stop.id }

    public init(stop: TransitStop, passages: [RoutePassage]) {
        self.stop = stop
        self.passages = passages
    }
}

public struct StopIndex: Sendable {
    public let feed: String?
    public let stops: [SearchableStop]
    public let headsigns: [String: [Int: String]]

    public init(feed: String? = nil, stops: [SearchableStop] = [], headsigns: [String: [Int: String]] = [:]) {
        self.feed = feed
        self.stops = stops
        self.headsigns = headsigns
    }

    public func search(query: String, near reference: GeoCoordinate = .turinCenter, limit: Int = 20) -> [SearchableStop] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return Array(stops.prefix(limit)) }

        var scored: [(item: SearchableStop, tier: Int, distance: Double)] = []
        scored.reserveCapacity(64)

        for item in stops {
            let code = (item.stop.code ?? "").lowercased()
            let clean = item.stop.cleanName.lowercased()
            let raw = item.stop.name.lowercased()
            let dist = reference.distance(to: item.stop.coordinate)
            let isUrban = GeoCoordinate.turinCenter.distance(to: item.stop.coordinate) <= 13_000.0

            let tier: Int?
            if code == q || item.stop.id.lowercased() == q {
                tier = 0
            } else if clean.hasPrefix(q) || code.hasPrefix(q) {
                tier = isUrban ? 1 : 3
            } else if clean.contains(q) || raw.contains(q) {
                tier = isUrban ? 2 : 4
            } else {
                tier = nil
            }
            if let tier {
                scored.append((item, tier, dist))
            }
        }

        scored.sort { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            return a.distance < b.distance
        }
        return Array(scored.prefix(limit).map(\.item))
    }
}

public struct RouteShape: Sendable, Codable, Identifiable, Equatable {
    public let shapeId: String
    public let routeId: String
    public let directionId: Int
    public let headsign: String
    public let tripCount: Int
    public let points: [GeoCoordinate]
    public let stops: [TransitStop]

    public var id: String { shapeId }

    public init(
        shapeId: String,
        routeId: String,
        directionId: Int,
        headsign: String,
        tripCount: Int,
        points: [GeoCoordinate],
        stops: [TransitStop]
    ) {
        self.shapeId = shapeId
        self.routeId = routeId
        self.directionId = directionId
        self.headsign = headsign
        self.tripCount = tripCount
        self.points = points
        self.stops = stops
    }
}

// MARK: - Deviations

public struct DeviationNotice: Sendable, Codable, Identifiable, Equatable {
    public let id: String
    public let source: String
    public let headline: String?
    public let text: String
    public let reason: String?
    public let effect: String?
    public let validFrom: Date?
    public let validUntil: Date?
    public let sourceURL: String?

    public init(
        id: String,
        source: String,
        headline: String? = nil,
        text: String,
        reason: String? = nil,
        effect: String? = nil,
        validFrom: Date? = nil,
        validUntil: Date? = nil,
        sourceURL: String? = nil
    ) {
        self.id = id
        self.source = source
        self.headline = headline
        self.text = text
        self.reason = reason
        self.effect = effect
        self.validFrom = validFrom
        self.validUntil = validUntil
        self.sourceURL = sourceURL
    }
}

public struct LineDeviationReport: Sendable, Codable, Identifiable, Equatable {
    public let shapeId: String
    public let confidence: String
    public let notice: DeviationNotice
    public let deviatedGeometry: [GeoCoordinate]?
    public let skippedStopIds: Set<String>

    public var id: String { "\(shapeId)|\(notice.id)" }

    public init(
        shapeId: String,
        confidence: String,
        notice: DeviationNotice,
        deviatedGeometry: [GeoCoordinate]? = nil,
        skippedStopIds: Set<String> = []
    ) {
        self.shapeId = shapeId
        self.confidence = confidence
        self.notice = notice
        self.deviatedGeometry = deviatedGeometry
        self.skippedStopIds = skippedStopIds
    }
}

public struct LineStatus: Sendable, Equatable {
    public let line: TransitLine
    public let shapes: [RouteShape]
    public let reports: [LineDeviationReport]
    public let checkedAt: Date

    public init(line: TransitLine, shapes: [RouteShape], reports: [LineDeviationReport], checkedAt: Date = Date()) {
        self.line = line
        self.shapes = shapes
        self.reports = reports
        self.checkedAt = checkedAt
    }

    public var hasActiveDeviation: Bool { !reports.isEmpty }

    public var allSkippedStopIds: Set<String> {
        reports.reduce(into: Set<String>()) { $0.formUnion($1.skippedStopIds) }
    }

    public func mainShape(directionId: Int) -> RouteShape? {
        shapes
            .filter { $0.directionId == directionId }
            .max(by: { $0.tripCount < $1.tripCount })
    }
}

public struct RouteDeviationSummary: Sendable, Codable, Equatable {
    public let routeId: String
    public let hasActiveDeviation: Bool
    public let suspendedStopIds: Set<String>
    public let skippedStopIds: Set<String>
    public let shortReason: String?

    public init(
        routeId: String,
        hasActiveDeviation: Bool,
        suspendedStopIds: Set<String> = [],
        skippedStopIds: Set<String> = [],
        shortReason: String? = nil
    ) {
        self.routeId = routeId
        self.hasActiveDeviation = hasActiveDeviation
        self.suspendedStopIds = suspendedStopIds
        self.skippedStopIds = skippedStopIds
        self.shortReason = shortReason
    }

    public func isStopBlocked(_ stopId: String) -> Bool {
        suspendedStopIds.contains(stopId) || skippedStopIds.contains(stopId)
    }
}

public struct NetworkDeviationsSummary: Sendable, Equatable {
    public let feed: String?
    public let generatedAt: Date
    public let byRoute: [String: RouteDeviationSummary]

    public init(feed: String? = nil, generatedAt: Date = Date(), byRoute: [String: RouteDeviationSummary] = [:]) {
        self.feed = feed
        self.generatedAt = generatedAt
        self.byRoute = byRoute
    }

    public func hasDeviation(routeId: String) -> Bool {
        byRoute[routeId]?.hasActiveDeviation ?? false
    }

    public func isStopBlocked(routeId: String, stopId: String) -> Bool {
        byRoute[routeId]?.isStopBlocked(stopId) ?? false
    }
}

// MARK: - Live vehicles & arrivals

public struct VehicleObservation: Sendable, Identifiable, Equatable {
    public let vehicleId: String
    public let routeId: String
    public let coordinate: GeoCoordinate
    public let seenAt: Date
    public let tripId: String?
    public let bearing: Double?

    public var id: String { vehicleId }

    public init(
        vehicleId: String,
        routeId: String,
        coordinate: GeoCoordinate,
        seenAt: Date,
        tripId: String? = nil,
        bearing: Double? = nil
    ) {
        self.vehicleId = vehicleId
        self.routeId = routeId
        self.coordinate = coordinate
        self.seenAt = seenAt
        self.tripId = tripId
        self.bearing = bearing
    }
}

public struct VehicleSnapshot: Sendable, Equatable {
    public let matching: [VehicleObservation]
    public let totalInFeed: Int

    public var feedIsOff: Bool { totalInFeed == 0 }

    public init(matching: [VehicleObservation], totalInFeed: Int) {
        self.matching = matching
        self.totalInFeed = totalInFeed
    }
}

public struct StopArrival: Sendable, Codable, Equatable, Hashable {
    /// Time in "HH:mm" format.
    public let orario: String
    /// True if estimated in real time via GPS; false if scheduled.
    public let isRealtime: Bool

    public init(orario: String, isRealtime: Bool) {
        self.orario = orario
        self.isRealtime = isRealtime
    }

    public func date(relativeTo reference: Date, calendar: Calendar = .current) -> Date? {
        let parts = orario.split(separator: ":")
        guard parts.count >= 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]) else {
            return nil
        }
        var comps = calendar.dateComponents([.year, .month, .day], from: reference)
        comps.hour = hour % 24
        comps.minute = minute
        comps.second = 0
        guard var target = calendar.date(from: comps) else { return nil }
        if hour >= 24 {
            target = calendar.date(byAdding: .day, value: hour / 24, to: target) ?? target
        } else if target < reference.addingTimeInterval(-2 * 3600) {
            target = calendar.date(byAdding: .day, value: 1, to: target) ?? target
        }
        return target
    }

    public func minutesFrom(_ reference: Date, calendar: Calendar = .current) -> Int? {
        guard let target = date(relativeTo: reference, calendar: calendar) else { return nil }
        return Int(floor(target.timeIntervalSince(reference) / 60.0))
    }

    public func etaLabel(from reference: Date, calendar: Calendar = .current) -> String {
        guard let mins = minutesFrom(reference, calendar: calendar) else { return orario }
        if mins <= 0 { return "Adesso" }
        if mins == 1 { return "1 min" }
        if mins <= 45 { return "\(mins) min" }
        return orario
    }
}

public struct LineArrivals: Sendable, Identifiable, Equatable {
    public let linea: String
    public let lineaAlias: String?
    public let direzione: String
    public let direzioneBreve: String?
    public let avviso: Bool
    public let passaggi: [StopArrival]

    public var id: String { "\(linea)|\(direzione)" }

    public init(
        linea: String,
        lineaAlias: String? = nil,
        direzione: String,
        direzioneBreve: String? = nil,
        avviso: Bool = false,
        passaggi: [StopArrival]
    ) {
        self.linea = linea
        self.lineaAlias = lineaAlias
        self.direzione = direzione
        self.direzioneBreve = direzioneBreve
        self.avviso = avviso
        self.passaggi = passaggi
    }

    public var nextArrival: StopArrival? { passaggi.first }
}

public struct StopArrivalsResponse: Sendable, Equatable {
    public let stopCode: String
    public let stopId: String?
    public let lines: [LineArrivals]
    public let fetchedAt: Date

    public init(stopCode: String, stopId: String? = nil, lines: [LineArrivals], fetchedAt: Date = Date()) {
        self.stopCode = stopCode
        self.stopId = stopId
        self.lines = lines
        self.fetchedAt = fetchedAt
    }
}

// MARK: - Trip Planning & Transfer Verification

public enum TransferStatus: String, Sendable, Codable, Equatable {
    /// Margin >= 3 minutes.
    case comfortable
    /// Tight connection (1–2 minutes).
    case tight
    /// Missed planned vehicle or no upcoming departures found.
    case missed
    /// Metro M1: scheduled only from static GTFS (no GPS realtime API).
    case scheduledOnly
}

public struct TransferConnectionCheck: Sendable, Equatable {
    public let transferStop: TransitStop
    public let lineName: String
    public let estimatedArrivalAtTransfer: Date
    public let matchedDeparture: Date?
    public let departureLabel: String?
    public let marginMinutes: Int?
    public let isRealtime: Bool
    public let status: TransferStatus
    public let checkedAt: Date

    public init(
        transferStop: TransitStop,
        lineName: String,
        estimatedArrivalAtTransfer: Date,
        matchedDeparture: Date? = nil,
        departureLabel: String? = nil,
        marginMinutes: Int? = nil,
        isRealtime: Bool = false,
        status: TransferStatus,
        checkedAt: Date = Date()
    ) {
        self.transferStop = transferStop
        self.lineName = lineName
        self.estimatedArrivalAtTransfer = estimatedArrivalAtTransfer
        self.matchedDeparture = matchedDeparture
        self.departureLabel = departureLabel
        self.marginMinutes = marginMinutes
        self.isRealtime = isRealtime
        self.status = status
        self.checkedAt = checkedAt
    }
}

public enum TripLegType: String, Sendable, Codable, Equatable {
    case walk
    case transit
}

public struct TripLeg: Sendable, Identifiable, Equatable {
    public let id: String
    public let type: TripLegType
    public let fromName: String
    public let toName: String
    public let fromStop: TransitStop?
    public let toStop: TransitStop?
    public let line: TransitLine?
    public let directionId: Int?
    public let headsign: String?
    public let points: [GeoCoordinate]
    public let distanceMeters: Double
    public let durationSeconds: Int
    public let waitSeconds: Int
    public let scheduledDeparture: Date?
    public let scheduledArrival: Date?
    public let departureTimeLabel: String?
    public let stopCount: Int
    public let isRealtime: Bool
    public let isMetroStatic: Bool
    public let hasDeviation: Bool
    public let hasSkippedStop: Bool
    public let deviationSummary: String?
    public let noUpcomingDeparture: Bool
    public let transferCheck: TransferConnectionCheck?

    public init(
        id: String = UUID().uuidString,
        type: TripLegType,
        fromName: String,
        toName: String,
        fromStop: TransitStop? = nil,
        toStop: TransitStop? = nil,
        line: TransitLine? = nil,
        directionId: Int? = nil,
        headsign: String? = nil,
        points: [GeoCoordinate],
        distanceMeters: Double,
        durationSeconds: Int,
        waitSeconds: Int = 0,
        scheduledDeparture: Date? = nil,
        scheduledArrival: Date? = nil,
        departureTimeLabel: String? = nil,
        stopCount: Int = 0,
        isRealtime: Bool = false,
        isMetroStatic: Bool = false,
        hasDeviation: Bool = false,
        hasSkippedStop: Bool = false,
        deviationSummary: String? = nil,
        noUpcomingDeparture: Bool = false,
        transferCheck: TransferConnectionCheck? = nil
    ) {
        self.id = id
        self.type = type
        self.fromName = fromName
        self.toName = toName
        self.fromStop = fromStop
        self.toStop = toStop
        self.line = line
        self.directionId = directionId
        self.headsign = headsign
        self.points = points
        self.distanceMeters = distanceMeters
        self.durationSeconds = durationSeconds
        self.waitSeconds = waitSeconds
        self.scheduledDeparture = scheduledDeparture
        self.scheduledArrival = scheduledArrival
        self.departureTimeLabel = departureTimeLabel
        self.stopCount = stopCount
        self.isRealtime = isRealtime
        self.isMetroStatic = isMetroStatic
        self.hasDeviation = hasDeviation
        self.hasSkippedStop = hasSkippedStop
        self.deviationSummary = deviationSummary
        self.noUpcomingDeparture = noUpcomingDeparture
        self.transferCheck = transferCheck
    }

    public var durationMinutes: Int {
        max(1, Int((Double(durationSeconds) / 60.0).rounded()))
    }

    /// Pure in-vehicle ride time excluding wait at stop.
    public var rideSeconds: Int {
        if let dep = scheduledDeparture, let arr = scheduledArrival, arr > dep {
            return Int(arr.timeIntervalSince(dep))
        }
        if durationSeconds > waitSeconds {
            return durationSeconds - waitSeconds
        }
        return max(180, Int((distanceMeters / 4.2).rounded()))
    }

    public func updating(
        points: [GeoCoordinate]? = nil,
        durationSeconds: Int? = nil,
        waitSeconds: Int? = nil,
        scheduledDeparture: Date? = nil,
        scheduledArrival: Date? = nil,
        departureTimeLabel: String? = nil,
        isRealtime: Bool? = nil,
        hasDeviation: Bool? = nil,
        hasSkippedStop: Bool? = nil,
        deviationSummary: String? = nil,
        noUpcomingDeparture: Bool? = nil,
        transferCheck: TransferConnectionCheck? = nil
    ) -> TripLeg {
        TripLeg(
            id: id,
            type: type,
            fromName: fromName,
            toName: toName,
            fromStop: fromStop,
            toStop: toStop,
            line: line,
            directionId: directionId,
            headsign: headsign,
            points: points ?? self.points,
            distanceMeters: distanceMeters,
            durationSeconds: durationSeconds ?? self.durationSeconds,
            waitSeconds: waitSeconds ?? self.waitSeconds,
            scheduledDeparture: scheduledDeparture ?? self.scheduledDeparture,
            scheduledArrival: scheduledArrival ?? self.scheduledArrival,
            departureTimeLabel: departureTimeLabel ?? self.departureTimeLabel,
            stopCount: stopCount,
            isRealtime: isRealtime ?? self.isRealtime,
            isMetroStatic: isMetroStatic,
            hasDeviation: hasDeviation ?? self.hasDeviation,
            hasSkippedStop: hasSkippedStop ?? self.hasSkippedStop,
            deviationSummary: deviationSummary ?? self.deviationSummary,
            noUpcomingDeparture: noUpcomingDeparture ?? self.noUpcomingDeparture,
            transferCheck: transferCheck ?? self.transferCheck
        )
    }
}

public struct TripOption: Sendable, Identifiable, Equatable {
    public let id: String
    public let legs: [TripLeg]
    public let totalDurationSeconds: Int
    public let totalWalkMeters: Double
    public let transfers: Int
    public let hasAnyDeviation: Bool
    public let hasSkippedStop: Bool
    public let scoreMinutes: Double
    public let departureTime: Date?
    public let arrivalTime: Date?

    public init(
        id: String,
        legs: [TripLeg],
        totalDurationSeconds: Int,
        totalWalkMeters: Double,
        transfers: Int,
        hasAnyDeviation: Bool = false,
        hasSkippedStop: Bool = false,
        scoreMinutes: Double,
        departureTime: Date? = nil,
        arrivalTime: Date? = nil
    ) {
        self.id = id
        self.legs = legs
        self.totalDurationSeconds = totalDurationSeconds
        self.totalWalkMeters = totalWalkMeters
        self.transfers = transfers
        self.hasAnyDeviation = hasAnyDeviation
        self.hasSkippedStop = hasSkippedStop
        self.scoreMinutes = scoreMinutes
        self.departureTime = departureTime
        self.arrivalTime = arrivalTime
    }

    public var totalMinutes: Int {
        max(1, Int((Double(totalDurationSeconds) / 60.0).rounded()))
    }

    public var transitLegs: [TripLeg] {
        legs.filter { $0.type == .transit }
    }

    public var routeSignature: String {
        transitLegs.map { $0.line?.normalizedKey ?? "" }.joined(separator: "→")
    }

    public var hasNoUpcomingFirstDeparture: Bool {
        transitLegs.first?.noUpcomingDeparture ?? false
    }
}

// MARK: - Persistence & WidgetKit Shared Schema

public struct SavedFavoriteStop: Sendable, Codable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let code: String?
    public let coordinate: GeoCoordinate
    public let lines: [String]

    public init(id: String, name: String, code: String? = nil, coordinate: GeoCoordinate, lines: [String] = []) {
        self.id = id
        self.name = name
        self.code = code
        self.coordinate = coordinate
        self.lines = lines
    }
}

public struct SavedPlace: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: String
    /// Custom label such as "Casa", "Lavoro", or place name.
    public let label: String
    /// Full address or stop subtitle.
    public let address: String?
    public let coordinate: GeoCoordinate
    /// SF Symbol name (e.g. "house.fill", "briefcase.fill", "mappin.circle.fill").
    public let icon: String
    public let stopCode: String?
    public let stopId: String?
    public let savedAt: Date

    public init(
        id: String = UUID().uuidString,
        label: String,
        address: String? = nil,
        coordinate: GeoCoordinate,
        icon: String = "mappin.circle.fill",
        stopCode: String? = nil,
        stopId: String? = nil,
        savedAt: Date = Date()
    ) {
        self.id = id
        self.label = label
        self.address = address
        self.coordinate = coordinate
        self.icon = icon
        self.stopCode = stopCode
        self.stopId = stopId
        self.savedAt = savedAt
    }
}

public struct SavedJourney: Sendable, Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let originName: String
    public let originCoordinate: GeoCoordinate
    public let destinationName: String
    public let destinationCoordinate: GeoCoordinate

    public init(
        id: String = UUID().uuidString,
        title: String,
        originName: String,
        originCoordinate: GeoCoordinate,
        destinationName: String,
        destinationCoordinate: GeoCoordinate
    ) {
        self.id = id
        self.title = title
        self.originName = originName
        self.originCoordinate = originCoordinate
        self.destinationName = destinationName
        self.destinationCoordinate = destinationCoordinate
    }
}

/// Exact payload schema shared with `DeviatoWidget.swift` (`deviato_favorite_stop_v1`).
public struct WidgetArrivalItem: Sendable, Codable, Equatable, Identifiable {
    public let line: String
    public let direction: String
    public let eta: String
    public let orario: String?
    public let isRealtime: Bool

    public var id: String { "\(line)|\(direction)|\(orario ?? eta)" }

    public init(line: String, direction: String, eta: String, orario: String? = nil, isRealtime: Bool) {
        self.line = line
        self.direction = direction
        self.eta = eta
        self.orario = orario
        self.isRealtime = isRealtime
    }
}

public struct WidgetStopPayload: Sendable, Codable, Equatable {
    public let id: String
    public let name: String
    public let code: String?
    public let lines: [String]?
    public let updatedAt: String?
    public let arrivals: [WidgetArrivalItem]

    public init(
        id: String,
        name: String,
        code: String?,
        lines: [String]?,
        updatedAt: String?,
        arrivals: [WidgetArrivalItem]
    ) {
        self.id = id
        self.name = name
        self.code = code
        self.lines = lines
        self.updatedAt = updatedAt
        self.arrivals = arrivals
    }
}

// MARK: - Formatting helpers

public enum TimeFormatterUtil {
    public static func hhmm(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let h = comps.hour ?? 0
        let m = comps.minute ?? 0
        return String(format: "%02d:%02d", h, m)
    }

    public static func formatMinutesOfDay(_ totalMinutes: Int) -> String {
        let wrapped = ((totalMinutes % 1440) + 1440) % 1440
        let h = wrapped / 60
        let m = wrapped % 60
        return String(format: "%02d:%02d", h, m)
    }

    public static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: value) { return d }
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        return basic.date(from: value)
    }
}
