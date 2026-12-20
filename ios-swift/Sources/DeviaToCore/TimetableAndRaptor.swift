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

    public init(tripId: String, serviceMask: Int, departureMinutes: [Int], arrivalMinutes: [Int]) {
        self.tripId = tripId
        self.serviceMask = serviceMask
        self.departureMinutes = departureMinutes
        self.arrivalMinutes = arrivalMinutes
    }

    public func runsOn(mask: Int) -> Bool {
        (serviceMask & mask) != 0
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
    public let stops: [TimetableStop]
    public let patterns: [TimetablePattern]
    public let footpaths: [[TimetableFootpath]]
    public let stopIndexById: [String: Int]
    public let patternsByStop: [[(patternIdx: Int, stopPos: Int)]]

    public init(
        feedVersion: String? = nil,
        generatedAt: Date = Date(),
        stops: [TimetableStop],
        patterns: [TimetablePattern],
        footpaths: [[TimetableFootpath]]
    ) {
        self.feedVersion = feedVersion
        self.generatedAt = generatedAt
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

    public static func fromJSONData(_ data: Data) throws -> TimetableBundle {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawStops = root["stops"] as? [[Any]],
              let rawPatterns = root["patterns"] as? [[String: Any]] else {
            throw DataRepositoryError.invalidJSON("orari.bin.gz")
        }

        let feed = root["feed"] as? String
        let gen = TimeFormatterUtil.parseISO8601(root["gen"] as? String) ?? Date()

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
                    arrivalMinutes: arr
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
            stops: stops,
            patterns: patterns,
            footpaths: footpaths
        )
    }
}

// MARK: - RAPTOR Router (max 2 transfers, calendar-aware, Metro M1 1200m static)

public struct RaptorRouter: Sendable {
    public init() {}

    private struct Label: Sendable {
        let arrivalMinute: Int
        let prevStopIdx: Int?
        let prevRound: Int
        let isWalk: Bool
        let patternIdx: Int?
        let tripIdx: Int?
        let boardStopPos: Int
        let alightStopPos: Int
        let walkMeters: Double
        let boardMinute: Int
    }

