import Foundation

// MARK: - Service Calendar Mask

public enum ServiceDayMask {
    public static let weekday: Int = 1 << 0 // Mon–Fri
    public static let saturday: Int = 1 << 1
    public static let sunday: Int = 1 << 2 // Sun / Holidays
    public static let all: Int = weekday | saturday | sunday

    public static func forDate(_ date: Date, calendar: Calendar = .current) -> Int {
        let wd = calendar.component(.weekday, from: date)
        switch wd {
        case 7: return saturday
        case 1: return sunday
        default: return weekday
        }
    }
}

// MARK: - Compact Timetable Bundle (`orari.bin.gz`)

public struct TimetableStop: Sendable, Equatable {
    public let index: Int
    public let id: String
    public let code: String?
    public let name: String
    public let coordinate: GeoCoordinate
    public let isMetro: Bool

    public init(index: Int, id: String, code: String? = nil, name: String, coordinate: GeoCoordinate, isMetro: Bool = false) {
        self.index = index
        self.id = id
        self.code = code
        self.name = name
        self.coordinate = coordinate
        self.isMetro = isMetro
    }

    public func toTransitStop() -> TransitStop {
        TransitStop(id: id, code: code, name: name, coordinate: coordinate)
    }
}

public struct TimetableTrip: Sendable, Equatable {
    public let tripId: String
    public let serviceMask: Int
    public let departureMinutes: [Int]
    public let arrivalMinutes: [Int]
    /// Optional 14-day exact bitmask relative to `TimetableBundle.calendarStartDate` (bit `i` = day `+i`).
    public let dayBitmask: Int?

    public init(
        tripId: String,
        serviceMask: Int,
        departureMinutes: [Int],
        arrivalMinutes: [Int],
        dayBitmask: Int? = nil
    ) {
        self.tripId = tripId
        self.serviceMask = serviceMask
        self.departureMinutes = departureMinutes
        self.arrivalMinutes = arrivalMinutes
        self.dayBitmask = dayBitmask
    }

    public func runsOn(mask: Int) -> Bool {
        (serviceMask & mask) != 0
    }

    public func runsOn(
        date: Date,
        calendarStart: Date?,
        fallbackMask: Int,
        calendar: Calendar = .current
    ) -> Bool {
        if let dayBitmask, let calendarStart {
            let d = calendar.startOfDay(for: date)
            let start = calendar.startOfDay(for: calendarStart)
            if let offset = calendar.dateComponents([.day], from: start, to: d).day,
               offset >= 0 && offset < 14 {
                return (dayBitmask & (1 << offset)) != 0
            }
        }
        return runsOn(mask: fallbackMask)
    }
}

public struct TimetablePattern: Sendable, Equatable {
    public let patternId: String
    public let routeId: String
    public let shortName: String
    public let longName: String?
    public let colorHex: String?
    public let routeType: Int?
    public let directionId: Int
    public let headsign: String
    public let stopIndices: [Int]
    public let trips: [TimetableTrip]

    public var isMetro: Bool {
        routeType == 1 || shortName.uppercased() == "M1" || routeId.uppercased() == "M1"
    }

    public init(
        patternId: String,
        routeId: String,
        shortName: String,
        longName: String? = nil,
        colorHex: String? = nil,
        routeType: Int? = nil,
        directionId: Int,
        headsign: String,
        stopIndices: [Int],
        trips: [TimetableTrip]
    ) {
        self.patternId = patternId
        self.routeId = routeId
        self.shortName = shortName
        self.longName = longName
        self.colorHex = colorHex
        self.routeType = routeType
        self.directionId = directionId
        self.headsign = headsign
        self.stopIndices = stopIndices
        self.trips = trips
    }

    public func toTransitLine() -> TransitLine {
        TransitLine(
            routeId: routeId,
            shortName: shortName,
            longName: longName,
            colorHex: colorHex,
            routeType: routeType
        )
    }
}

public struct TimetableFootpath: Sendable, Equatable {
    public let toStopIndex: Int
    public let walkSeconds: Int
    public let distanceMeters: Double

    public init(toStopIndex: Int, walkSeconds: Int, distanceMeters: Double) {
        self.toStopIndex = toStopIndex
        self.walkSeconds = walkSeconds
        self.distanceMeters = distanceMeters
    }
}

public struct TimetableBundle: Sendable {
    public let feedVersion: String?
    public let generatedAt: Date
    public let calendarStartDate: Date?
    public let stops: [TimetableStop]
    public let patterns: [TimetablePattern]
    public let footpaths: [[TimetableFootpath]]
    public let stopIndexById: [String: Int]
    public let patternsByStop: [[(patternIdx: Int, stopPos: Int)]]
    public let rustHandle: RustTimetableHandle?

