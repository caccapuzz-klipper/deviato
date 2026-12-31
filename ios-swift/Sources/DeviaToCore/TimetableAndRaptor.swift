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

    public init(
        feedVersion: String? = nil,
        generatedAt: Date = Date(),
        calendarStartDate: Date? = nil,
        stops: [TimetableStop],
        patterns: [TimetablePattern],
        footpaths: [[TimetableFootpath]]
    ) {
        self.feedVersion = feedVersion
        self.generatedAt = generatedAt
        self.calendarStartDate = calendarStartDate
        self.stops = stops
        self.patterns = patterns
        self.footpaths = footpaths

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
            footpaths: footpaths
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

// MARK: - Enhanced RAPTOR Router (Range sweep, seconds precision, GTFS-RT, arriveBy, corridor grouping)

public struct RaptorRouter: Sendable {
    public init() {}

    private struct Label: Sendable {
        let arrivalSec: Int
        let prevStopIdx: Int?
        let prevRound: Int
        let prevWasWalk: Bool
        let isWalk: Bool
        let patternIdx: Int?
        let tripIdx: Int?
        let boardStopPos: Int
        let alightStopPos: Int
        let walkMeters: Double
        let boardSec: Int
        let delaySec: Int?
        let isRealtime: Bool
    }

    private struct ScoredOption {
        let option: TripOption
        let departureSec: Int
        let arrivalSec: Int
    }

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
        let stopCount = timetable.stops.count
        guard stopCount > 0 else { return [] }

        let dayMask = ServiceDayMask.forDate(departureDate, calendar: calendar)
        let comps = calendar.dateComponents([.hour, .minute, .second], from: departureDate)
        let querySec = (comps.hour ?? 0) * 3600 + (comps.minute ?? 0) * 60 + (comps.second ?? 0)
        let startOfDay = calendar.startOfDay(for: departureDate)
        let walkRadius = preferLessWalking ? 450.0 : GTTConfig.defaultWalkRadiusMeters
        let metroRadius = preferLessWalking ? 550.0 : GTTConfig.metroWalkRadiusMeters
        let maxRounds = min(maxTransfers, GTTConfig.maxTransfers) + 1 // k=1..3 (0..2 transfers)

        var collected: [ScoredOption] = []

        // Direct walk-only option for short trips (<= 1800m straight-line).
        let directDist = origin.distance(to: destination)
        if directDist <= 1800.0 {
            let roadDist = directDist * GTTConfig.walkDetourFactor
            let walkSec = max(60, Int(ceil(roadDist / GTTConfig.walkingSpeedMetersPerSecond)))
            let walkWeight = preferLessWalking ? 35.0 : 140.0
            let walkScore = Double(walkSec) / 60.0 + roadDist / walkWeight
            let depSec = timeMode == .arriveBy ? max(0, querySec - walkSec) : querySec
            let arrSec = depSec + walkSec
            let walkLeg = TripLeg(
                type: .walk,
                fromName: originName,
                toName: destinationName,
                points: [origin, destination],
                distanceMeters: roadDist,
                durationSeconds: walkSec
            )
            collected.append(
                ScoredOption(
                    option: TripOption(
                        id: "walk-only-\(Int(roadDist))",
                        legs: [walkLeg],
                        totalDurationSeconds: walkSec,
                        totalWalkMeters: roadDist,
                        transfers: 0,
                        scoreMinutes: walkScore,
                        departureTime: startOfDay.addingTimeInterval(TimeInterval(depSec)),
                        arrivalTime: startOfDay.addingTimeInterval(TimeInterval(arrSec))
                    ),
                    departureSec: depSec,
                    arrivalSec: arrSec
                )
            )
        }

        // Nearby origin & destination stops (extended 1200m radius for Metro M1 + 90s access penalty).
        var originAccess: [(stopIdx: Int, walkMeters: Double, walkSec: Int)] = []
        var destEgress: [Int: (walkMeters: Double, walkSec: Int)] = [:]

        for stop in timetable.stops {
            let maxR = stop.isMetro ? metroRadius : walkRadius
            let dOrigin = origin.distance(to: stop.coordinate)
            if dOrigin <= maxR {
                let road = dOrigin < 15.0 ? dOrigin : dOrigin * GTTConfig.walkDetourFactor
                let baseSec = dOrigin < 15.0 ? 0 : max(30, Int(ceil(road / GTTConfig.walkingSpeedMetersPerSecond)))
                let metroPen = (stop.isMetro && dOrigin >= 15.0) ? GTTConfig.metroAccessPenaltySeconds : 0
                originAccess.append((stop.index, road, baseSec + metroPen))
            }
            let dDest = stop.coordinate.distance(to: destination)
            if dDest <= maxR {
                let road = dDest < 15.0 ? dDest : dDest * GTTConfig.walkDetourFactor
                let baseSec = dDest < 15.0 ? 0 : max(30, Int(ceil(road / GTTConfig.walkingSpeedMetersPerSecond)))
                let metroPen = (stop.isMetro && dDest >= 15.0) ? GTTConfig.metroAccessPenaltySeconds : 0
                destEgress[stop.index] = (road, baseSec + metroPen)
            }
        }

        // If no stops in radius, expand to 4 closest stops.
        if originAccess.isEmpty {
            let nearest = timetable.stops
                .map { ($0, origin.distance(to: $0.coordinate)) }
                .sorted { $0.1 < $1.1 }
                .prefix(4)
            for (stop, d) in nearest {
                let road = d * GTTConfig.walkDetourFactor
                let sec = max(30, Int(ceil(road / GTTConfig.walkingSpeedMetersPerSecond))) + (stop.isMetro ? GTTConfig.metroAccessPenaltySeconds : 0)
                originAccess.append((stop.index, road, sec))
            }
        }
        if destEgress.isEmpty {
            let nearest = timetable.stops
                .map { ($0, $0.coordinate.distance(to: destination)) }
                .sorted { $0.1 < $1.1 }
                .prefix(4)
            for (stop, d) in nearest {
                let road = d * GTTConfig.walkDetourFactor
                let sec = max(30, Int(ceil(road / GTTConfig.walkingSpeedMetersPerSecond))) + (stop.isMetro ? GTTConfig.metroAccessPenaltySeconds : 0)
                destEgress[stop.index] = (road, sec)
            }
        }

        guard !originAccess.isEmpty, !destEgress.isEmpty else {
            return deduplicateAndSort(collected.map(\.option))
        }

        // Dense range-RAPTOR departure sweep.
        let windowStarts: [Int]
        if timeMode == .arriveBy {
            var seen = Set<Int>()
            windowStarts = [-95, -75, -55, -40, -28, -18, -10]
                .map { max(0, querySec + $0 * 60) }
                .filter { seen.insert($0).inserted }
        } else {
            windowStarts = [0, 4, 9, 16, 25].map { querySec + $0 * 60 }
        }

        for winStartSec in windowStarts {
            let pass = runSingleWindow(
                originAccess: originAccess,
                destEgress: destEgress,
                origin: origin,
                originName: originName,
                destination: destination,
                destinationName: destinationName,
                startSec: winStartSec,
                queryBaseSec: querySec,
                timeMode: timeMode,
                serviceDate: departureDate,
                startOfDay: startOfDay,
                dayMask: dayMask,
                maxRounds: maxRounds,
                timetable: timetable,
                realtime: realtime,
                deviations: deviations,
                preferLessWalking: preferLessWalking,
                avoidDeviations: avoidDeviations,
                calendar: calendar
            )
            for item in pass {
                if timeMode == .arriveBy && item.arrivalSec > querySec {
                    continue
                }
                collected.append(item)
            }
        }

        // Midnight wraparound (00:00..02:00): also match GTFS trips from yesterday encoded >= 24:00 (1440+ min).
        if querySec < 2 * 3600, let yesterday = calendar.date(byAdding: .day, value: -1, to: departureDate) {
            let yesterdayMask = ServiceDayMask.forDate(yesterday, calendar: calendar)
            let yesterdayStartOfDay = calendar.startOfDay(for: yesterday)
            let yesterdayBaseSec = querySec + 24 * 3600
            let nightStarts: [Int] = timeMode == .arriveBy
                ? [-60, -40, -25, -12].map { yesterdayBaseSec + $0 * 60 }
                : [0, 6, 14].map { yesterdayBaseSec + $0 * 60 }

            for winStartSec in nightStarts {
                let pass = runSingleWindow(
                    originAccess: originAccess,
                    destEgress: destEgress,
                    origin: origin,
                    originName: originName,
                    destination: destination,
                    destinationName: destinationName,
                    startSec: winStartSec,
                    queryBaseSec: yesterdayBaseSec,
                    timeMode: timeMode,
                    serviceDate: yesterday,
                    startOfDay: yesterdayStartOfDay,
                    dayMask: yesterdayMask,
                    maxRounds: maxRounds,
                    timetable: timetable,
                    realtime: realtime,
                    deviations: deviations,
                    preferLessWalking: preferLessWalking,
                    avoidDeviations: avoidDeviations,
                    calendar: calendar
                )
                for item in pass {
                    if timeMode == .arriveBy && item.arrivalSec > yesterdayBaseSec {
                        continue
                    }
                    collected.append(item)
                }
            }
        }

        let grouped = groupEquivalentOptions(collected)
        return pruneDominatedOptions(deduplicateAndSort(grouped.map(\.option)))
    }

    private func runSingleWindow(
        originAccess: [(stopIdx: Int, walkMeters: Double, walkSec: Int)],
        destEgress: [Int: (walkMeters: Double, walkSec: Int)],
        origin: GeoCoordinate,
        originName: String,
        destination: GeoCoordinate,
        destinationName: String,
        startSec: Int,
        queryBaseSec: Int,
        timeMode: QueryTimeMode,
        serviceDate: Date,
        startOfDay: Date,
        dayMask: Int,
        maxRounds: Int,
        timetable: TimetableBundle,
        realtime: RealtimeDelayOverlay?,
        deviations: NetworkDeviationsSummary?,
        preferLessWalking: Bool,
        avoidDeviations: Bool,
        calendar: Calendar
    ) -> [ScoredOption] {
        let stopCount = timetable.stops.count
        let inf = Int.max / 4
        var bestTransitArrival = Array(repeating: inf, count: stopCount)
        var earliestAnyArrival = Array(repeating: inf, count: stopCount)
        var roundTransitArrival = Array(repeating: Array(repeating: inf, count: stopCount), count: maxRounds + 1)
        var roundWalkArrival = Array(repeating: Array(repeating: inf, count: stopCount), count: maxRounds + 1)
        var transitLabels: [[Label?]] = Array(repeating: Array(repeating: nil, count: stopCount), count: maxRounds + 1)
        var walkLabels: [[Label?]] = Array(repeating: Array(repeating: nil, count: stopCount), count: maxRounds + 1)
        var markedStops = Set<Int>()

        for access in originAccess {
            let arr = startSec + access.walkSec
            if arr < roundWalkArrival[0][access.stopIdx] {
                roundWalkArrival[0][access.stopIdx] = arr
                earliestAnyArrival[access.stopIdx] = min(earliestAnyArrival[access.stopIdx], arr)
                walkLabels[0][access.stopIdx] = Label(
                    arrivalSec: arr,
                    prevStopIdx: nil,
                    prevRound: 0,
                    prevWasWalk: false,
                    isWalk: true,
                    patternIdx: nil,
                    tripIdx: nil,
                    boardStopPos: 0,
                    alightStopPos: 0,
                    walkMeters: access.walkMeters,
                    boardSec: startSec,
                    delaySec: nil,
                    isRealtime: false
                )
                markedStops.insert(access.stopIdx)
            }
        }

        var collectedOptions: [ScoredOption] = []
        let minTransferSec = GTTConfig.minTransferMinutes * 60
        let destSlackSec = avoidDeviations ? 900 : 600

        for k in 1...maxRounds {
            var queue: [Int: Int] = [:] // patternIdx -> earliest stopPos
            for stopIdx in markedStops {
                for entry in timetable.patternsByStop[stopIdx] {
                    if let existing = queue[entry.patternIdx] {
                        if entry.stopPos < existing {
                            queue[entry.patternIdx] = entry.stopPos
                        }
                    } else {
                        queue[entry.patternIdx] = entry.stopPos
                    }
                }
            }
            markedStops.removeAll()
            var destCandidates: [(stopIdx: Int, label: Label)] = []

            for (pIdx, startPos) in queue.sorted(by: { $0.key < $1.key }) {
                let pattern = timetable.patterns[pIdx]
                var activeTripIdx: Int?
                var activeBoardPos = 0
                var activeBoardSec = 0
                var activeBoardDelaySec: Int?
                var activeBoardIsRt = false
                var activeBoardPrevWasWalk = false

                for pos in startPos..<pattern.stopIndices.count {
                    let sIdx = pattern.stopIndices[pos]
                    if sIdx < 0 || sIdx >= stopCount { continue }

                    let stopId = timetable.stops[sIdx].id
                    let stopBlocked = deviations?.isStopBlocked(routeId: pattern.routeId, stopId: stopId) ?? false

                    // 1. Alight from active trip:
                    //    - For destination stops, capture every pattern arriving within destSlackSec
                    //      so corridor siblings (59 / 59/) and non-deviated alternatives survive.
                    //    - For RAPTOR state propagation, keep standard earliest-arrival pruning.
                    if let tIdx = activeTripIdx, !stopBlocked, pos > activeBoardPos {
                        let trip = pattern.trips[tIdx]
                        let stopSkipped = realtime?.isStopSkipped(pattern: pattern, trip: trip, stopId: stopId) ?? false
                        if !stopSkipped && pos < trip.arrivalMinutes.count {
                            let delay = realtime?.delaySeconds(for: pattern, trip: trip, stopId: stopId)
                            let arrSec = trip.arrivalMinutes[pos] * 60 + (delay ?? 0)
                            if arrSec >= activeBoardSec {
                                let label = Label(
                                    arrivalSec: arrSec,
                                    prevStopIdx: pattern.stopIndices[activeBoardPos],
                                    prevRound: k - 1,
                                    prevWasWalk: activeBoardPrevWasWalk,
                                    isWalk: false,
                                    patternIdx: pIdx,
                                    tripIdx: tIdx,
                                    boardStopPos: activeBoardPos,
                                    alightStopPos: pos,
                                    walkMeters: 0,
                                    boardSec: activeBoardSec,
                                    delaySec: activeBoardDelaySec ?? delay,
                                    isRealtime: !pattern.isMetro && (activeBoardIsRt || delay != nil)
                                )
                                if destEgress[sIdx] != nil && arrSec <= bestTransitArrival[sIdx] + destSlackSec {
                                    destCandidates.append((stopIdx: sIdx, label: label))
                                }
                                if arrSec < roundTransitArrival[k][sIdx] && arrSec < bestTransitArrival[sIdx] {
                                    roundTransitArrival[k][sIdx] = arrSec
                                    bestTransitArrival[sIdx] = arrSec
                                    if arrSec < earliestAnyArrival[sIdx] {
                                        earliestAnyArrival[sIdx] = arrSec
                                    }
                                    transitLabels[k][sIdx] = label
                                    markedStops.insert(sIdx)
                                }
                            }
                        }
                    }

                    // 2. Try boarding an earlier/new trip at this stop from round k-1.
                    if !stopBlocked {
                        var candidateSec = inf
                        var candidateFromWalk = false
                        if let prevTransit = transitLabels[k - 1][sIdx] {
                            let buffer = k > 1 ? minTransferSec : 0
                            candidateSec = prevTransit.arrivalSec + buffer
                            candidateFromWalk = false
                        }
                        if let prevWalk = walkLabels[k - 1][sIdx] {
                            if prevWalk.arrivalSec < candidateSec {
                                candidateSec = prevWalk.arrivalSec
                                candidateFromWalk = true
                            }
                        }
                        if candidateSec < inf,
                           let found = findEarliestTrip(
                               in: pattern,
                               stopPos: pos,
                               stopId: stopId,
                               earliestSec: candidateSec,
                               serviceDate: serviceDate,
                               calendarStart: timetable.calendarStartDate,
                               dayMask: dayMask,
                               realtime: realtime,
                               calendar: calendar
                           ) {
                            var isEarlier = activeTripIdx == nil
                            if let curIdx = activeTripIdx {
                                let curTrip = pattern.trips[curIdx]
                                let curDelay = realtime?.delaySeconds(for: pattern, trip: curTrip, stopId: stopId)
                                let curDepAtPos = curTrip.departureMinutes[pos] * 60 + (curDelay ?? 0)
                                isEarlier = found.effectiveDepSec < curDepAtPos
                            }
                            if isEarlier {
                                activeTripIdx = found.tripIdx
                                activeBoardPos = pos
                                activeBoardSec = found.effectiveDepSec
                                activeBoardDelaySec = found.delaySec
                                activeBoardIsRt = !pattern.isMetro && found.delaySec != nil
                                activeBoardPrevWasWalk = candidateFromWalk
                            }
                        }
                    }
                }
            }

            // Capture all destination candidates reached in round k before expanding footpaths.
            for cand in destCandidates {
                guard let egress = destEgress[cand.stopIdx] else { continue }
                if let option = reconstructOption(
                    finalLabel: cand.label,
                    destStopIdx: cand.stopIdx,
                    egress: egress,
                    origin: origin,
                    originName: originName,
                    destination: destination,
                    destinationName: destinationName,
                    startSec: startSec,
                    queryBaseSec: queryBaseSec,
                    timeMode: timeMode,
                    serviceDate: serviceDate,
                    startOfDay: startOfDay,
                    dayMask: dayMask,
                    transitLabels: transitLabels,
                    walkLabels: walkLabels,
                    timetable: timetable,
                    deviations: deviations,
                    preferLessWalking: preferLessWalking,
                    avoidDeviations: avoidDeviations,
                    calendar: calendar
                ) {
                    collectedOptions.append(option)
                }
            }

            // Expand footpaths between stops for transfers in the next round.
            // Separate walkLabels[k] from transitLabels[k] so 2-transfer chains stay intact
            // and footpaths never chain walk -> walk (A -> B -> C).
            if k < maxRounds {
                let maxTransferWalkMeters = preferLessWalking ? 250.0 : GTTConfig.transferWalkRadiusMeters
                let transitMarked = markedStops.sorted()
                for sIdx in transitMarked {
                    guard let baseLabel = transitLabels[k][sIdx] else { continue }
                    for fp in timetable.footpaths[sIdx] {
                        guard fp.distanceMeters <= maxTransferWalkMeters else { continue }
                        let arr = baseLabel.arrivalSec + max(30, fp.walkSeconds)
                        if arr < roundWalkArrival[k][fp.toStopIndex] &&
                           arr < earliestAnyArrival[fp.toStopIndex] &&
                           arr < bestTransitArrival[fp.toStopIndex] {
                            roundWalkArrival[k][fp.toStopIndex] = arr
                            earliestAnyArrival[fp.toStopIndex] = arr
                            walkLabels[k][fp.toStopIndex] = Label(
                                arrivalSec: arr,
                                prevStopIdx: sIdx,
                                prevRound: k,
                                prevWasWalk: false,
                                isWalk: true,
                                patternIdx: nil,
                                tripIdx: nil,
                                boardStopPos: 0,
                                alightStopPos: 0,
                                walkMeters: fp.distanceMeters,
                                boardSec: baseLabel.arrivalSec,
                                delaySec: nil,
                                isRealtime: false
                            )
                            markedStops.insert(fp.toStopIndex)
                        }
                    }
                }
            }
        }

        return collectedOptions
    }

    private func findEarliestTrip(
        in pattern: TimetablePattern,
        stopPos: Int,
        stopId: String,
        earliestSec: Int,
        serviceDate: Date,
        calendarStart: Date?,
        dayMask: Int,
        realtime: RealtimeDelayOverlay?,
        calendar: Calendar
    ) -> (tripIdx: Int, effectiveDepSec: Int, delaySec: Int?)? {
        let trips = pattern.trips
        guard !trips.isEmpty else { return nil }
        let maxDepSec = earliestSec + 120 * 60

        // Binary search on larger sorted patterns with a -600s margin for early RT vehicles.
        var startIndex = 0
        if trips.count > 8,
           stopPos < trips.first!.departureMinutes.count,
           stopPos < trips.last!.departureMinutes.count,
           trips.first!.departureMinutes[stopPos] <= trips.last!.departureMinutes[stopPos] {
            let minSchedSec = earliestSec - 600
            var lo = 0
            var hi = trips.count - 1
            startIndex = trips.count
            while lo <= hi {
                let mid = (lo + hi) >> 1
                if stopPos < trips[mid].departureMinutes.count &&
                   trips[mid].departureMinutes[stopPos] * 60 >= minSchedSec {
                    startIndex = mid
                    hi = mid - 1
                } else {
                    lo = mid + 1
                }
            }
        }

        var bestIdx: Int?
        var bestDepSec = Int.max
        var bestDelaySec: Int?

        for idx in startIndex..<trips.count {
            let trip = trips[idx]
            guard stopPos < trip.departureMinutes.count,
                  trip.runsOn(date: serviceDate, calendarStart: calendarStart, fallbackMask: dayMask, calendar: calendar) else {
                continue
            }
            if let realtime {
                if realtime.isCancelled(pattern: pattern, trip: trip) { continue }
                if realtime.isStopSkipped(pattern: pattern, trip: trip, stopId: stopId) { continue }
            }
            let schedSec = trip.departureMinutes[stopPos] * 60
            // Stop scanning sorted schedules far beyond the search horizon.
            if startIndex > 0 && schedSec > maxDepSec + 600 {
                break
            }
            let delay = realtime?.delaySeconds(for: pattern, trip: trip, stopId: stopId)
            let effDep = schedSec + (delay ?? 0)
            if effDep >= earliestSec && effDep <= maxDepSec && effDep < bestDepSec {
                bestDepSec = effDep
                bestIdx = idx
                bestDelaySec = delay
            }
        }

        guard let bestIdx else { return nil }
        return (bestIdx, bestDepSec, bestDelaySec)
    }

    private func scheduledUpcomingDepartures(
        for pattern: TimetablePattern,
        boardStopIdx: Int,
        selectedMinute: Int,
        serviceDate: Date,
        startOfDay: Date,
        dayMask: Int,
        timetable: TimetableBundle,
        calendar: Calendar
    ) -> [UpcomingDeparture] {
        var minutesSet = Set<Int>()
        for entry in timetable.patternsByStop[boardStopIdx] {
            let candidate = timetable.patterns[entry.patternIdx]
            guard candidate.routeId == pattern.routeId && candidate.directionId == pattern.directionId else { continue }
            let pos = entry.stopPos
            for trip in candidate.trips where pos < trip.departureMinutes.count &&
                trip.runsOn(date: serviceDate, calendarStart: timetable.calendarStartDate, fallbackMask: dayMask, calendar: calendar) {
                let m = trip.departureMinutes[pos]
                if m >= selectedMinute && m <= selectedMinute + 120 {
                    minutesSet.insert(m)
                }
            }
        }
        minutesSet.insert(selectedMinute)
        return minutesSet.sorted().prefix(5).map { m in
            UpcomingDeparture(
                timeLabel: TimeFormatterUtil.formatMinutesOfDay(m),
                departureDate: startOfDay.addingTimeInterval(TimeInterval(m * 60)),
                isRealtime: false,
                isSelected: m == selectedMinute
            )
        }
    }

    private func reconstructOption(
        finalLabel: Label,
        destStopIdx: Int,
        egress: (walkMeters: Double, walkSec: Int),
        origin: GeoCoordinate,
        originName: String,
        destination: GeoCoordinate,
        destinationName: String,
        startSec: Int,
        queryBaseSec: Int,
        timeMode: QueryTimeMode,
        serviceDate: Date,
        startOfDay: Date,
        dayMask: Int,
        transitLabels: [[Label?]],
        walkLabels: [[Label?]],
        timetable: TimetableBundle,
        deviations: NetworkDeviationsSummary?,
        preferLessWalking: Bool,
        avoidDeviations: Bool,
        calendar: Calendar
    ) -> ScoredOption? {
        var chain: [(stopIdx: Int, label: Label)] = [(stopIdx: destStopIdx, label: finalLabel)]
        var curRound = finalLabel.prevRound
        var curStop: Int? = finalLabel.prevStopIdx
        var curIsWalk = finalLabel.prevWasWalk
        var safety = 0

        while let sIdx = curStop, safety < 16 {
            safety += 1
            guard let lbl = curIsWalk ? walkLabels[curRound][sIdx] : transitLabels[curRound][sIdx] else { break }
            chain.append((stopIdx: sIdx, label: lbl))
            if lbl.prevStopIdx == nil { break }
            curStop = lbl.prevStopIdx
            curRound = lbl.prevRound
            curIsWalk = lbl.prevWasWalk
        }
        chain.reverse()
        guard !chain.isEmpty else { return nil }

        // Tighten departure time so user doesn't leave earlier than needed for the first transit leg.
        let initialWalkSec = chain.first?.label.isWalk == true
            ? max(0, (chain.first!.label.arrivalSec - chain.first!.label.boardSec))
            : 0
        let firstTransitBoardSec = chain.first(where: { !$0.label.isWalk })?.label.boardSec ?? startSec
        let effectiveStartSec = max(startSec, firstTransitBoardSec - initialWalkSec)

        var legs: [TripLeg] = []
        var totalWalk = 0.0
        var hasDeviation = false
        var prevSec = effectiveStartSec

        for (i, item) in chain.enumerated() {
            let stop = timetable.stops[item.stopIdx]
            let lbl = item.label
            if lbl.isWalk {
                let fromCoord = i == 0 ? origin : timetable.stops[lbl.prevStopIdx ?? item.stopIdx].coordinate
                let fromLabel = i == 0 ? originName : timetable.stops[lbl.prevStopIdx ?? item.stopIdx].name
                let walkSec = max(30, lbl.arrivalSec - lbl.boardSec)
                if lbl.walkMeters >= 20 {
                    totalWalk += lbl.walkMeters
                    legs.append(
                        TripLeg(
                            type: .walk,
                            fromName: fromLabel,
                            toName: stop.name,
                            fromStop: i == 0 ? nil : timetable.stops[lbl.prevStopIdx ?? item.stopIdx].toTransitStop(),
                            toStop: stop.toTransitStop(),
                            points: [fromCoord, stop.coordinate],
                            distanceMeters: lbl.walkMeters,
                            durationSeconds: walkSec
                        )
                    )
                }
                prevSec = i == 0 ? effectiveStartSec + walkSec : lbl.arrivalSec
            } else if let pIdx = lbl.patternIdx, let tIdx = lbl.tripIdx {
                let pattern = timetable.patterns[pIdx]
                let trip = pattern.trips[tIdx]
                let boardStopIdx = pattern.stopIndices[lbl.boardStopPos]
                let boardStop = timetable.stops[boardStopIdx].toTransitStop()
                let alightStop = stop.toTransitStop()
                let depSec = lbl.boardSec
                let arrSec = lbl.arrivalSec
                let waitSec = max(0, depSec - prevSec)
                let rideSec = max(60, arrSec - depSec)
                let totalLegSec = waitSec + rideSec

                let depDate = startOfDay.addingTimeInterval(TimeInterval(depSec))
                let arrDate = startOfDay.addingTimeInterval(TimeInterval(arrSec))
                let line = pattern.toTransitLine()
                let devSummary = deviations?.byRoute[pattern.routeId]
                let legDev = devSummary?.hasActiveDeviation ?? false
                if legDev { hasDeviation = true }

                let depMin = depSec / 60
                let upcoming = scheduledUpcomingDepartures(
                    for: pattern,
                    boardStopIdx: boardStopIdx,
                    selectedMinute: depMin,
                    serviceDate: serviceDate,
                    startOfDay: startOfDay,
                    dayMask: dayMask,
                    timetable: timetable,
                    calendar: calendar
                )

                let dist = boardStop.coordinate.distance(to: alightStop.coordinate)
                legs.append(
                    TripLeg(
                        type: .transit,
                        fromName: boardStop.name,
                        toName: alightStop.name,
                        fromStop: boardStop,
                        toStop: alightStop,
                        line: line,
                        alternativeLines: [line],
                        directionId: pattern.directionId,
                        headsign: pattern.headsign.isEmpty ? nil : pattern.headsign,
                        points: [boardStop.coordinate, alightStop.coordinate],
                        distanceMeters: max(100.0, dist),
                        durationSeconds: totalLegSec,
                        waitSeconds: waitSec,
                        scheduledDeparture: depDate,
                        scheduledArrival: arrDate,
                        departureTimeLabel: TimeFormatterUtil.formatMinutesOfDay(depMin),
                        stopCount: max(1, lbl.alightStopPos - lbl.boardStopPos),
                        isRealtime: lbl.isRealtime,
                        realtimeDelaySeconds: lbl.delaySec,
                        isMetroStatic: pattern.isMetro,
                        hasDeviation: legDev,
                        deviationSummary: devSummary?.shortReason,
                        upcomingDepartures: upcoming
                    )
                )
                prevSec = arrSec
                _ = trip
            }
        }

        // Final walk leg to destination.
        let destStop = timetable.stops[destStopIdx]
        var finalArrSec = prevSec
        if egress.walkMeters >= 20 {
            totalWalk += egress.walkMeters
            legs.append(
                TripLeg(
                    type: .walk,
                    fromName: destStop.name,
                    toName: destinationName,
                    fromStop: destStop.toTransitStop(),
                    points: [destStop.coordinate, destination],
                    distanceMeters: egress.walkMeters,
                    durationSeconds: max(30, egress.walkSec)
                )
            )
            finalArrSec += max(30, egress.walkSec)
        } else if egress.walkSec > 0 {
            finalArrSec += egress.walkSec
        }

        let transitCount = legs.filter { $0.type == .transit }.count
        guard transitCount > 0 else { return nil }
        let transfers = max(0, transitCount - 1)
        let totalSec = max(60, finalArrSec - effectiveStartSec)
        let walkWeight = preferLessWalking ? 35.0 : 140.0
        var devPenalty = 0.0
        if hasDeviation {
            devPenalty = avoidDeviations
                ? GTTConfig.avoidDeviationsPenaltyMinutes
                : GTTConfig.deviationBasePenaltyMinutes
        }

        let score: Double
        if timeMode == .arriveBy {
            // In "Arriva entro", prefer trips that arrive close to the deadline (departing later).
            let earlyBufferMin = Double(max(0, queryBaseSec - finalArrSec)) / 60.0
            score = Double(totalSec) / 60.0
                + Double(transfers) * 4.0
                + totalWalk / walkWeight
                + devPenalty
                + earlyBufferMin * 0.35
        } else {
            let waitFromQueryMin = Double(max(0, effectiveStartSec - queryBaseSec)) / 60.0
            score = Double(totalSec) / 60.0
                + waitFromQueryMin * 0.45
                + Double(transfers) * 4.0
                + totalWalk / walkWeight
                + devPenalty
        }

        let startDate = startOfDay.addingTimeInterval(TimeInterval(effectiveStartSec))
        let endDate = startOfDay.addingTimeInterval(TimeInterval(finalArrSec))
        let sig = legs.compactMap { $0.line?.normalizedKey }.joined(separator: "-")

        let option = TripOption(
            id: "\(sig)-\(effectiveStartSec)-\(finalArrSec)-\(Int(totalWalk))",
            legs: legs,
            totalDurationSeconds: totalSec,
            totalWalkMeters: totalWalk,
            transfers: transfers,
            hasAnyDeviation: hasDeviation,
            hasSkippedStop: false,
            scoreMinutes: score,
            departureTime: startDate,
            arrivalTime: endDate
        )
        return ScoredOption(option: option, departureSec: effectiveStartSec, arrivalSec: finalArrSec)
    }

    /// Merges equivalent corridor options (e.g. `59` and `59/`) sharing the exact same
    /// boarding/alighting stop pairs within the same 5-minute arrival bucket.
    private func groupEquivalentOptions(_ items: [ScoredOption]) -> [ScoredOption] {
        var grouped: [String: ScoredOption] = [:]

        for item in items {
            let opt = item.option
            let tLegs = opt.transitLegs
            if tLegs.isEmpty {
                grouped[opt.id] = item
                continue
            }
            let stopChain = tLegs.map { "\($0.fromStop?.id ?? "")->\($0.toStop?.id ?? "")" }.joined(separator: "|")
            let bucket = item.arrivalSec / 300
            let key = "\(stopChain)@\(bucket)"

            guard let existing = grouped[key] else {
                grouped[key] = item
                continue
            }

            let exTransit = existing.option.transitLegs
            guard exTransit.count == tLegs.count else {
                if opt.scoreMinutes < existing.option.scoreMinutes {
                    grouped[key] = item
                }
                continue
            }

            let base = opt.scoreMinutes < existing.option.scoreMinutes ? item : existing
            let other = opt.scoreMinutes < existing.option.scoreMinutes ? existing : item
            let otherTransit = other.option.transitLegs

            var mergedLegs: [TripLeg] = []
            var otherIdx = 0
            for leg in base.option.legs {
                guard leg.type == .transit else {
                    mergedLegs.append(leg)
                    continue
                }
                var alts = leg.alternativeLines
                if otherIdx < otherTransit.count {
                    for alt in otherTransit[otherIdx].alternativeLines {
                        if !alts.contains(where: { $0.normalizedKey == alt.normalizedKey }) {
                            alts.append(alt)
                        }
                    }
                }
                otherIdx += 1
                mergedLegs.append(leg.updating(alternativeLines: alts))
            }

            grouped[key] = ScoredOption(
                option: TripOption(
                    id: base.option.id,
                    legs: mergedLegs,
                    totalDurationSeconds: base.option.totalDurationSeconds,
                    totalWalkMeters: base.option.totalWalkMeters,
                    transfers: base.option.transfers,
                    hasAnyDeviation: base.option.hasAnyDeviation,
                    hasSkippedStop: base.option.hasSkippedStop,
                    scoreMinutes: base.option.scoreMinutes,
                    departureTime: base.option.departureTime,
                    arrivalTime: base.option.arrivalTime
                ),
                departureSec: base.departureSec,
                arrivalSec: base.arrivalSec
            )
        }

        return Array(grouped.values)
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