    public func plan(
        from origin: GeoCoordinate,
        originName: String = "Origine",
        to destination: GeoCoordinate,
        destinationName: String = "Destinazione",
        at departureDate: Date,
        timetable: TimetableBundle,
        deviations: NetworkDeviationsSummary? = nil,
        preferLessWalking: Bool = false,
        maxTransfers: Int = GTTConfig.maxTransfers,
        calendar: Calendar = .current
    ) -> [TripOption] {
        let stopCount = timetable.stops.count
        guard stopCount > 0 else { return [] }

        let dayMask = ServiceDayMask.forDate(departureDate, calendar: calendar)
        let comps = calendar.dateComponents([.hour, .minute], from: departureDate)
        let startMinute = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let startOfDay = calendar.startOfDay(for: departureDate)
        let walkRadius = preferLessWalking ? 480.0 : GTTConfig.defaultWalkRadiusMeters
        let maxRounds = min(maxTransfers, GTTConfig.maxTransfers) + 1 // k=1..3 (0..2 transfers)

        // Nearby origin stops (extended 1200m radius for Metro M1 stations!)
        var originAccess: [(stopIdx: Int, walkMeters: Double, walkMinutes: Int)] = []
        var destEgress: [Int: (walkMeters: Double, walkMinutes: Int)] = [:]

        for stop in timetable.stops {
            let maxR = stop.isMetro ? GTTConfig.metroWalkRadiusMeters : walkRadius
            let dOrigin = origin.distance(to: stop.coordinate)
            if dOrigin <= maxR {
                let wMin = max(1, Int((dOrigin / GTTConfig.walkingSpeedMetersPerSecond / 60.0).ceilOrZero()))
                originAccess.append((stop.index, dOrigin, wMin))
            }
            let dDest = stop.coordinate.distance(to: destination)
            if dDest <= maxR {
                let wMin = max(1, Int((dDest / GTTConfig.walkingSpeedMetersPerSecond / 60.0).ceilOrZero()))
                destEgress[stop.index] = (dDest, wMin)
            }
        }

        // If no stops in radius, expand to 1500m closest stops.
        if originAccess.isEmpty {
            let nearest = timetable.stops
                .map { ($0.index, origin.distance(to: $0.coordinate)) }
                .sorted { $0.1 < $1.1 }
                .prefix(4)
            for (idx, d) in nearest {
                originAccess.append((idx, d, max(1, Int(ceil(d / GTTConfig.walkingSpeedMetersPerSecond / 60.0)))))
            }
        }
        if destEgress.isEmpty {
            let nearest = timetable.stops
                .map { ($0.index, $0.coordinate.distance(to: destination)) }
                .sorted { $0.1 < $1.1 }
                .prefix(4)
            for (idx, d) in nearest {
                destEgress[idx] = (d, max(1, Int(ceil(d / GTTConfig.walkingSpeedMetersPerSecond / 60.0))))
            }
        }

        guard !originAccess.isEmpty, !destEgress.isEmpty else { return [] }

        let inf = Int.max / 4
        var earliestArrival = Array(repeating: inf, count: stopCount)
        var roundArrival = Array(repeating: Array(repeating: inf, count: stopCount), count: maxRounds + 1)
        var labels: [[Label?]] = Array(repeating: Array(repeating: nil, count: stopCount), count: maxRounds + 1)
        var markedStops = Set<Int>()

        for access in originAccess {
            let arr = startMinute + access.walkMinutes
            if arr < roundArrival[0][access.stopIdx] {
                roundArrival[0][access.stopIdx] = arr
                earliestArrival[access.stopIdx] = min(earliestArrival[access.stopIdx], arr)
                labels[0][access.stopIdx] = Label(
                    arrivalMinute: arr,
                    prevStopIdx: nil,
                    prevRound: 0,
                    isWalk: true,
                    patternIdx: nil,
                    tripIdx: nil,
                    boardStopPos: 0,
                    alightStopPos: 0,
                    walkMeters: access.walkMeters,
                    boardMinute: startMinute
                )
                markedStops.insert(access.stopIdx)
            }
        }

        var collectedOptions: [TripOption] = []

        for k in 1...maxRounds {
            // Collect patterns serving marked stops at their earliest marked position.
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

            for (pIdx, startPos) in queue {
                let pattern = timetable.patterns[pIdx]
                var activeTripIdx: Int?
                var activeBoardPos = 0
                var activeBoardMinute = 0

                for pos in startPos..<pattern.stopIndices.count {
                    let sIdx = pattern.stopIndices[pos]
                    if sIdx < 0 || sIdx >= stopCount { continue }

                    let stopId = timetable.stops[sIdx].id
                    let stopBlocked = deviations?.isStopBlocked(routeId: pattern.routeId, stopId: stopId) ?? false

                    // Drop off from active trip if it improves this round AND beats global earliest
                    // (or ties within 4 min for Pareto-diverse destination alternatives).
                    if let tIdx = activeTripIdx, !stopBlocked, pos > activeBoardPos {
                        let trip = pattern.trips[tIdx]
                        if pos < trip.arrivalMinutes.count {
                            let arrMin = trip.arrivalMinutes[pos]
                            let isDest = destEgress[sIdx] != nil
                            let improvesRound = arrMin < roundArrival[k][sIdx]
                            let improvesGlobal = arrMin < earliestArrival[sIdx] || (isDest && arrMin <= earliestArrival[sIdx] + 6)
                            if improvesRound && improvesGlobal {
                                roundArrival[k][sIdx] = arrMin
                                if arrMin < earliestArrival[sIdx] {
                                    earliestArrival[sIdx] = arrMin
                                }
                                labels[k][sIdx] = Label(
                                    arrivalMinute: arrMin,
                                    prevStopIdx: pattern.stopIndices[activeBoardPos],
                                    prevRound: k - 1,
                                    isWalk: false,
                                    patternIdx: pIdx,
                                    tripIdx: tIdx,
                                    boardStopPos: activeBoardPos,
                                    alightStopPos: pos,
                                    walkMeters: 0,
                                    boardMinute: activeBoardMinute
                                )
                                markedStops.insert(sIdx)
                            }
                        }
                    }

                    // Try boarding an earlier/new trip at this stop if reachable in round k-1.
                    if !stopBlocked, let prevLabel = labels[k - 1][sIdx] {
                        let minBoard = prevLabel.arrivalMinute + (k > 1 ? GTTConfig.minTransferMinutes : 0)
                        if let foundIdx = findEarliestTrip(in: pattern, stopPos: pos, earliestMinute: minBoard, dayMask: dayMask) {
                            let foundDep = pattern.trips[foundIdx].departureMinutes[pos]
                            if activeTripIdx == nil || foundDep < pattern.trips[activeTripIdx!].departureMinutes[pos] {
                                activeTripIdx = foundIdx
                                activeBoardPos = pos
                                activeBoardMinute = foundDep
                            }
                        }
                    }
                }
            }

            // Capture destinations reached in round k before expanding transfer footpaths.
            for (destStopIdx, egress) in destEgress {
                if labels[k][destStopIdx] != nil {
                    if let option = reconstructOption(
                        round: k,
                        destStopIdx: destStopIdx,
                        egress: egress,
                        origin: origin,
                        originName: originName,
                        destination: destination,
                        destinationName: destinationName,
                        startMinute: startMinute,
                        startOfDay: startOfDay,
                        labels: labels,
                        timetable: timetable,
                        deviations: deviations,
                        preferLessWalking: preferLessWalking
                    ) {
                        collectedOptions.append(option)
                    }
                }
            }

            // Expand footpaths between stops for transfers in the next round.
            if k < maxRounds {
                let newlyMarked = Array(markedStops)
                for sIdx in newlyMarked {
                    guard let baseLabel = labels[k][sIdx], !baseLabel.isWalk else { continue }
                    for fp in timetable.footpaths[sIdx] {
                        let fpMin = max(1, Int(ceil(Double(fp.walkSeconds) / 60.0)))
                        let arr = baseLabel.arrivalMinute + fpMin
                        if arr < roundArrival[k][fp.toStopIndex] && arr < earliestArrival[fp.toStopIndex] && fp.distanceMeters <= GTTConfig.transferWalkRadiusMeters {
                            roundArrival[k][fp.toStopIndex] = arr
                            earliestArrival[fp.toStopIndex] = arr
                            labels[k][fp.toStopIndex] = Label(
                                arrivalMinute: arr,
                                prevStopIdx: sIdx,
                                prevRound: k,
                                isWalk: true,
                                patternIdx: nil,
                                tripIdx: nil,
                                boardStopPos: 0,
                                alightStopPos: 0,
                                walkMeters: fp.distanceMeters,
                                boardMinute: baseLabel.arrivalMinute
                            )
                            markedStops.insert(fp.toStopIndex)
                        }
                    }
                }
            }
        }

        return deduplicateAndSort(collectedOptions)
    }