    public init(
        feedVersion: String? = nil,
        generatedAt: Date = Date(),
        calendarStartDate: Date? = nil,
        stops: [TimetableStop],
        patterns: [TimetablePattern],
        footpaths: [[TimetableFootpath]],
        rustHandle: RustTimetableHandle? = nil
    ) {
        self.feedVersion = feedVersion
        self.generatedAt = generatedAt
        self.calendarStartDate = calendarStartDate
        self.stops = stops
        self.patterns = patterns
        self.footpaths = footpaths
        self.rustHandle = rustHandle

        var idxMap: [String: Int] = [:]
        idxMap.reserveCapacity(stops.count)
        for s in stops { idxMap[s.id] = s.index }
        self.stopIndexById = idxMap

        var byStop = Array(repeating: [(patternIdx: Int, stopPos: Int)](), count: stops.count)
        for (pIdx, pattern) in patterns.enumerated() {
            for (pos, sIdx) in pattern.stopIndices.enumerated() where sIdx >= 0 && sIdx < stops.count {
                byStop[sIdx].append((patternIdx: pIdx, stopPos: pos))
            }
        }
        self.patternsByStop = byStop
    }

    /// Loads `orari.bin.gz` (compressed gzip or raw JSON) directly inside the native Rust CSR/SoA
    /// engine without allocating duplicate Swift/Objective-C `JSONSerialization` arrays in memory.
    public static func fromRawTimetableData(_ rawData: Data, calendar: Calendar = .current) -> TimetableBundle? {
        guard let handle = RustRaptorEngine.loadHandle(from: rawData) else {
            return nil
        }
        let calStart = parseYMD(handle.calendarStartYMD, calendar: calendar)
        return TimetableBundle(
            calendarStartDate: calStart,
            stops: [],
            patterns: [],
            footpaths: [],
            rustHandle: handle
        )
    }

    public static func fromJSONData(_ data: Data, calendar: Calendar = .current) throws -> TimetableBundle {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawStops = root["stops"] as? [[Any]],
              let rawPatterns = root["patterns"] as? [[String: Any]] else {
            throw DataRepositoryError.invalidJSON("orari.bin.gz")
        }

        let feed = root["feed"] as? String
        let gen = TimeFormatterUtil.parseISO8601(root["gen"] as? String) ?? Date()
        let calStart = parseYMD(root["calStart"] as? String, calendar: calendar)

        let stops: [TimetableStop] = rawStops.enumerated().compactMap { (index, row) in
            guard row.count >= 5,
                  let id = row[0] as? String,
                  let rawCode = row[1] as? String,
                  let name = row[2] as? String,
                  let lat = (row[3] as? NSNumber)?.doubleValue,
                  let lon = (row[4] as? NSNumber)?.doubleValue else {
                return nil
            }
            let isMetro = row.count > 5 && (row[5] as? NSNumber)?.intValue == 1
            return TimetableStop(
                index: index,
                id: id,
                code: rawCode.isEmpty ? nil : rawCode,
                name: name,
                coordinate: GeoCoordinate(latitude: lat, longitude: lon),
                isMetro: isMetro
            )
        }

        let patterns: [TimetablePattern] = rawPatterns.compactMap { j in
            guard let patternId = j["id"] as? String,
                  let routeId = j["r"] as? String,
                  let shortName = j["sn"] as? String,
                  let directionId = (j["d"] as? NSNumber)?.intValue,
                  let rawStopIndices = j["s"] as? [NSNumber],
                  let rawTrips = j["t"] as? [[Any]] else {
                return nil
            }
            let stopIndices = rawStopIndices.map(\.intValue)
            let trips: [TimetableTrip] = rawTrips.compactMap { row in
                guard row.count >= 5,
                      let tripId = row[0] as? String,
                      let mask = (row[1] as? NSNumber)?.intValue,
                      let baseDep = (row[2] as? NSNumber)?.intValue,
                      let arrDeltas = row[3] as? [NSNumber],
                      let depDeltas = row[4] as? [NSNumber] else {
                    return nil
                }
                let dayBits = row.count > 5 ? (row[5] as? NSNumber)?.intValue : nil
                var arr = Array(repeating: 0, count: arrDeltas.count)
                var dep = Array(repeating: 0, count: depDeltas.count)
                var prevA = baseDep
                var prevD = baseDep
                let count = min(arrDeltas.count, depDeltas.count)
                for i in 0..<count {
                    prevA += arrDeltas[i].intValue
                    prevD += depDeltas[i].intValue
                    arr[i] = prevA
                    dep[i] = prevD
                }
                return TimetableTrip(
                    tripId: tripId,
                    serviceMask: mask,
                    departureMinutes: dep,
                    arrivalMinutes: arr,
                    dayBitmask: dayBits
                )
            }

            return TimetablePattern(
                patternId: patternId,
                routeId: routeId,
                shortName: shortName,
                longName: j["ln"] as? String,
                colorHex: j["c"] as? String,
                routeType: (j["rt"] as? NSNumber)?.intValue,
                directionId: directionId,
                headsign: j["h"] as? String ?? "",
                stopIndices: stopIndices,
                trips: trips
            )
        }

        let rawFootpaths = (root["footpaths"] as? [[[NSNumber]]]) ?? []
        var footpaths: [[TimetableFootpath]] = []
        footpaths.reserveCapacity(stops.count)
        for i in 0..<stops.count {
            if i < rawFootpaths.count {
                let list = rawFootpaths[i].compactMap { row -> TimetableFootpath? in
                    guard row.count >= 3 else { return nil }
                    return TimetableFootpath(
                        toStopIndex: row[0].intValue,
                        walkSeconds: row[1].intValue,
                        distanceMeters: row[2].doubleValue
                    )
                }
                footpaths.append(list)
            } else {
                footpaths.append([])
            }
        }

        return TimetableBundle(
            feedVersion: feed,
            generatedAt: gen,
            calendarStartDate: calStart,
            stops: stops,
            patterns: patterns,
            footpaths: footpaths,
            rustHandle: RustRaptorEngine.loadHandle(from: data)
        )
    }