    private func findEarliestTrip(
        in pattern: TimetablePattern,
        stopPos: Int,
        earliestMinute: Int,
        dayMask: Int
    ) -> Int? {
        var bestIdx: Int?
        var bestDep = Int.max
        for (idx, trip) in pattern.trips.enumerated() {
            guard trip.runsOn(mask: dayMask), stopPos < trip.departureMinutes.count else { continue }
            let dep = trip.departureMinutes[stopPos]
            if dep >= earliestMinute && dep < bestDep && dep <= earliestMinute + 120 {
                bestDep = dep
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private func reconstructOption(
        round: Int,
        destStopIdx: Int,
        egress: (walkMeters: Double, walkMinutes: Int),
        origin: GeoCoordinate,
        originName: String,
        destination: GeoCoordinate,
        destinationName: String,
        startMinute: Int,
        startOfDay: Date,
        labels: [[Label?]],
        timetable: TimetableBundle,
        deviations: NetworkDeviationsSummary?,
        preferLessWalking: Bool
    ) -> TripOption? {
        var chain: [(stopIdx: Int, label: Label)] = []
        var curRound = round
        var curStop: Int? = destStopIdx
        var safety = 0

        while let sIdx = curStop, safety < 16 {
            safety += 1
            guard let lbl = labels[curRound][sIdx] else { break }
            chain.append((stopIdx: sIdx, label: lbl))
            if lbl.prevStopIdx == nil { break }
            curStop = lbl.prevStopIdx
            curRound = lbl.prevRound
        }
        chain.reverse()
        guard !chain.isEmpty else { return nil }

        var legs: [TripLeg] = []
        var totalWalk = 0.0
        var hasDeviation = false
        var prevMinute = startMinute

        for (i, item) in chain.enumerated() {
            let stop = timetable.stops[item.stopIdx]
            let lbl = item.label
            if lbl.isWalk {
                let fromCoord = i == 0 ? origin : timetable.stops[lbl.prevStopIdx ?? item.stopIdx].coordinate
                let fromLabel = i == 0 ? originName : timetable.stops[lbl.prevStopIdx ?? item.stopIdx].name
                let walkSec = max(60, (lbl.arrivalMinute - prevMinute) * 60)
                totalWalk += lbl.walkMeters
                legs.append(
                    TripLeg(
                        type: .walk,
                        fromName: fromLabel,
                        toName: stop.name,
                        toStop: stop.toTransitStop(),
                        points: [fromCoord, stop.coordinate],
                        distanceMeters: lbl.walkMeters,
                        durationSeconds: walkSec
                    )
                )
                prevMinute = lbl.arrivalMinute
            } else if let pIdx = lbl.patternIdx, let tIdx = lbl.tripIdx {
                let pattern = timetable.patterns[pIdx]
                let trip = pattern.trips[tIdx]
                let boardStop = timetable.stops[pattern.stopIndices[lbl.boardStopPos]].toTransitStop()
                let alightStop = stop.toTransitStop()
                let depMin = lbl.boardMinute
                let arrMin = lbl.arrivalMinute
                let waitSec = max(0, (depMin - prevMinute) * 60)
                let rideSec = max(60, (arrMin - depMin) * 60)
                let totalLegSec = waitSec + rideSec

                let depDate = startOfDay.addingTimeInterval(TimeInterval(depMin * 60))
                let arrDate = startOfDay.addingTimeInterval(TimeInterval(arrMin * 60))
                let line = pattern.toTransitLine()
                let devSummary = deviations?.byRoute[pattern.routeId]
                let legDev = devSummary?.hasActiveDeviation ?? false
                if legDev { hasDeviation = true }

                let dist = boardStop.coordinate.distance(to: alightStop.coordinate)
                legs.append(
                    TripLeg(
                        type: .transit,
                        fromName: boardStop.name,
                        toName: alightStop.name,
                        fromStop: boardStop,
                        toStop: alightStop,
                        line: line,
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
                        isRealtime: false,
                        isMetroStatic: pattern.isMetro,
                        hasDeviation: legDev,
                        deviationSummary: devSummary?.shortReason
                    )
                )
                prevMinute = arrMin
                _ = trip // keep explicit reference readable
            }
        }

        // Final walk leg to destination.
        let destStop = timetable.stops[destStopIdx]
        if egress.walkMeters > 25 {
            totalWalk += egress.walkMeters
            legs.append(
                TripLeg(
                    type: .walk,
                    fromName: destStop.name,
                    toName: destinationName,
                    fromStop: destStop.toTransitStop(),
                    points: [destStop.coordinate, destination],
                    distanceMeters: egress.walkMeters,
                    durationSeconds: max(60, egress.walkMinutes * 60)
                )
            )
            prevMinute += egress.walkMinutes
        }

        let transitCount = legs.filter { $0.type == .transit }.count
        guard transitCount > 0 else { return nil }
        let transfers = max(0, transitCount - 1)
        let totalMinutes = max(1, prevMinute - startMinute)
        let walkWeight = preferLessWalking ? 35.0 : 140.0
        let score = Double(totalMinutes) + Double(transfers) * 4.0 + totalWalk / walkWeight

        let startDate = startOfDay.addingTimeInterval(TimeInterval(startMinute * 60))
        let endDate = startOfDay.addingTimeInterval(TimeInterval(prevMinute * 60))
        let sig = legs.compactMap { $0.line?.normalizedKey }.joined(separator: "-")

        return TripOption(
            id: "\(sig)-\(startMinute)-\(prevMinute)-\(Int(totalWalk))",
            legs: legs,
            totalDurationSeconds: totalMinutes * 60,
            totalWalkMeters: totalWalk,
            transfers: transfers,
            hasAnyDeviation: hasDeviation,
            hasSkippedStop: false,
            scoreMinutes: score,
            departureTime: startDate,
            arrivalTime: endDate
        )
    }

    /// Removes dominated duplicate itineraries that use the exact same sequence of lines.
    public func deduplicateAndSort(_ options: [TripOption]) -> [TripOption] {
        var bestBySig: [String: TripOption] = [:]
        for opt in options {
            let sig = opt.routeSignature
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
}

private extension Double {
    func ceilOrZero() -> Double {
        self <= 0 ? 0 : Foundation.ceil(self)
    }
}