    private static func parseYMD(_ raw: String?, calendar: Calendar) -> Date? {
        guard let raw else { return nil }
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: y, month: m, day: d))
    }
}

// MARK: - Enhanced RAPTOR Router (Native Rust Engine via CRaptor C-ABI)

public struct RaptorRouter: Sendable {
    public init() {}

    public func plan(
        from origin: GeoCoordinate,
        originName: String = "Origine",
        to destination: GeoCoordinate,
        destinationName: String = "Destinazione",
        at departureDate: Date,
        timeMode: QueryTimeMode = .departNow,
        timetable: TimetableBundle,
        realtime: RealtimeDelayOverlay? = nil,
        deviations: NetworkDeviationsSummary? = nil,
        preferLessWalking: Bool = false,
        avoidDeviations: Bool = false,
        maxTransfers: Int = GTTConfig.maxTransfers,
        calendar: Calendar = .current
    ) -> [TripOption] {
        RustRaptorEngine.plan(
            from: origin,
            originName: originName,
            to: destination,
            destinationName: destinationName,
            at: departureDate,
            timeMode: timeMode,
            timetable: timetable,
            realtime: realtime,
            deviations: deviations,
            preferLessWalking: preferLessWalking,
            avoidDeviations: avoidDeviations,
            maxTransfers: maxTransfers,
            calendar: calendar
        )
    }

    /// Removes dominated duplicate itineraries that use the exact same sequence of lines.
    public func deduplicateAndSort(_ options: [TripOption]) -> [TripOption] {
        var bestBySig: [String: TripOption] = [:]
        for opt in options {
            let sig = opt.transitLegs.isEmpty ? "WALK_ONLY" : opt.routeSignature
            guard !sig.isEmpty else { continue }
            if let existing = bestBySig[sig] {
                if opt.scoreMinutes < existing.scoreMinutes {
                    bestBySig[sig] = opt
                }
            } else {
                bestBySig[sig] = opt
            }
        }
        return bestBySig.values.sorted { lhs, rhs in
            if lhs.scoreMinutes != rhs.scoreMinutes {
                return lhs.scoreMinutes < rhs.scoreMinutes
            }
            return lhs.totalDurationSeconds < rhs.totalDurationSeconds
        }
    }

    /// Removes strictly dominated itineraries (e.g. a slow 2-transfer route when a faster
    /// 0/1-transfer option exists with comparable or less walking).
    public func pruneDominatedOptions(_ options: [TripOption]) -> [TripOption] {
        let walkOnly = options.filter { $0.transitLegs.isEmpty }
        let transit = options.filter { !$0.transitLegs.isEmpty }
        guard transit.count > 1 else { return options }

        let filtered = transit.filter { candidate in
            let isDominated = transit.contains { other in
                guard other.id != candidate.id else { return false }
                guard !other.hasSkippedStop, !other.hasNoUpcomingFirstDeparture else { return false }
                if other.transfers < candidate.transfers &&
                   other.totalDurationSeconds <= candidate.totalDurationSeconds &&
                   other.totalWalkMeters <= candidate.totalWalkMeters + 50.0 &&
                   (!other.hasAnyDeviation || candidate.hasAnyDeviation) {
                    return true
                }
                if other.transfers <= candidate.transfers &&
                   other.totalDurationSeconds <= candidate.totalDurationSeconds - 180 &&
                   other.totalWalkMeters <= candidate.totalWalkMeters + 100.0 {
                    if other.transfers < candidate.transfers ||
                       other.totalDurationSeconds <= candidate.totalDurationSeconds - 480 {
                        return true
                    }
                }
                if candidate.transfers >= 2 && other.transfers <= 1 &&
                   other.totalDurationSeconds <= candidate.totalDurationSeconds - 240 &&
                   other.totalWalkMeters <= candidate.totalWalkMeters + 250.0 {
                    return true
                }
                return false
            }
            return !isDominated
        }

        let keptTransit = filtered.isEmpty ? [transit[0]] : filtered
        return (walkOnly + keptTransit).sorted { lhs, rhs in
            if lhs.scoreMinutes != rhs.scoreMinutes {
                return lhs.scoreMinutes < rhs.scoreMinutes
            }
            return lhs.totalDurationSeconds < rhs.totalDurationSeconds
        }
    }
}
